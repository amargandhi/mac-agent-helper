import Foundation
import HelperCore

/// Set once, when a copy that is under way has to end. Whoever writes looks at it between two pieces.
final class Halt: Sendable {
    private let l = NSLock(); private nonisolated(unsafe) var said: String?
    var why: String? { l.withLock { said } }
    func set(_ w: String) { l.withLock { if said == nil { said = w } } }
    func check() throws { if let why { throw Stopped(why) } }
}

/// Large chats that arrived but were not what that Mac has, or could not be read there. Each time in a row they wait twice as long, so that a sync every few minutes does not
/// fetch hundreds of megabytes for nothing. A full check does not wait.
final class Later: Sendable {
    private let l = NSLock(); private nonisolated(unsafe) var all: [String: (tries: Int, until: ContinuousClock.Instant)] = [:]
    static func wait(_ tries: Int) -> Duration { .seconds(min(300 * (1 << min(max(tries, 1) - 1, 10)), 6 * 3600)) }
    func isTooSoon(_ id: String, now: ContinuousClock.Instant = .now) -> Bool { l.withLock { all[id].map { $0.until > now } ?? false } }
    func note(_ id: String, failed: Bool, now: ContinuousClock.Instant = .now) {
        l.withLock { guard failed else { all[id] = nil; return }; let n = (all[id]?.tries ?? 0) + 1; all[id] = (n, now + Self.wait(n)) }
    }
}

/// Large chats are fetched one at a time, and what arrived stays on the library drive when the connection breaks. The next try goes on from there.
/// Nothing of it is taken on trust: the other Mac says what the beginning holds before anything is added, and what the whole holds before it is put in place.
extension Copier {
    /// Smaller ones are quicker fetched whole than asked about first.
    static let largeBytes: Int64 = 8_000_000

    /// Runs one transfer, and ends it as soon as sharing is known to be off on either Mac.
    func watched(_ work: @escaping @Sendable () async -> LinkReply) async -> (reply: LinkReply, why: String?) {
        let halt = Halt(), job = Task { await Shell.$endsWithCaller.withValue(true) { await work() } }
        let eye = watcher(halt) { job.cancel() }; defer { eye.cancel() }
        let r = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
        return (r, halt.why)
    }
    func watcher(_ halt: Halt, _ then: @escaping @Sendable () -> Void = {}) -> Task<Void, Never> {
        Task { [peek, watch] in
            while true {
                do { try await Task.sleep(for: .seconds(watch)) } catch { return }
                // Once this has been cancelled the answer is about that, and not about sharing.
                if let why = await peek() { if !Task.isCancelled { halt.set(why); then() }; return }
            }
        }
    }

    /// What rsync and ssh end with when the connection failed and not the file.
    static func broke(_ status: Int32) -> Bool { [10, 12, 30, 35, 255].contains(status) }
    func laterID(_ f: FileMeta, _ store: String) -> String { [parts, folder, store, f.rel].joined(separator: "\n") }
    /// What an earlier, broken fetch of these has left on the drive already, so that its room is not asked for twice.
    func alreadyThere(_ large: [FileMeta], _ store: String, _ root: String) async -> Int64 {
        guard !large.isEmpty else { return 0 }
        return (try? await blocking(limit: 60) { [library, folder, parts] in
            large.reduce(0) { sum, f in sum + min(f.size, (try? FileCopy.look(library.part(parts, folder, store, root, f.rel).appending(path: f.rel)))??.size ?? 0) }
        }) ?? 0
    }

