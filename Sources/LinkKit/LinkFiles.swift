import Foundation
import Darwin
import CryptoKit
import HelperCore

/// The app's block in the owner's authorized_keys. Only the lines between the two marks are ever changed.
enum AuthorizedKeys {
    enum Edit: Equatable { case same, write(Data), malformed }

    /// The file with the app's block made to hold exactly `lines`, or the reason it cannot be.
    /// Every byte outside the marks is kept. A file with no block gets one at its end; an empty list takes the block, marks and all, away.
    /// Marks that do not make exactly one pair, begin before end, are malformed, and nothing is changed.
    static func edit(_ old: Data?, lines: [String]) -> Edit {
        let b = [UInt8](old ?? Data())
        var starts: [Int] = [], begins: [Int] = [], ends: [Int] = []
        var i = 0
        while i <= b.count {
            let e = b[i...].firstIndex(of: 10) ?? b.count
            starts.append(i)
            let line = String(decoding: b[i..<e], as: UTF8.self).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\r")))
            if line == LinkPaths.beginMark { begins.append(starts.count - 1) } else if line == LinkPaths.endMark { ends.append(starts.count - 1) }
            if e == b.count { break }; i = e + 1
        }
        let block: [UInt8] = lines.isEmpty ? [] : Array(([LinkPaths.beginMark] + lines + [LinkPaths.endMark]).map { $0 + "\n" }.joined().utf8)
        var out: [UInt8]
        switch (begins.count, ends.count) {
        case (0, 0):
            if block.isEmpty { return .same }
            out = b; if let l = out.last, l != 10 { out.append(10) }; out += block
        case (1, 1) where begins[0] < ends[0]:
            let from = starts[begins[0]], endLine = ends[0]
            let to = endLine + 1 < starts.count ? starts[endLine + 1] : b.count
            out = Array(b[..<from]) + block + Array(b[to...])
        default: return .malformed
        }
        return out == b ? .same : .write(Data(out))
    }

    /// Does a copy set aside earlier read as an authorized_keys from before the app's first change? Not empty, every line blank,
    /// a comment or a key (options may come first), at least one key, and none of the app's marks.
    static func looksLikeFormer(_ d: Data) -> Bool {
        guard !d.isEmpty, let t = String(data: d, encoding: .utf8) else { return false }
        func isType(_ w: Substring) -> Bool { w.hasPrefix("ssh-") || w.hasPrefix("ecdsa-sha2-") || w.hasPrefix("sk-") }
        func isBlob(_ w: Substring) -> Bool { w.utf8.count >= 16 && w.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 43 || $0 == 47 || $0 == 61 } }
        var keys = 0
        for raw in t.split(separator: "\n", omittingEmptySubsequences: false) {
            let l = raw.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\r")))
            if l.isEmpty { continue }
            if l == LinkPaths.beginMark || l == LinkPaths.endMark { return false }
            if l.hasPrefix("#") { continue }
            let w = l.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let i = w.firstIndex(where: isType), i + 1 < w.count, isBlob(w[i + 1]) else { return false }
            keys += 1
        }
        return keys > 0
    }

    /// One line for a trusted Mac.
    static func line(agentbar: String, uuid: String, key: LinkCheck.Key) -> String {
        let path = LinkCheck.needsQuotes(agentbar) ? "'" + agentbar + "'" : agentbar
        return "command=\"\(path) peer-gate \(uuid)\",restrict \(key.line)"
    }
}

