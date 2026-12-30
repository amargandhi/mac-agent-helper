import Darwin
import Foundation
import HelperCore

/// What was learnt about chat files on earlier looks. Chats can live on a slow network drive,
/// so a folder is listed again only when it changed or after five minutes. In between, only the newest files are checked.
final class ChatLooks: @unchecked Sendable {
    private struct Folder { var folders: [(path: String, changed: Date?)]; var newest: [String]; var listed: Date }     // newest first
    private let lock = NSLock()   // held for the tables only, never while a file is read
    private var folders: [String: Folder] = [:], heads: [String: (file: UInt64, head: SessionFiles.CodexHead)] = [:], places: [String: (folder: String?, at: Date, tries: Int, complete: Bool)] = [:], turns: [String: Turn] = [:]
    private var records: [String: (stamp: SessionFiles.Stamp, record: SessionFiles.ClaudeRecord)] = [:], projects: [String: (site: (name: String?, checkout: Checkout?), at: Date)] = [:]
    private(set) var listings = 0, turnBytes: Int64 = 0, searches = 0
    /// Files checked each time, and those checked too when none of the first was written lately. Older ones wait for the next listing.
    static let first = 8, most = 64

    /// Last write to any chat file in this folder, leaving out the files named in `besides`.
    func newest(in root: String, depth: Int, ending: [String] = [".jsonl"], besides: Set<String> = [], now: Date = Date(), unread: () -> Void = {}) -> Date? {
        if var f = lock.withLock({ folders[root] }), now.timeIntervalSince(f.listed) < 300, f.folders.allSatisfy({ SessionFiles.modified($0.path, unread: unread) == $0.changed }) {
            if !besides.isEmpty { f.newest.removeAll { besides.contains(($0 as NSString).lastPathComponent) } }
            let fast = f.newest.prefix(Self.first).compactMap { SessionFiles.modified($0, unread: unread) }.max()
            if f.newest.count <= Self.first || fast.map({ now.timeIntervalSince($0) < AgentRules.recent }) == true { return fast }
            var best: (Int, Date)?
            for i in Self.first..<f.newest.count { if let d = SessionFiles.modified(f.newest[i], unread: unread), d > best?.1 ?? .distantPast { best = (i, d) } }
            guard let (i, d) = best, d > fast ?? .distantPast else { return fast }
            // One of the others is being written now, so from here on it is among the first.
            lock.withLock { if var x = folders[root], x.newest.count == f.newest.count, x.newest[i] == f.newest[i] { x.newest.insert(x.newest.remove(at: i), at: 0); folders[root] = x } }
            return d
        }
        var seen: [(path: String, changed: Date?)] = [], files: [(path: String, wrote: Date)] = []
        var complete = true
        list(root, depth, ending, &seen, &files) { complete = false }
        if !complete { unread() }
        files.sort { $0.wrote > $1.wrote }
        let f = Folder(folders: Array(seen.prefix(1) + seen.dropFirst().sorted { ($0.changed ?? .distantPast) > ($1.changed ?? .distantPast) }.prefix(24)), newest: files.prefix(Self.most).map(\.path), listed: now)
        lock.withLock { if folders.count > 200 { folders = [:] }; if complete { folders[root] = f }; listings += 1 }
        return files.first { besides.isEmpty || !besides.contains(($0.path as NSString).lastPathComponent) }?.wrote
    }
    /// The project folder that holds a chat, when it is not the one its working folder points to. A chat that is taken up elsewhere is there from the start, so it is found at once.
    /// One that nobody has written yet is looked for after a minute, then after two, four and eight, and from then on every ten: each search asks every project folder.
    /// `told`: when the session last said what it does. Somebody writes there now, so the waiting begins anew.
    func place(of session: String, in projects: String, told: Date? = nil, now: Date, unread: () -> Void = {}) -> String? {
        let key = projects + "/" + session
        var known = lock.withLock { places[key] }; if let p = known, p.folder == nil, let told, told > p.at { known!.tries = 0 }
        if let p = known, (0..<(p.folder == nil ? min(600, 30 * pow(2, Double(min(p.tries, 5)))) : 3600)).contains(now.timeIntervalSince(p.at)) {
            if !p.complete { unread() }
            return p.folder
        }
        var complete = true, found: String?
        do {
            for name in try FileManager.default.contentsOfDirectory(atPath: projects) {
                let folder = projects + "/" + name
                if access("\(folder)/\(session).jsonl", F_OK) == 0 { found = folder; break }
                if errno != ENOENT && errno != ENOTDIR { complete = false }
            }
        } catch CocoaError.fileReadNoSuchFile { }
        catch { complete = false }
        if !complete { unread() }
        lock.withLock { if places.count > 200 { places = [:] }; places[key] = (found, now, found == nil ? (known?.tries ?? 0) + 1 : 0, complete); searches += 1 }
        return found
    }
    private func list(_ folder: String, _ depth: Int, _ ending: [String], _ seen: inout [(path: String, changed: Date?)], _ files: inout [(path: String, wrote: Date)], unread: () -> Void) {
        let changed = SessionFiles.modified(folder, unread: unread)
        seen.append((folder, changed))   // before listing, so a file added meanwhile shows as a change
        guard changed != nil else { return }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(at: URL(filePath: folder, directoryHint: .isDirectory), includingPropertiesForKeys: Array(keys)) else { unread(); return }
        for u in entries {
            let n = u.lastPathComponent, matches = ending.contains(where: n.hasSuffix)
            guard matches || (depth > 0 && !n.hasPrefix(".")) else { continue }
            guard let values = try? u.resourceValues(forKeys: keys) else { unread(); continue }
            if matches {
                guard let date = values.contentModificationDate else { unread(); continue }
                files.append(("\(folder)/\(n)", date))
            } else if values.isDirectory == true { list("\(folder)/\(n)", depth - 1, ending, &seen, &files, unread: unread) }
        }
    }

