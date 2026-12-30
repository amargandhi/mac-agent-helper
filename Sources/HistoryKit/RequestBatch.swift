import Foundation
import HelperCore

/// How much is gathered while old chats are counted, and how much goes in at a time. Requests lie all over the tables, in the order of a random
/// key, so fewer at a time write the same pages again and again: 4000 of them wrote a hundred times their size.
struct BatchLimits: Sendable {
    var requests, bytes, files, run: Int
    var hold: Double
    /// Of those that keep their order. They all go in with the last commit, so this many are one hold.
    var ordered = 4000
    /// So many seconds after somebody stopped the count, what was read may still go in. What does not is read again.
    var grace = 3.0
    /// What has more than this to read is no new line but an old chat, and waits for the count that takes its time. As soon as the count has read it, it is saved.
    var long: Int64 = 32 << 20

    static let catchUp = Self(requests: 50_000, bytes: 32 << 20, files: 1000, run: 10_000, hold: 0.5)
    /// The newest chats are what is looked at: they are not kept waiting for a large batch.
    static let first = Self(requests: 4000, bytes: 32 << 20, files: 100, run: 10_000, hold: 0.5)
    static let today = Self(requests: 4000, bytes: .max, files: 100, run: 0, hold: 0.5)
}

extension UsageItem {
    /// It can stand for a request with another key, or move one to another chat, so it is not sorted among the others.
    var keepsOrder: Bool { provider == .antigravity || t3 || copiedIn != nil }

    var estimatedBytes: Int {
        var n = MemoryLayout<Self>.stride + chat.utf8.count + run.utf8.count
        n += (model?.utf8.count ?? 0) + (project?.utf8.count ?? 0) + (copiedIn?.utf8.count ?? 0)
        n += (asked?.utf8.count ?? 0) + (effort?.utf8.count ?? 0) + (version?.utf8.count ?? 0)
        n += (origin?.utf8.count ?? 0) + (folderName?.utf8.count ?? 0) + (miss?.reason.utf8.count ?? 0)
        return n
    }
}

extension UsageStore.Done {
    static let estimatedBytes = 4096

    mutating func extend(_ next: Self) {
        owners += next.owners; links += next.links; totals += next.totals
        file = next.file; mark = next.mark; finished = next.finished
    }
}

final class BatchWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var counts = (batches: 0, requests: 0, commits: 0, longest: 0.0)
    private var hook: (@Sendable (Int) throws -> Void)?

    var batches: Int { lock.withLock { counts.batches } }
    var requests: Int { lock.withLock { counts.requests } }
    var commits: Int { lock.withLock { counts.commits } }
    /// The longest that nobody else could use the database: one commit, with the move of the side file that SQLite may do in it.
    var longest: Double { lock.withLock { counts.longest } }
    var afterCommit: (@Sendable (Int) throws -> Void)? {
        get { lock.withLock { hook } }
        set { lock.withLock { hook = newValue } }
    }

    // How many let the log grow at the moment, and what was set before the first of them.
    private var roomy: (users: Int, before: Int64?) = (0, nil)
    func enter(_ before: Int64) { lock.withLock { if roomy.users == 0 { roomy.before = before }; roomy.users += 1 } }
    /// What is to be put back. nil: somebody else still needs the room.
    func leave() -> Int64? { lock.withLock { roomy.users -= 1; guard roomy.users == 0 else { return nil }; defer { roomy.before = nil }; return roomy.before } }

    func record(_ requests: Int?, _ hold: Double) {
        lock.withLock {
            if let requests { counts.batches += 1; counts.requests += requests }
            counts.commits += 1; counts.longest = max(counts.longest, hold)
        }
    }
}

extension UsageStore {
    /// SQLite's memory for pages while a batch goes in, in KB with a minus, as it counts them.
    static let batchRoom: Int64 = -16_000

