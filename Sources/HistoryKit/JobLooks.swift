import Foundation
import HelperCore

extension HistoryEngine: CheckoutAsking {
    public func looksAt(checkouts git: any CheckoutLooking) async {
        let store = await usageCounter().store
        store.jobs.use(git, store.db)
        if let facts = git as? any GitFactReading { gitFacts.use(facts) }
    }
}

/// The count holds the database when it tells us about a chat. Even finding the top folder waits until it has let go.
final class JobBook: @unchecked Sendable {
    private struct Key: Hashable {
        var run: Int64, mac: Int64
        var values: [Database.Value] { [.int(run), .int(mac)] }
    }
    private struct Top: Sendable {
        var path: String, id: Checkout
        init?(_ folder: String?) {
            let home = NSHomeDirectory()
            guard let folder, WorkFolder.mayLook(folder, home: home), let real = try? SafePath(home: home).resolve(folder),
                  let c = WorkFolder.checkout(real, home: home), let id = c.id else { return nil }
            path = c.folder.path; self.id = id
        }
    }
    private struct Start { var began: Double, at: Double, look: CheckoutLook? = nil }
    private struct Reading {
        var folder: String? = nil, top: Top? = nil, began: Double? = nil, flags: JobFlags = []
        var start: Start? = nil, head: String? = nil, dirty: Int? = nil, end: Double? = nil, through: Double? = nil
    }
    private struct Chat {
        var key: Key, name: String, parent: String? = nil, folder: String? = nil, start: JobEvidence.Start? = nil, last: Double? = nil, stop: RunStop? = nil
        var rested: Double? = nil             // when its first turn ended
        var reading: Reading? = nil
        var newest: Double { last ?? start?.at ?? -.infinity }
        /// It stopped, and nobody has looked at its checkout since.
        var isOwed: Bool {
            guard let r = reading, r.top != nil, !r.flags.contains(.parent), let last, let stop, stop != .open, stop != .unknown else { return false }
            return last > (r.through ?? -.infinity)
        }
        func due(_ now: Double) -> Bool {
            // Long after its last line the checkout says nothing about this chat any more.
            isOwed && (120...JobBook.fresh).contains(now - (last ?? now)) && now - (reading?.end ?? -.infinity) >= 1800
        }
        /// Only from a clean start, watched all the time and by one agent alone, is the difference this chat's.
        var base: String? {
            guard let r = reading, r.flags.contains(.looked), r.dirty == 0, r.flags.isDisjoint(with: [.broken, .shared, .followed]), JobTables.bytes(r.head) != nil else { return nil }
            return r.head
        }
    }

    /// A chat whose newest line is older than this is not taken in. Old chats that are read for the first time cost no look, and neither does a day without the helper.
    static let fresh = 7200.0
    private let lock = NSLock()
    private var chats: [Key: Chat] = [:], waiting: [Key] = []
    private var cleared: String??             // what was cleared last, as it was when the chats here were seen
    var clock: @Sendable () -> Double = { Date().timeIntervalSince1970 }       // tests bring their own
    private var service: (any CheckoutLooking, Database)?, worker: Task<Void, Never>?, observer: NSObjectProtocol?
    private var round: (now: Double, left: Int)?
    init() {}
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func use(_ git: any CheckoutLooking, _ db: Database) {
        lock.withLock {
            guard service == nil else { return }; service = (git, db)
            // HelperServer knows only the two protocols. Only a count on this database wakes this book.
            observer = NotificationCenter.default.addObserver(forName: .init("com.agenthelper.usageCounted"), object: db, queue: nil) { [weak self] _ in
                Task { await self?.beat() }
            }
        }
    }
    func saw(_ e: JobEvidence, run: Int64, mac: Int64, last: Double?, stop: RunStop?) {
        lock.withLock {
            guard service != nil, let name = e.run else { return }
            let k = Key(run: run, mac: mac)
            guard chats[k] != nil || clock() - (last ?? e.start?.at ?? -.infinity) < Self.fresh else { return }
            var c = chats[k] ?? Chat(key: k, name: name)
            c.start = c.start ?? e.start; c.parent = e.parent ?? c.parent
            if let last, last >= (c.last ?? -.infinity) {
                if last > (c.last ?? -.infinity) { c.stop = nil }
                c.last = last; c.stop = stop ?? c.stop; c.folder = e.folder ?? c.folder
            } else if c.folder == nil { c.folder = e.folder }
            if c.rested == nil, let s = c.stop, s != .open, s != .unknown { c.rested = c.last }
            if chats[k] == nil, chats.count >= 200, let oldest = chats.values.min(by: { $0.newest < $1.newest }) {
                guard c.newest >= oldest.newest else { return }
                chats[oldest.key] = nil; waiting.removeAll { $0 == oldest.key }
            }
            chats[k] = c
            if !waiting.contains(k) { waiting.append(k) }
            begin()
        }
    }
    func beat(_ now: Double? = nil) async {
        let work = lock.withLock {
            if service != nil, round == nil { round = (now ?? clock(), 20); begin() }
            return worker
        }
        await work?.value
    }
    // One task, even when a second count finishes while git is answering. Starts go first.
    private func begin() {
        guard worker == nil, let (git, db) = service else { return }
        worker = Task.detached(priority: .utility) { [self] in
            while let (chat, end) = next() {
                do {
                    let mark = try await db.get("records.change"); guard still(mark) else { continue }
                    if let end { try await finish(chat, end, git, db, mark) }
                    else { try await update(chat, git, db, mark) }
                } catch { FileHandle.standardError.write(Data("A checkout reading could not be saved. Check the helper database.\n".utf8)) }
            }
        }
    }
    private func next() -> (Chat, Double?)? {
        lock.withLock {
            // A chat goes before its sub-agents, or theirs would be the look.
            while !waiting.isEmpty {
                let names = Set(waiting.compactMap { chats[$0]?.name })
                let i = waiting.firstIndex { k in chats[k]?.parent.map { !names.contains($0) } ?? true } ?? 0
                if let c = chats[waiting.remove(at: i)] { return (c, nil) }
            }
            if let r = round, r.left > 0, let c = chats.values.filter({ $0.due(r.now) }).min(by: { $0.newest < $1.newest }) {
                round = (r.now, r.left - 1); return (c, r.now)
            }
            round = nil; worker = nil; return nil
        }
    }