/// Small file helpers: atomic writes in the same folder, and reads that tell a missing file from a refused one.
enum LinkFile {
    enum Read { case data(Data), missing, failed(Int32) }
    static func read(_ u: URL, most: Int = 4_000_000) -> Read {
        let fd = open(u.path, O_RDONLY | O_NOFOLLOW); guard fd >= 0 else { return errno == ENOENT ? .missing : .failed(errno) }; defer { close(fd) }
        var st = stat(); guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return .failed(EINVAL) }
        guard Int(st.st_size) <= most else { return .failed(EFBIG) }
        var d = Data(), buf = [UInt8](repeating: 0, count: 65_536)
        while true { let n = Darwin.read(fd, &buf, buf.count); if n < 0 { if errno == EINTR { continue }; return .failed(errno) }; if n == 0 { break }; d.append(contentsOf: buf[0..<n]); if d.count > most { return .failed(EFBIG) } }
        return .data(d)
    }
    /// Writes `d` to a temporary file beside `u`, with `mode`, flushed, then renames it over `u`.
    static func write(_ d: Data, to u: URL, mode: mode_t) throws {
        let dir = u.deletingLastPathComponent(), tmp = dir.appending(path: "." + u.lastPathComponent + ".mah-" + UUID().uuidString.prefix(8))
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode); guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        var ok = false; defer { if !ok { unlink(tmp.path) } }
        do {
            defer { close(fd) }
            guard fchmod(fd, mode) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            try d.withUnsafeBytes { p in var off = 0
                while off < p.count { let n = Darwin.write(fd, p.baseAddress! + off, p.count - off); if n < 0 { if errno == EINTR { continue }; throw POSIXError(.init(rawValue: errno) ?? .EIO) }; off += n } }
            guard fsync(fd) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        }
        guard rename(tmp.path, u.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        ok = true
    }
    /// Steps tests can break or watch. Nothing in the app sets these.
    enum Step: Sendable { case readBack }
    @TaskLocal static var breaks: Step?
    /// Runs just before `replace` looks at the file a last time and renames, for tests to change the file meanwhile.
    @TaskLocal static var beforeRename: (@Sendable (URL) -> Void)?

    enum Replace: Error, Equatable { case changed, link, failed(Int32) }

    /// Replaces `u` with `d` only if it still holds `old` (nil: it must still be missing). Like HelperCore's WholeFile, with the mode kept:
    /// a temporary file beside it, flushed and read back; then the file is read once more just before the rename, and a symlink there is refused.
    /// The rename swaps the two, so whatever was there at that instant is still in hand: if it is not `old`, it is put back and this throws `changed`.
    static func replace(_ u: URL, with d: Data, expecting old: Data?, mode: mode_t) throws {
        let tmp = u.deletingLastPathComponent().appending(path: "." + u.lastPathComponent + ".mah-" + UUID().uuidString.prefix(8))
        try writeNew(d, at: tmp, mode: mode)
        var placed = false; defer { if !placed { unlink(tmp.path) } }
        beforeRename?(u)
        if isSymlink(u) { throw Replace.link }
        switch read(u, most: max(4_000_000, old?.count ?? 0)) {
        case .data(let x): guard x == old else { throw Replace.changed }
        case .missing: guard old == nil else { throw Replace.changed }
        case .failed(let e): throw e == ELOOP ? Replace.link : Replace.failed(e)
        }
        guard let old else {
            guard renamex_np(tmp.path, u.path, UInt32(RENAME_EXCL)) == 0 else { throw errno == EEXIST ? Replace.changed : Replace.failed(errno) }
            placed = true; return
        }
        guard renamex_np(tmp.path, u.path, UInt32(RENAME_SWAP)) == 0 else {
            if errno == ENOENT { throw Replace.changed }
            guard errno == ENOTSUP else { throw Replace.failed(errno) }
            guard rename(tmp.path, u.path) == 0 else { throw Replace.failed(errno) }
            placed = true; return
        }
        // `tmp` now holds what was at `u` at the instant of the swap. Only the version that was read may go.
        if !isSymlink(tmp), case .data(let x) = read(tmp, most: max(4_000_000, old.count)), x == old { return }
        // Something else got in between: it goes back, or, if that fails, it stays beside the file under the temporary name.
        if renamex_np(tmp.path, u.path, UInt32(RENAME_SWAP)) != 0 { placed = true }
        throw Replace.changed
    }

    /// A copy that must not exist yet: written to a temporary name, read back, then moved into place without replacing anything,
    /// and read back there too. On any failure the temporary file is removed and nothing is at `u`.
    static func createOnce(_ d: Data, at u: URL, mode: mode_t) -> Bool {
        let tmp = u.deletingLastPathComponent().appending(path: "." + u.lastPathComponent + ".mah-" + UUID().uuidString.prefix(8))
        guard (try? writeNew(d, at: tmp, mode: mode)) != nil else { return false }
        var placed = false; defer { if !placed { unlink(tmp.path) } }
        guard renamex_np(tmp.path, u.path, UInt32(RENAME_EXCL)) == 0 else { return false }
        placed = true
        if case .data(let back) = read(u, most: Int.max), back == d { return true }
        unlink(u.path)                                  // ours, just made, and not what was meant: it must not count
        return false
    }

    /// A new file with `d`, `mode`, flushed and read back. Removed again if any of that fails.
    private static func writeNew(_ d: Data, at u: URL, mode: mode_t) throws {
        let fd = open(u.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode); guard fd >= 0 else { throw Replace.failed(errno) }
        var ok = false; defer { if !ok { unlink(u.path) } }
        do {
            defer { close(fd) }
            guard fchmod(fd, mode) == 0 else { throw Replace.failed(errno) }
            try d.withUnsafeBytes { p in var off = 0
                while off < p.count { let n = Darwin.write(fd, p.baseAddress! + off, p.count - off); if n < 0 { if errno == EINTR { continue }; throw Replace.failed(errno) }; off += n } }
            guard fsync(fd) == 0 else { throw Replace.failed(errno) }
        }
        guard breaks != .readBack, case .data(let back) = read(u, most: Int.max), back == d else { throw Replace.failed(EIO) }
        ok = true
    }
    /// Only in iCloud: the file is listed here, but its bytes are not (SF_DATALESS). Reading it fails until iCloud brings it back.
    static func isDataless(_ u: URL) -> Bool { var st = stat(); return lstat(u.path, &st) == 0 && st.st_flags & UInt32(SF_DATALESS) != 0 }
    static func isSymlink(_ u: URL) -> Bool { var st = stat(); return lstat(u.path, &st) == 0 && st.st_mode & S_IFMT == S_IFLNK }
    static func mode(_ u: URL) -> mode_t? { var st = stat(); return stat(u.path, &st) == 0 ? st.st_mode & 0o7777 : nil }
    static func hash(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
}