    /// While old chats are read, the log may grow as while a batch goes in: a page that thousands of chats change is then moved into the database a few times and not dozens of times.
    /// Whoever takes the room gives it back, and the last one to do so puts back what was set before.
    /// Not on a nearly full drive: there the log alone would fill it, and nothing more could be saved while the room is taken.
    func takeRoom(free: Int64? = nil) async throws {
        _ = try await Task { [db, batches] in
            var left = free; if left == nil { left = try await db.freeOnDrive() }
            if let left, left < Self.leastFree { throw Database.SQLError(description: "The drive is nearly full.") }
            return try await db.widen(batches, cache: nil, checkpoint: 32_000)
        }.value
    }
    static let leastFree: Int64 = 1 << 30
    func giveRoom() async { _ = try? await Task { [db, batches] in try await db.restoreBatchSettings(nil, batches) }.value }

    struct RequestPlan: Sendable {
        let mac: Int64, ownerChanges: Int
        var folders: [Int64] = [], accounts: [[Int64]] = []
        var deferred: Set<Int64> = [], earlier: [String: Double] = [:]
        var places: [Place?] = []

        func account(_ read: Int, _ item: Int, _ words: Words) -> Int64? {
            ownerChanges == words.ownerChanges ? accounts[read][item] : nil
        }
    }

    /// How far a chat was read, as the database has it. Another one later says that somebody else read on.
    struct Place: Sendable, Equatable { let size: Int64, modified: Double }
    private func place(_ f: Done, _ db: isolated Database) throws -> Place? {
        try db.run("SELECT size,modified FROM usage_file WHERE path=?", [.text(f.file.url.path)]).first.flatMap { r in r["size"]?.int.map { Place(size: $0, modified: r["modified"]?.double ?? 0) } }
    }

    private struct Position: Sendable { let key: Int64, read: Int, item: Int }

    private func plan(_ reads: [Read], _ mac: Int64, _ signIns: SignIns, _ first: [String: Double], _ db: isolated Database) throws -> RequestPlan {
        var plan = RequestPlan(mac: mac, ownerChanges: words.ownerChanges), about = About(first: first)
        for r in reads {
            plan.folders.append(try words.id(r.folder, db))
            plan.deferred.formUnion(r.obsolete.keys)
            var accounts: [Int64] = []
            accounts.reserveCapacity(r.items.count)
            for i in r.items {
                if i.keepsOrder { plan.deferred.insert(i.key) }
                accounts.append(try account(i, r.folder, signIns, &about, db))
            }
            plan.accounts.append(accounts)
        }
        // On a restart the earlier request may already be there.
        plan.earlier = about.earlier
        try heard(plan.earlier, signIns, db)
        return plan
    }