    func relayLarge(_ f: FileMeta, _ store: String, _ seen: [Data: SyncLedger.Entry], _ root: String, _ host: String, _ link: PeerTransport, seeds: Bool = true) async throws -> Tally {
        var t = Tally(); let key = SyncLedger.key(f.rel), lib = library, entry = seen[key]
        let dir = lib.part(parts, folder, store, root, f.rel), part = dir.appending(path: f.rel), place = lib.place(folder, store).appending(path: f.name)
        func size() async throws -> Int64 { try await blocking(limit: 60) { try FileCopy.look(part).map { guard $0.regular else { throw SyncProblem("\(part.lastPathComponent) is no longer a file. It was not copied.") }; return $0.size } ?? 0 } }
        func forget() async { _ = await within(60) { lib.forgetPart(dir) } }
        /// The other Mac's word on its first `n` bytes, or on all of it when it has fewer. nil: the chat has gone.
        func theirs(_ n: Int64) async throws -> String? { var a = f; a.size = n; return try await hashes([a], root, host, link)[key] }
        /// Only what is wrong with the chat itself makes it wait. A connection, a drive or a missing yes does not.
        func unfit(_ why: String) { t.fail(SyncProblem(why)); later.note(laterID(f, store), failed: true) }
        func limit(_ n: Int64) -> Double { 900 + Double(n) / 2e5 }

        try await blocking(limit: 60) { try lib.openPart(dir, for: part) }
        var have = try await size()
        if have > 0 {
            // Written anew since: nothing of it is used.
            let n = have, said = n <= f.size ? try await theirs(n) : nil
            let mine = said == nil ? nil : try await blocking(limit: limit(n)) { _ = lib.lock; return try FileCopy.hash(part, n) }
            if said == nil || said != mine { await forget(); try await blocking(limit: 60) { try lib.openPart(dir, for: part) }; have = 0 }
        }
        var isSeeded = false
        if have == 0, seeds, let entry, !entry.dest.sha.isEmpty, let old = try await blocking(limit: 60, { try FileCopy.look(place) }),
           old.regular, old.stamp == entry.dest.stamp, old.size > 0, old.size <= f.size,
           // A full check trusts no note about the library copy.
           case let has = force ? try await blocking(limit: limit(old.size), { _ = lib.lock; return try FileCopy.read(place, old.size, fresh: true).sha }) : entry.dest.sha,
           try await theirs(old.size) == has {
            // Only its dates moved.
            if old.size == f.size, !force { try await ledger.save(folder, store, f, entry.dest); await forget(); return t }
            // The library has the beginning, so only the end has to come from that Mac.
            if let why = await stop() { throw SyncProblem(why) }
            let halt = Halt(), eye = watcher(halt); defer { eye.cancel() }
            try await blocking(limit: limit(old.size)) { _ = lib.lock
                try lib.space.reserve(old.size, for: part.path); defer { lib.space.release(old.size, for: part.path) }
                try FileCopy.seed(place, old.size, to: part, on: lib.device, halt)
            }
            have = old.size; isSeeded = true
        }

        var tries = 0
        while have < f.size {
            if let why = await stop() { throw SyncProblem(why) }
            let left = f.size - have, before = have
            try await blocking(limit: 60) { try lib.stillFits(left); try lib.space.reserve(left, for: part.path) }
            defer { lib.space.release(left, for: part.path) }
            let r = await watched { await link.resume(host, folder: root, file: f.rel, into: dir, timeout: 120 + Double(left) / 1e6) }
            if let why = r.why { throw SyncProblem(why) }
            have = try await size()
            if have >= f.size { break }
            guard !Task.isCancelled else { throw SyncProblem("\(mac) was removed from the list, so its copy was stopped.") }
            // What came stays. A slow connection goes on with it at the next sync, so that it does not hold up this one for hours.
            if r.reply.timedOut { throw SyncProblem("The copy from \(mac) was too slow and was stopped. It will carry on next time.") }
            let there = await link.run(host, ["/usr/bin/true"], input: nil, timeout: 10).ok
            // The connection is fine, and nothing more came: this one cannot be read, or has become shorter. The others are still tried.
            if there, have == before, !Self.broke(r.reply.status) { unfit("1 files on \(mac) could not be fetched in full. They will be tried again."); if have == 0 { await forget() }; return t }
            guard tries < pauses.count else { throw SyncProblem("The copy from \(mac) stopped. \(Text.safe(r.reply.err, max: 120))") }
            try? await Task.sleep(for: .seconds(pauses[tries])); tries += 1
        }

        var whole = f; whole.size = have          // it may have grown since it was listed, and then the next list says so
        let n = have, said = try await theirs(n), mine = try await blocking(limit: limit(n)) { _ = lib.lock; return try FileCopy.hash(part, n) }
        guard let said, said == mine else {
            await forget()
            // The library copy is not what was noted about it. It is left alone, and the chat comes whole.
            if isSeeded { return try await relayLarge(f, store, seen, root, host, link, seeds: false) }
            unfit("1 files from \(mac) did not match after copying. They were not kept and will be tried again."); return t
        }
        later.note(laterID(f, store), failed: false)
        t.add(await merge([whole], store, seen, staged: true, expect: [key: said], say: { _ in }) { _ in part })
        if t.failed == 0 { await forget() }
        return t
    }
}