    /// The first line of a Codex chat never changes, so it is read once for each file.
    func codexHead(_ path: String, file: UInt64) -> SessionFiles.CodexHead? {
        if let h = lock.withLock({ heads[path] }), h.file == file { return h.head }
        guard let h = SessionFiles.codexHead(path) else { return nil }
        lock.withLock { if heads.count > 500 { heads = [:] }; heads[path] = (file, h) }
        return h
    }
    /// Codex notes when a turn starts and ends. A long quiet command writes nothing in between, but it is still work.
    /// What was read before is not read again: only what was added since. nil when the file could not be read, which is not the same as no turn.
    func codexTurnOpen(_ path: String, observed: SessionFiles.Stamp? = nil) -> Bool? {
        let before = lock.withLock { turns[path] }
        // A missing standalone file is gone. A path just observed open disappearing mid-scan is a gap.
        guard let now = Self.turn(path, since: before, observed: observed) else { return observed == nil && before?.open != true && errno == ENOENT ? false : nil }
        lock.withLock { if turns.count > 500 { turns = [:] }; turns[path] = now; if now.read != 0 { turnBytes += now.read } }
        // A half-written last line could be the start of a turn. Reuse the last whole line on append.
        return !now.open && now.done < now.stamp.size ? nil : now.open
    }
    struct Turn: Sendable { var stamp: SessionFiles.Stamp; var open: Bool; var id: String?; var done: Int64; var read: Int64 = 0 }       // done: where the last whole line ends
    private static let marks: [(word: [UInt8], opens: Bool)] = [("task_started", true), ("turn_started", true), ("task_complete", false), ("turn_complete", false), ("turn_aborted", false)].map { (Array("\"\($0)\"".utf8), $1) }
    private static let block: Int64 = 262_144, overlap: Int64 = 32, longestLine: Int64 = 4 << 20       // overlap: longer than any mark, so one across two blocks is still found