    /// Neighbouring keys go in together, a run of them at a time. Everything is worked out in the first transaction, and only the last one says
    /// how far the files were read: a crash in between repeats work and changes nothing that is there.
    func saveSorted(_ reads: [Read], _ files: [Done], me: String, signIns: SignIns, generation: String?, limits: BatchLimits,
                    pause: () async throws -> Void) async throws {
        let count = reads.reduce(0) { $0 + $1.items.count }
        // Also a batch that fits in one run gains by the order: with little memory a page that comes back is written again.
        guard limits.run > 0, count > min(limits.run, 1000) else { return try await save(reads, files, me: me, signIns: signIns, generation: generation) }
        // Whoever stops the count still gets what was read into the database, without the rests and as far as it goes quickly.
        var stopBy: Double?
        func rest() async throws {
            if !Task.isCancelled { do { try await pause() } catch is CancellationError where Task.isCancelled {} }
            guard Task.isCancelled else { return }
            let now = ProcessInfo.processInfo.systemUptime, by = stopBy ?? now + limits.grace; stopBy = by
            if now >= by { throw CancellationError() }
        }
        // A pragma that answers does not run for a cancelled task, so all of these run in one of their own.
        let cache = try await Task { try await db.widen(batches, cache: Self.batchRoom, checkpoint: 32_000) }.value
        do {
            let first = Self.first(reads)
            let (plan, _) = try await db.saveBatch(self, generation, requests: count) { db in
                let mac = try saveStart(files, me, signIns, db)
                var plan = try self.plan(reads, mac, signIns, first, db)
                // From the first commit on these chats are known: still to be read, which says nothing about how far. A clear in between then holds for them too.
                for f in files {
                    try db.run("INSERT OR IGNORE INTO usage_file VALUES(?,-1,?,NULL)", [.text(f.file.url.path), .real(f.file.modified)])
                    plan.places.append(try place(f, db))
                }
                return plan
            }
            var commit = 1
            try batches.afterCommit?(commit)
            var order: [Position] = []
            order.reserveCapacity(count)
            for (n, r) in reads.enumerated() {
                for (j, i) in r.items.enumerated() where !plan.deferred.contains(i.key) {
                    order.append(Position(key: i.key, read: n, item: j))
                }
            }
            // Sightings of the same request stay in the order they were read in.
            order.sort { ($0.key, $0.read, $0.item) < ($1.key, $1.read, $1.item) }
            var start = 0, size = limits.run
            while start < order.count {
                try await rest()
                var end = min(start + size, order.count)
                while end < order.count, order[end].key == order[end - 1].key { end += 1 }
                let run = order[start..<end]
                let (_, hold) = try await db.saveBatch(self, generation) { db in
                    var about = About(first: first)
                    for p in run {
                        let r = reads[p.read], i = r.items[p.item]
                        let id = try plan.account(p.read, p.item, words) ?? account(i, r.folder, signIns, &about, db)
                        try words.put(i, mac: plan.mac, own: true, folder: plan.folders[p.read], account: id, db)
                    }
                    try heard(about.earlier, signIns, db)
                }
                commit += 1; try batches.afterCommit?(commit)
                start = end
                if hold > limits.hold { size = min(limits.run, max(1000, size / 2)) }
                else if hold < limits.hold / 2 { size = min(limits.run, size * 2) }
            }
            try await rest()
            _ = try await db.saveBatch(self, generation) { db in
                var about = About(first: first)
                // What T3 Code said of a chat stays until all of the chat is in, so nothing is missing meanwhile.
                for f in files { try removeRecovered(f, db) }
                try saveItems(reads, plan.mac, signIns, &about, db, plan: plan)
                try heard(about.earlier, signIns, db)
                // A chat that went on was read further as a live one between two commits. That place stays.
                let same = try zip(files, plan.places).filter { f, was in let now = try place(f, db); return now == was || now.map { $0.size < 0 } ?? true }.map(\.0)
                try saveEnd(reads, same, plan.mac, signIns, plan.earlier, db)
            }
            try batches.afterCommit?(commit + 1)
        } catch {
            try await Task { try await db.restoreBatchSettings(cache, batches) }.value
            throw error
        }
        try await Task { try await db.restoreBatchSettings(cache, batches) }.value
    }
}

private extension Database {
    /// nil: the database is in no file, or the drive does not say.
    func freeOnDrive() throws -> Int64? {
        guard let path = try run("PRAGMA database_list").first(where: { $0["name"]?.string == "main" })?["file"]?.string, !path.isEmpty else { return nil }
        var s = statfs(); return statfs(path, &s) == 0 ? Int64(s.f_bavail) * Int64(s.f_bsize) : nil
    }

    /// Notes what was set before, in the same turn: whoever else changes it does so before or after both.
    func widen(_ watch: BatchWatch, cache: Int64?, checkpoint: Int64) throws -> Int64 {
        guard let before = try run("PRAGMA cache_size").first?.values.first?.int,
              let pages = try run("PRAGMA wal_autocheckpoint").first?.values.first?.int else {
            throw SQLError(description: "Could not read the database cache settings.")
        }
        try set(cache: cache, checkpoint: checkpoint)
        watch.enter(pages); return before
    }

    func set(cache: Int64?, checkpoint: Int64) throws {
        if let cache { try run("PRAGMA cache_size=\(cache)") }
        try run("PRAGMA wal_autocheckpoint=\(checkpoint)")
    }

    func restoreBatchSettings(_ cache: Int64?, _ watch: BatchWatch) throws {
        // The pages of another Mac take more room for a moment too and give it back themselves. What is not ours any more is left as it is.
        let ours = try run("PRAGMA cache_size").first?.values.first?.int == UsageStore.batchRoom
        if ours, let cache { try run("PRAGMA cache_size=\(cache)") }; if let pages = watch.leave() { try run("PRAGMA wal_autocheckpoint=\(pages)") }
        // The side file is moved by the next commit, whoever makes it, if it is longer than usual, and is cut back by the one after. While somebody
        // reads what is older, every commit tries again.
        try run("PRAGMA shrink_memory")
    }
}