extension FileCopy {
    /// The first `n` bytes of a library copy, as the beginning of a longer one. A drive that can share the bytes does so. The whole is compared with the other Mac's later.
    static func seed(_ from: URL, _ n: Int64, to: URL, on device: dev_t, _ halt: Halt? = nil) throws {
        if let s = try look(to), s.regular, s.size == 0 { unlink(to.path) }          // a try that brought nothing
        if clonefile(from.path, to.path, UInt32(CLONE_NOFOLLOW)) == 0 { guard try look(to)?.size == n else { unlink(to.path); throw SyncProblem("\(from.lastPathComponent) changed during the copy. It will be tried again.") }; return }
        let fd = Darwin.open(to.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SyncProblem("Could not write \(to.lastPathComponent): \(String(cString: strerror(errno))).") }
        defer { close(fd) }; var on = stat()
        guard fstat(fd, &on) == 0, on.st_dev == device else { unlink(to.path); throw Stopped("The drive was disconnected. The rest was not copied and will be tried again.") }
        do { _ = try read(from, n) { b in try halt?.check(); try put(b, fd, to) } } catch { unlink(to.path); throw error }
    }
}

extension Library {
    /// How long a broken fetch is kept without another try.
    static let partsFor: TimeInterval = 3 * 86400
    private static func partsFolder(_ folder: URL, _ writer: String) -> URL { folder.appending(path: ".incoming").appending(path: writer + "-parts") }
    /// `peer`: a short code for the hardware id of the Mac it comes from, so that all of that Mac's go together when it is no longer shared with.
    func part(_ peer: String, _ folder: String, _ store: String, _ root: String, _ rel: String) -> URL {
        Self.partsFolder(self.folder, writer).appending(path: peer).appending(path: FileCopy.short([folder, store, root, rel].joined(separator: "\n")))
    }
    func openPart(_ dir: URL, for part: URL) throws {
        try stillThere(); try FileCopy.makeFolder(part.deletingLastPathComponent(), on: device); utimes(dir.path, nil)
    }
    func forgetPart(_ dir: URL) { try? FileManager.default.removeItem(at: dir) }
    /// Broken fetches of Macs that are no longer shared with, and those that nobody went on with. All of them are this Mac's own unfinished copies.
    func tidyParts(keep: Set<String>, now: Date = Date()) { guard (try? stillThere()) != nil else { return }; Self.tidyParts(Self.partsFolder(folder, writer), keep: keep, now: now) }
    private static func tidyParts(_ all: URL, keep: Set<String>, now: Date) {
        let fm = FileManager.default; guard let seen = (try? FileCopy.look(all)) ?? nil, seen.isFolder else { return }          // a link in its place leads to somebody else's files
        for peer in (try? fm.contentsOfDirectory(atPath: all.path)) ?? [] {
            let u = all.appending(path: peer); guard keep.contains(peer) else { try? fm.removeItem(at: u); continue }
            for one in (try? fm.contentsOfDirectory(atPath: u.path)) ?? [] {
                let d = u.appending(path: one); if let s = (try? FileCopy.look(d)) ?? nil, now.timeIntervalSince1970 - Double(s.mtime) > partsFor { try? fm.removeItem(at: d) }
            }
        }
    }
    /// Sharing was turned off, for all Macs or for some. A drive that is away or does not answer is left alone, and the next sync that opens it tidies up.
    static func dropParts(_ c: Config, base: URL, keep: Set<String>, limit: Double) async {
        guard let root = c.roots.first(where: { $0.id == c.libraryRootID }), ((try? await currentID(c, limit: limit)) ?? nil) != nil, let mine = try? writer(base) else { return }
        _ = await within(60) { tidyParts(partsFolder(URL(fileURLWithPath: root.path).appending(path: name), mine), keep: keep, now: Date()) }
    }
}
