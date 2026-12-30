import Foundation
import CryptoKit
import HelperCore

/// Copies a folder into a private `.partial` folder that no other program uses yet.
struct TreeCopy: @unchecked Sendable {
    let src: Folder, dst: Folder, manifest: Manifest, job: Job
    var modes: [String: UInt16] = [:]       // real permissions, when the source is a network drive that cannot hold them
    var sourceIsNetwork = false
    var seed: String?                       // an older copy on the target's own disk: unchanged files are cloned and take no space

    var targetIsNetwork = false             // the drive sets its own permissions, so do not spend a round trip per file on them
    var bound: Bound?, usedFrom: String?    // usedFrom: the path the tool uses. Once it leads to dst, nothing here may write any more.
    var mixesCapitals = false
    let pace = Pace(), lost = Names(), badSeed = Names()     // lost: files whose Finder tags the drive did not keep

    /// Looks at the drive again at most twice a second, however many files are in flight.
    final class Pace: @unchecked Sendable { private let l = NSLock(); private var last = Date.distantPast; func due() -> Bool { l.withLock { if Date().timeIntervalSince(last) < 0.5 { return false }; last = Date(); return true } } }
    func onDrive() throws { if let usedFrom, FS.readlink(usedFrom) == dst.path || usedFrom == dst.path { throw oops(.failed, "The copy is already in use, so it was not written to.") }; if pace.due() { try bound?.check(); try dst.check() } }

    final class Names: @unchecked Sendable { private let l = NSLock(); private var s: Set<String> = []; func new(_ x: String) -> Bool { l.withLock { !s.contains(x) } }; var count: Int { l.withLock { s.count } }; func add(_ x: String) { l.withLock { _ = s.insert(x) } } }
    struct Delta: Sendable { var recent: [String] = []; var files: [(rel: String, e: Entry)]; var bytes: Int64; var total: Int64; var count: Int }

    /// Files that are new or changed since they were last copied. Also makes folders and links, and sets aside our copies of files the tool has since removed.
    func delta() throws -> Delta {
        try bound?.check(); try dst.check(); let all = try FS.walk(src, job: job), fresh = Int64((Date().timeIntervalSince1970 - 600) * 1e9); var recent: [String] = []
        try src.check()     // an empty folder in its place must never look like files the tool removed
        if let why = StoreCatalog.barrier(all, in: src, tool: usedFrom ?? src.path, mixesCapitals: mixesCapitals) { throw oops(.notMet, why) }
        var out: [(rel: String, e: Entry)] = [], bytes: Int64 = 0, total: Int64 = 0, count = 0, seen = Set<String>()
        for (rel, e) in all {
            switch e.kind {
            case .dir: if try FS.look(rel, in: dst)?.kind != .dir { try clear(rel); try FS.mkdir(rel, in: dst, new: true); job.did() }
            case .link:
                guard let to = FS.readlink(rel, in: src) else { continue }        // gone again; the next pass notices
                if FS.readlink(rel, in: dst) != to { try clear(rel); try FS.symlink(to, at: rel, in: dst) }
            case .other: throw oops(.notMet, "\(Text.safe(rel)) is a live socket or device, so this folder was not moved.")
            case .file:
                seen.insert(rel); total += e.size; count += 1
                if e.mtime > fresh, FS.isLines(rel) { recent.append(rel) }
                if let r = manifest[rel], r.matches(e) { continue }     // verify() reads back every row that is not verified
                out.append((rel, e)); bytes += e.size
            }
        }
        for (rel, _) in manifest.all where !seen.contains(rel) {
            try clear(rel); manifest[rel] = nil
        }
        return Delta(recent: recent, files: out, bytes: bytes, total: total, count: count)
    }
    /// Lists the whole copy again. A file whose size, dates or file id are not what they were when it was read back is read again; one that has gone is copied again. Returns how many.
    func checkDestination() throws -> Int {
        try bound?.check(); let rows = manifest.all; var there: [String: Entry] = [:], n = 0
        for (rel, e) in try FS.walk(dst, job: job) where e.kind == .file { if rows[rel] == nil { try setAside(rel); n += 1 } else { there[rel] = e } }
        for (rel, r) in rows where !r.isStill(there[rel]) { if there[rel] == nil { manifest[rel] = nil } else { manifest[rel]!.verified = false }; n += 1 }
        return n
    }
    /// The last look, at just the files in use lately, because it takes no time.
    func unchanged(_ d: Delta) throws -> Bool { try d.recent.allSatisfy { rel in try manifest[rel]?.matches(FS.look(rel, in: src)) ?? false } }
    /// A file written in the last ten minutes that stops in the middle of a record.
    func halfway(_ d: Delta) throws -> String? {
        try d.recent.first { rel in do { let f = try File(rel, in: src, O_RDONLY), n = try f.info.size; return try n > 0 && f.bytes(from: n - 1, to: n).first != 10 } catch let x as PosixError where x.no == ENOENT { return true } }
    }
    /// The tool deleted or renamed this file while we were copying. Our copy is kept, outside the store.
    private func setAside(_ rel: String) throws {
        try FS.mkdir(dst.path + "-removed"); let base = try Folder(dst.path + "-removed")
        let name = String(rel.replacingOccurrences(of: "/", with: "__").suffix(200)); var to = name, n = 1
        while try FS.look(to, in: base) != nil { n += 1; to = "\(n)-" + name }
        try FS.renameNew(rel, in: dst, to, in: base)
    }
    private func clear(_ rel: String) throws { if try FS.look(rel, in: dst) != nil { try setAside(rel) } }