    /// Nothing is kept from the chat but whether a turn is open, and its id.
    static func turn(_ path: String, since old: Turn?, observed: SessionFiles.Stamp? = nil) -> Turn? {
        if let old, let s = observed ?? SessionFiles.Stamp(path), s == old.stamp { var o = old; o.read = 0; return o }
        let f = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC); guard f >= 0 else { return nil }
        defer { close(f) }
        guard let stamp = SessionFiles.Stamp(open: f), observed == nil || observed == stamp else { return nil }
        // A file that grew is read from the last whole line of the last look. Any other change means reading back from the end to the newest mark.
        let grew = old.map { $0.stamp.id == stamp.id && stamp.size > $0.stamp.size } ?? false, from = grew ? old!.done : 0
        var b = [UInt8](repeating: 0, count: Int(min(block, max(1, stamp.size - from)))), end = stamp.size, read: Int64 = 0, done: Int64?, least = from
        var ended: Set<String> = []
        func result(_ open: Bool, _ id: String?) -> Turn { Turn(stamp: stamp, open: open, id: open ? id : nil, done: done ?? from, read: read) }
        while end > least {
            let start = max(from, end - Int64(b.count)), want = Int(end - start)
            guard b.withUnsafeMutableBytes({ fill(f, $0, want, at: start) }) else { return nil }
            read += Int64(want)
            if done == nil, let n = b[0..<want].lastIndex(of: 10) { done = start + Int64(n) + 1 }
            for m in b.withUnsafeBytes({ found(in: UnsafeRawBufferPointer(rebasing: $0[0..<want])) }) {
                // Words in a tool's answer can look the same. Only a whole line that is such an event counts.
                let mark: (opens: Bool, id: String?)?
                do { mark = try event(f, at: start + Int64(m), from: from, size: stamp.size) }
                catch { return nil }
                guard let (opens, id) = mark else { continue }
                if opens { return ended.isEmpty || id.map { !ended.contains($0) } == true ? result(true, id) : result(false, nil) }
                // The end of one turn is not the end of another that began meanwhile. That one's start is near, or was seen on an earlier look.
                guard let id else { return result(false, nil) }
                if ended.isEmpty { least = max(from, start + Int64(m) - block) }
                ended.insert(id)
            }
            if start == from { break }
            end = start + overlap
        }
        guard grew, old!.open else { return result(false, nil) }
        return ended.isEmpty || old!.id.map { !ended.contains($0) } == true ? result(true, old!.id) : result(false, nil)
    }
    private static func fill(_ f: Int32, _ b: UnsafeMutableRawBufferPointer, _ want: Int, at start: Int64) -> Bool {
        var have = 0
        while have < want { let n = pread(f, b.baseAddress! + have, want - have, start + Int64(have)); if n < 0 && errno == EINTR { continue }; guard n > 0 else { if n == 0 { errno = EIO }; return false }; have += n }
        return true
    }
    /// Where the marks are, last first.
    private static func found(in b: UnsafeRawBufferPointer) -> [Int] {
        var out: [Int] = []
        for m in marks { var at = 0; while at < b.count, let p = memmem(b.baseAddress! + at, b.count - at, m.word, m.word.count) { let i = b.baseAddress!.distance(to: UnsafeRawPointer(p)); out.append(i); at = i + 1 } }
        return out.sorted(by: >)
    }
    /// The event on the line around this place: whether it opens a turn, and which one. nil when it is something else or not finished.
    private static func event(_ f: Int32, at: Int64, from: Int64, size: Int64) throws -> (opens: Bool, id: String?)? {
        var span: Int64 = 4096
        while true {
            let a = max(from, at - span), z = min(size, at + span); var b = [UInt8](repeating: 0, count: Int(z - a))
            guard b.withUnsafeMutableBytes({ fill(f, $0, $0.count, at: a) }) else { throw CocoaError(.fileReadUnknown) }
            let here = Int(at - a), first = b[0..<here].lastIndex(of: 10).map { $0 + 1 } ?? (a == from ? 0 : nil), last = b[here...].firstIndex(of: 10)
            if let first, let last {
                guard let o = try? JSONDepth.safeObject(with: Data(b[first..<last])) as? [String: Any], o["type"] as? String == "event_msg", let p = o["payload"] as? [String: Any], let t = p["type"] as? String,
                      let m = marks.first(where: { $0.word.dropFirst().dropLast().elementsEqual(t.utf8) }) else { return nil }
                return (m.opens, p["turn_id"] as? String)
            }
            if (last == nil && z == size) || span >= longestLine { return nil }
            span *= 8
        }
    }

    /// Claude Code's own note about a session. It is read again only after a change.
    func record(_ path: String, _ stamp: SessionFiles.Stamp) -> SessionFiles.ClaudeRecord? {
        if let r = lock.withLock({ records[path] }), r.stamp == stamp { return r.record }
        guard let d = FileManager.default.contents(atPath: path), !JSONDepth.isTooDeep(d, limit: JSONDepth.object), let r = try? JSONDecoder().decode(SessionFiles.ClaudeRecord.self, from: d) else { return nil }
        lock.withLock { if records.count > 200 { records = [:] }; records[path] = (stamp, r) }
        return r
    }
    /// The project a folder belongs to, and its checkout. Finding them means looking for a repository in every folder above, so they are kept for five minutes.
    func site(_ cwd: String?, home: String, now: Date) -> (name: String?, checkout: Checkout?) {
        guard let cwd else { return (nil, nil) }
        if let p = lock.withLock({ projects[cwd] }), (0..<300).contains(now.timeIntervalSince(p.at)) { return p.site }
        let site = ProjectName.site(cwd, home: home)
        lock.withLock { if projects.count > 200 { projects = [:] }; projects[cwd] = (site, now) }
        return site
    }
    func project(_ cwd: String?, home: String, now: Date) -> String? { site(cwd, home: home, now: now).name }
}