    /// Somebody cleared records, or put some back. What is known here was from before, and a card that was cleared must not come back out of it.
    private func still(_ mark: String?) -> Bool {
        lock.withLock { defer { cleared = .some(mark) }; guard let cleared, cleared != mark else { return true }; chats = [:]; return false }
    }
    private func save(_ mark: String?, _ db: Database, _ sql: String, _ a: [Database.Value]) async throws {
        try await db.atomically { d in guard try d.get("records.change") == mark else { return }; try d.run(sql, a) }
    }

    private func update(_ c: Chat, _ git: any CheckoutLooking, _ db: Database, _ mark: String?) async throws {
        var r = c.reading ?? Reading()
        let first = c.reading == nil, now = clock()
        if first {
            let row = try await db.run("SELECT at,flags,end_at FROM job_start WHERE run=? AND mac=? AND segment=0", c.key.values).first
            r.flags = JobFlags(rawValue: row?["flags"]?.int ?? 0)
            r.end = row?["end_at"]?.double; r.through = r.end
            r.began = c.start?.at ?? row?["at"]?.double.flatMap { $0 < 1e11 ? $0 : nil }
            if c.start == nil || r.flags.contains(.looked) || !(-60...90).contains(now - (r.began ?? -.infinity)) { r.flags.insert(.broken) }
        }
        if first || r.folder != c.folder {
            let top: Top? = await withCheckedContinuation { answer in
                OwnThread.run { answer.resume(returning: Top(c.folder)) }
            }
            if !first, top?.id != r.top?.id { r.flags.insert(.broken) }
            r.top = top; r.folder = c.folder
        }
        var neighbours: [Chat] = []
        if let top = r.top {
            neighbours = lock.withLock { chats.values.filter { $0.key != c.key && $0.key.mac == c.key.mac && $0.reading?.top?.id == top.id } }
            if let chat = neighbours.first(where: { $0.name == c.parent }) {
                r.flags.insert(.parent)
                // The look of its chat is its own as well while that turn goes on. Later nobody looked.
                if first, let began = c.start?.at, chat.reading?.flags.contains(.looked) == true, chat.rested.map({ began <= $0 }) ?? true { r.start = chat.reading?.start }
            }
        } else { r.flags.insert(.noFolder) }

        if !r.flags.contains(.parent) {
            for other in neighbours where other.parent != c.name && other.reading?.flags.contains(.parent) != true {
                let a = r.began ?? c.last, b = other.reading?.began ?? other.last
                guard let a, let b, a <= (other.last ?? b), b <= (c.last ?? a) else { continue }
                r.flags.insert(.shared)
                if other.reading?.flags.contains(.shared) != true {
                    try await save(mark, db, "UPDATE job_start SET flags=flags|? WHERE run=? AND mac=? AND segment=0", [.int(JobFlags.shared.rawValue)] + other.key.values)
                    lock.withLock { _ = chats[other.key]?.reading?.flags.insert(.shared) }
                }
            }
        }
        if first, let began = c.start?.at, let top = r.top, r.start != nil || r.flags.isDisjoint(with: [.parent, .broken]) {
            // Share the original observation, never a chain of observations twenty seconds apart.
            if r.start != nil {}
            else if let recent = neighbours.compactMap({ $0.reading?.start }).first(where: { abs($0.began - began) <= 20 }) { r.start = recent }
            else {
                // One chat after the other in one folder is the ordinary case: how this one finds it is how the one before left it.
                let before = clock() - began <= 15 ? neighbours.filter { $0.isOwed && $0.name != c.parent && ($0.last ?? began) < began }.max { $0.newest < $1.newest } : nil
                let look = await git.look(checkout: top.path, since: before?.base)
                let at = clock(); r.start = Start(began: began, at: at, look: look)
                if let before { try await end(before, look, at, db, mark) }
            }
            if let start = r.start, let look = start.look {
                let told = JobTables.bytes(c.start?.head)
                let keep = told != nil && told != JobTables.bytes(look.head) && abs(start.at - began) > 15 && !r.flags.contains(.parent)
                r.head = keep ? c.start?.head : look.head; r.dirty = keep ? nil : look.uncommitted
                r.flags.insert(.looked)
                if keep { r.flags.insert(.told) } else { r.flags.remove(.told) }
                try await save(mark, db, """
                    INSERT INTO job_start(run,mac,segment,at,head,branch,dirty,flags) VALUES(?,?,0,?,?,?,?,?)
                    ON CONFLICT(run,mac,segment) DO UPDATE SET at=excluded.at,head=excluded.head,branch=excluded.branch,
                    dirty=excluded.dirty,flags=(flags & ~?)|excluded.flags
                    """, c.key.values + [.real(keep ? began : start.at), blob(r.head), .optional(JobTables.branch(keep ? c.start?.branch : look.branch, beside: r.head)),
                                         number(r.dirty), .int(r.flags.rawValue), .int(JobFlags.told.rawValue)])
            }
        }
        let saveFlags = first ? r.start?.look == nil : r.flags != c.reading?.flags
        if saveFlags {
            try await save(mark, db, """
                INSERT INTO job_start(run,mac,segment,at,head,branch,flags) VALUES(?,?,0,?,?,?,?)
                ON CONFLICT(run,mac,segment) DO UPDATE SET flags=flags|excluded.flags WHERE flags|excluded.flags<>flags
                """, c.key.values + [.real(r.began ?? 1e11), blob(c.start?.head), .optional(JobTables.branch(c.start?.branch, beside: c.start?.head)), .int(r.flags.rawValue)])
        }
        lock.withLock { chats[c.key]?.reading = r }
        // Whoever stopped there before, and was not looked at until after this one began, is no longer to be told from it.
        if first, let began = r.began {
            for other in neighbours where other.name != c.parent && other.reading?.flags.isDisjoint(with: [.parent, .shared, .followed]) == true && (other.last ?? began) < began {
                let now = lock.withLock { chats[other.key]?.reading }
                if let end = now?.end, (now?.through ?? -.infinity) >= (other.last ?? -.infinity), end <= began || end == r.start?.at { continue }
                try await follow(other, db, mark)
            }
        }
    }
    private func follow(_ c: Chat, _ db: Database, _ mark: String?) async throws {
        lock.withLock { _ = chats[c.key]?.reading?.flags.insert(.followed); chats[c.key]?.reading?.through = c.last }
        try await save(mark, db, "UPDATE job_start SET flags=flags|? WHERE run=? AND mac=? AND segment=0", [.int(JobFlags.followed.rawValue)] + c.key.values)
    }
    private func finish(_ c: Chat, _ now: Double, _ git: any CheckoutLooking, _ db: Database, _ mark: String?) async throws {
        guard let top = c.reading?.top else { return }
        try await end(c, await git.look(checkout: top.path, since: c.base), now, db, mark)
    }
    private func end(_ c: Chat, _ look: CheckoutLook?, _ now: Double, _ db: Database, _ mark: String?) async throws {
        guard var r = lock.withLock({ chats[c.key]?.reading }) else { return }
        let compare = c.base != nil
        // Mark only the lines we knew of when we asked. More may have come even before this write.
        r.end = now; r.through = c.last
        if compare && look?.files == nil { r.flags.insert(.failed) } else { r.flags.remove(.failed) }
        // A failed write waits too, but the next round must still know it is owed.
        lock.withLock { chats[c.key]?.reading?.end = now }
        try await save(mark, db, """
            UPDATE job_start SET end_at=?,end_head=nullif(?,head),end_dirty=?,files=?,added=?,removed=?,flags=(flags & ~?)|?
            WHERE run=? AND mac=? AND segment=0
            """, [.timestamp(look == nil ? nil : now), blob(look?.head), number(look?.uncommitted), number(compare ? look?.files : nil),
                  number(compare ? look?.added : nil), number(compare ? look?.removed : nil), .int(JobFlags.failed.rawValue), .int(r.flags.rawValue)] + c.key.values)
        lock.withLock { chats[c.key]?.reading = r }
    }
    private func number(_ n: Int?) -> Database.Value { n.map { .int(Int64($0)) } ?? .null }
    private func blob(_ sha: String?) -> Database.Value { JobTables.bytes(sha).map { .blob($0) } ?? .null }
}