    static let width = 32
    func copy(_ d: Delta, width: Int = Self.width) throws {
        try Work.each(d.files.sorted { $0.e.size > $1.e.size }, width: width, job: job) { item in
            do { try onDrive(); try copyOne(item.rel); job.did() }
            catch let e as PosixError where e.no == ENOENT { guard try FS.look(item.rel, in: src) == nil else { throw e } }   // gone at the source; the next pass notices
        }
    }
    private func copyOne(_ rel: String) throws {
        let from = try File(rel, in: src, O_RDONLY), e = try from.info, big = e.size > 32 << 20
        if big { _ = fcntl(from.fd, F_NOCACHE, 1) }
        let mode = modes[rel] ?? (sourceIsNetwork ? 0o600 : e.mode); manifest[rel] = nil
        if let there = try FS.look(rel, in: dst) { if there.kind == .file { try FS.unlink(rel, in: dst) } else { try setAside(rel) } }
        var h = SHA256(); let cloned = cloneSeed(rel, e)       // ours, in our own folder that nothing uses yet
        if cloned { FS.mode(rel, in: dst, 0o600) } else if e.size > 64 << 20 { try bound?.check(adding: e.size) }
        let out = try File(rel, in: dst, O_RDWR | (cloned ? 0 : O_CREAT | O_EXCL), noCache: big)
        if let bound, try out.info.dev != bound.dev { throw oops(.notMet, "\(bound.root?.title ?? "The disk") changed during the copy.") }
        do { try Hash.feed(from, &h, from: 0, to: e.size, job: job) { if !cloned { try out.fill($0, at: $1) }; try onDrive() }; if !cloned { try out.length(e.size) } }
        catch let x as PosixError where x.no == ESTALE { return }   // got shorter while being read; no row, so the next pass copies it whole
        if big { try out.settle() }
        if try !Attrs.copy(from, out) { lost.add(rel) }
        if !targetIsNetwork { FS.mode(rel, in: dst, mode) }; FS.setDates(rel, in: dst, mtime: e.mtime); out.setBorn(e.born)
        manifest[rel] = Row(size: e.size, mtime: e.mtime, sha: Hash.hex(h), mode: mode, verified: false, kept: nil, from: e.ctime, fromIno: e.ino)
    }
    /// Only a guess that saves space: verify() compares it with the source like any other copy.
    private func cloneSeed(_ rel: String, _ e: Entry) -> Bool {
        guard let seed, badSeed.new(rel), let s = FS.lstat(seed + "/" + rel), s.kind == .file, s.size == e.size, s.mtime == e.mtime else { return false }
        return FS.at(rel, in: dst) { clonefileat(AT_FDCWD, seed + "/" + rel, $0, $1, UInt32(CLONE_NOFOLLOW)) } == 0
    }

    /// Reads the new copy back, past the cache. Returns the files that did not match; their rows are dropped so they are copied again.
    func verify(width: Int = Self.width) throws -> [String] {
        let todo = manifest.all.filter { !$0.value.verified }.sorted { $0.value.size > $1.value.size }, lock = NSLock(); var bad: [String] = []
        try Work.each(todo, width: width, job: job) { rel, r in
            try onDrive(); var got: (sha: String, e: Entry)?
            do { let f = try File(rel, in: dst, O_RDONLY, noCache: true, ours: true), e = try f.info; if e.size == r.size { var h = SHA256(); try Hash.feed(f, &h, from: 0, to: e.size, job: job); got = (Hash.hex(h), e) } } catch let x as PosixError where x.no == ENOENT || x.no == ESTALE { }
            if let got, got.sha == r.sha { var ok = r; ok.verified = true; ok.seen = got.e.mtime; ok.changed = got.e.ctime; ok.ino = got.e.ino; manifest[rel] = ok; job.did() } else { manifest[rel] = nil; lock.withLock { bad.append(rel); badSeed.add(rel) } }
        }
        return bad
    }
    /// Tags, permissions and dates of every folder, and tags and permissions of the one that holds them all.
    func folderDates() throws {
        try src.check(); guard let top = try FS.look(".", in: src) else { return }
        for (rel, e) in try FS.walk(src, job: job).filter({ $0.e.kind == .dir }) + [(".", top)] {
            do {
                if try !Attrs.copy(File(rel, in: src, O_RDONLY), File(rel, in: dst, O_RDONLY)) { lost.add(rel) }
                if !targetIsNetwork { FS.mode(rel, in: dst, sourceIsNetwork ? 0o700 : e.mode | 0o700) }
                // An older date would also move the creation date back, and that is half of how our own folder is known. The next new file changes it anyway.
                if rel != "." { FS.setDates(rel, in: dst, mtime: e.mtime) }; job.did()
            } catch let x as PosixError where x.no == ENOENT { continue }        // gone again
        }
    }
}
