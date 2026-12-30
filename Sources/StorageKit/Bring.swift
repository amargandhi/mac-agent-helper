import Foundation
import CryptoKit
import HelperCore

/// Brings whole files from a set-aside folder to the folder in use. Nothing is ever joined, and no file that is already there is touched.
/// stage() copies under names of our own and reads the copies back. The engine saves the notes. place() then gives each its name, or a name beside it if that one is taken.
struct Bring: @unchecked Sendable {
    let aside: Folder, live: Folder, manifest: Manifest, job: Job, mac: String, word: String     // word: "from" for a stand-in, "late" for an original
    let bound: Bound
    static let part = ".agenthelper-part-"
    private func isPart(_ p: String?) -> Bool { p.map { ($0 as NSString).lastPathComponent.hasPrefix(Self.part) } ?? false }
    private func join(_ rel: String, _ name: String) -> String { let up = (rel as NSString).deletingLastPathComponent; return up.isEmpty ? name : up + "/" + name }
    /// Our own name for the copy. The same one every time, so a copy that was cut short is found again and never piles up.
    private func partName(_ rel: String) -> String { join(rel, Self.part + SHA256.hash(data: Data((manifest.set + "/" + rel).utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()) }

    private func files() throws -> [(rel: String, e: Entry)] { let all = try FS.walk(aside, job: job); try aside.check(); return all }
    private func stays(_ rel: String, _ e: Entry) -> Bool { StoreCatalog.isPrivate(rel, e) || StoreCatalog.isLive(rel, e) }
    /// Databases and files that may hold logins. They are left where they are, and never opened.
    func held() throws -> Int { try files().count { $0.e.kind != .dir && stays($0.rel, $0.e) } }
    private func changed() throws -> [(rel: String, e: Entry)] {
        try files().filter { rel, e in
            guard e.kind == .file, !stays(rel, e) else { return false }; guard let r = manifest[rel], r.matches(e) else { return true }
            return try isPart(r.kept) && !r.isStill(FS.look(r.kept!, in: live))
        }
    }
    /// Who has a file in the folder open for writing, or nil. Not knowing counts as someone.
    private func user() -> String? {
        guard let open = OpenFiles.under(aside.path, writing: true) else { return "macOS to say which files are open" }
        return open.isEmpty ? nil : OpenFiles.names(open) + " to finish"
    }
    /// Answers what it is waiting for, or nil when everything has a checked copy.
    func stage() throws -> String? {
        try bound.check(writing: false); try live.check()
        let todo = try changed(); if todo.isEmpty { return nil }; if let who = user() { return who }
        do { try bound.check(adding: todo.reduce(0) { $0 + $1.e.size }) } catch { return "room on \(bound.root?.title ?? "this Mac")" }
        for (rel, e) in todo {
            try job.check(); let from = try File(rel, in: aside, O_RDONLY), name = Text.safe((rel as NSString).lastPathComponent, max: 60)
            if let n = e.size == 0 ? 10 : try from.bytes(from: e.size - 1, to: e.size).first, n != 10, FS.isLines(rel), Date().timeIntervalSince1970 - Double(e.mtime) / 1e9 < 600 { return "the last line of \(name) to be finished" }
            if let r = manifest[rel] {
                if isPart(r.kept) {      // ours, noted, and out of date
                    if let now = try FS.look(r.kept!, in: live), now.ino == r.ino { try FS.unlink(r.kept!, in: live) }
                    else if r.matches(e), let at = try landed(rel, r) { manifest[rel]!.kept = at == rel ? nil : at; continue }
                } else if r.size == e.size, r.mtime == e.mtime {      // only its tags or permissions changed, unless the bytes say otherwise
                    var h = SHA256(); try Hash.feed(from, &h, from: 0, to: e.size, job: job); if Hash.hex(h) == r.sha, try from.info == e { manifest[rel]!.from = e.ctime; manifest[rel]!.fromIno = e.ino; continue }
                }
            }
            var dir = ""; for p in rel.split(separator: "/").dropLast() { dir += (dir.isEmpty ? "" : "/") + p; try FS.mkdir(dir, in: live) }
            let tmp = partName(rel); try FS.unlink(tmp, in: live); let out = try File(tmp, in: live, O_RDWR | O_CREAT | O_EXCL); var kept = false, h = SHA256()
            defer { if !kept { try? FS.unlink(tmp, in: live) } }        // a full or failing drive is not left with half a file
            guard try out.info.dev == live.dev else { throw oops(.notMet, "The drive changed during the copy.") }
            try Hash.feed(from, &h, from: 0, to: e.size, job: job) { try out.fill($0, at: $1); if $1 % (64 << 20) == 0 { try bound.check() } }; try out.length(e.size); _ = try Attrs.copy(from, out)
            FS.mode(tmp, in: live, e.mode); FS.setDates(tmp, in: live, mtime: e.mtime); out.setBorn(e.born); try out.settle()
            let back = try File(tmp, in: live, O_RDONLY, noCache: true, ours: true), got = try back.info; var g = SHA256(); try Hash.feed(back, &g, from: 0, to: got.size, job: job)
            guard got.size == e.size, Hash.hex(g) == Hash.hex(h) else { throw oops(.failed, "\(name) did not read back correctly.") }
            guard try from.info == e else { return "\(name) to stop changing" }
            manifest[rel] = Row(size: e.size, mtime: e.mtime, sha: Hash.hex(h), mode: e.mode, verified: true, kept: tmp, seen: got.mtime, changed: got.ctime, ino: got.ino, from: e.ctime, fromIno: e.ino); kept = true; job.did()
        }
        return nil
    }
    /// Nothing open, nothing new, and every copy still as it was read back.
    func settled() throws -> Bool { try user() == nil && changed().isEmpty }

    /// After a crash the copy may already have its final name. The file id says which one it is, and it must still begin with what was copied.
    private func landed(_ rel: String, _ r: Row) throws -> String? {
        let up = (rel as NSString).deletingLastPathComponent, stem = names(rel).stem
        for n in try FS.list(up, in: live) where join(rel, n) == rel || n.hasPrefix(stem) {
            guard let e = try FS.look(join(rel, n), in: live), e.kind == .file, e.ino == r.ino, e.size >= r.size else { continue }
            var h = SHA256(); try Hash.feed(File(join(rel, n), in: live, O_RDONLY), &h, from: 0, to: r.size, job: job); return Hash.hex(h) == r.sha ? join(rel, n) : nil
        }
        return nil
    }
    private func names(_ rel: String) -> (stem: String, tail: String) {
        let name = (rel as NSString).lastPathComponent, ext = (name as NSString).pathExtension
        return ((ext.isEmpty ? name : String(name.dropLast(ext.count + 1))) + ".\(word)-\(mac)-", ext.isEmpty ? "" : "." + ext)
    }
    /// Returns the names of the copies that went beside another file. A copy that is not as it was read back gets no name; stage() makes a new one.
    func place() throws -> [String] {
        var beside: [String] = []; let stamp = StorageEngine.stamp(); try live.check()
        for (rel, r) in manifest.all where isPart(r.kept) {
            guard let e = try FS.look(r.kept!, in: live), e.ino == r.ino else { if let at = try landed(rel, r) { manifest[rel]!.kept = at == rel ? nil : at; if at != rel { beside.append(at) } } else { manifest[rel] = nil }; continue }
            guard r.isStill(e) else { continue }
            let (stem, tail) = names(rel); var to = rel, n = 0
            while true {
                do { try FS.renameNew(r.kept!, in: live, to, in: live); break } catch let x as PosixError where x.no == EEXIST { n += 1; to = join(rel, stem + stamp + (n > 1 ? "-\(n)" : "") + tail) }
            }
            manifest[rel]!.kept = to == rel ? nil : to; if to != rel { beside.append(to) }
        }
        return beside
    }
    /// After a switch: a file we copied that is not in the place in use any more is forgotten, so stage() copies it again.
    func confirm() throws {
        let there = Set(try FS.walk(live, job: job).map(\.rel)); try live.check()
        for (rel, r) in manifest.all where r.kept == nil && !there.contains(rel) { manifest[rel] = nil }
    }
}

/// The last check before an original may be deleted. It reads both sides and trusts no notes.
enum Compare {
    /// What each file was on both sides when it was read and found the same.
    struct Pair: Sendable { var mine: Entry; var theirs: Entry }
    struct Answer: Sendable { var different: [String] = []; var lost: [String] = []; var pairs: [String: Pair] = [:] }
    /// different: a reason to refuse. lost: what the drive in use cannot hold, such as permissions on a network drive.
    static func check(aside: String, live: String, job: Job, width: Int = 16) throws -> Answer { try check(Folder(aside), Folder(live), job, width) }
    static func check(_ aside: Folder, _ live: Folder, _ job: Job, _ width: Int = 16) throws -> Answer {
        let lock = NSLock(); var out = Answer(); let rule = try Rule(aside, live)
        guard let top = try FS.look(".", in: aside) else { throw PosixError(op: "Opening", path: aside.path, no: ENOENT) }
        try Work.each(try FS.walk(aside, job: job) + [(".", top)], width: width, job: job) { rel, e in
            defer { job.did() }; let r = try one(rel, e, aside, live, rule, job)
            lock.withLock { switch r { case .no: out.different.append(rel); case .lost(let p): out.lost.append(rel); out.pairs[rel] = p; case .same(let p): out.pairs[rel] = p } }
        }
        try aside.check(); try live.check(); out.different.sort(); out.lost.sort(); return out
    }
    private struct Rule { let full: Bool, slack: Int64, modes: Bool
        init(_ aside: Folder, _ live: Folder) throws {
            guard let there = Mounts.at(live.path), let here = Mounts.at(aside.path) else { throw PosixError(op: "Opening", path: live.path, no: ENOENT) }
            full = there.isOurs; slack = there.isOurs || there.type == "smbfs" ? 1000 : 2_000_000_000; modes = here.isOurs
        } }
    private enum Found { case no, lost(Pair), same(Pair) }
    private static func one(_ rel: String, _ e: Entry, _ aside: Folder, _ live: Folder, _ rule: Rule, _ job: Job) throws -> Found {
        guard !StoreCatalog.isPrivate(rel, e), let l = try FS.look(rel, in: live), l.kind == e.kind, e.kind != .other else { return .no }; let pair = Pair(mine: e, theirs: l)
        if e.kind == .link { let to = FS.readlink(rel, in: aside); return to != nil && to == FS.readlink(rel, in: live) ? .same(pair) : .no }
        let f = try File(rel, in: aside, O_RDONLY, noCache: true), g = try File(rel, in: live, O_RDONLY, noCache: true)
        if e.kind == .file {
            guard try Hash.same(f, 0, g, 0, e.size, job: job) else { return .no }
            // Only a chat may have grown, and only by whole records.
            if l.size != e.size { guard l.size > e.size, FS.isLines(rel), try e.size == 0 || f.bytes(from: e.size - 1, to: e.size).first == 10, try g.bytes(from: l.size - 1, to: l.size).first == 10 else { return .no } }
            guard try f.info == e else { return .no }
        }
        let want = try Attrs.read(f), got = try Attrs.read(g)
        var ok = want.allSatisfy { got[$0.key] == $0.value } && (l.mode == e.mode || !rule.modes)
        // A chat that has grown since has a newer date, and so has a folder in use.
        if e.kind == .file {
            ok = ok && FS.datesMatch(l.born, e.born, within: rule.slack)
                && FS.datesMatch(l.mtime, e.mtime, within: rule.slack, mayBeNewer: l.size > e.size)
        }
        return ok ? .same(pair) : rule.full ? .no : .lost(pair)
    }
    /// Removes what was compared, one file at a time, and nothing else. Just before each one goes, both sides must still be what was read; if not, it is read again.
    /// Folders go only when they are empty. Answers the space given back, and where it stopped, if it did.
    static func remove(_ aside: Folder, _ live: Folder, _ a: Answer, job: Job) throws -> (bytes: Int64, stopped: String?) {
        let rule = try Rule(aside, live); var freed: Int64 = 0, all = try FS.walk(aside, job: job); try aside.check(); try live.check()
        func still(_ rel: String) throws -> Bool {
            guard let p = a.pairs[rel], let mine = try FS.look(rel, in: aside), mine == p.mine else { return false }
            if try FS.look(rel, in: live) == p.theirs { return true }
            switch try one(rel, mine, aside, live, rule, job) { case .no: return false; case .lost: return a.lost.contains(rel); case .same: return true }
        }
        let files = all.filter { $0.e.kind != .dir }; if let x = try files.first(where: { try !still($0.rel) }) { return (0, x.rel) }     // before anything goes
        for (rel, _) in files {
            try job.check(); guard try still(rel) else { return (freed, rel) }
            var s = stat(); let room = FS.at(rel, in: aside) { fstatat($0, $1, &s, AT_SYMLINK_NOFOLLOW) } == 0 ? Int64(s.st_blocks) * 512 : 0
            try FS.unlink(rel, in: aside); freed += room; job.did()
        }
        all.removeAll { $0.e.kind != .dir }
        for rel in all.map(\.rel).sorted(by: { $0.utf8.count > $1.utf8.count }) { do { try FS.rmdir(rel, in: aside) } catch let x as PosixError where x.no == ENOTEMPTY { return (freed, rel) } }
        try aside.check(); do { try FS.rmdir(aside.path) } catch let x as PosixError where x.no == ENOTEMPTY { return (freed, (aside.path as NSString).lastPathComponent) }
        return (freed, nil)
    }
}
