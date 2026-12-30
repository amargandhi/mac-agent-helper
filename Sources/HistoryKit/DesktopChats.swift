import Darwin
import Foundation
import HelperCore

/// Only the two chat ids are read. The folder names say whose chat it is.
struct DesktopChats {
    let folder: URL
    struct Stamp: Equatable { var size: Int64, seconds: Int, nanos: Int
        init(_ s: stat) { size = s.st_size; seconds = s.st_mtimespec.tv_sec; nanos = s.st_mtimespec.tv_nsec }
    }
    var read: [Int64: Stamp] = [:], looked = false

    private func names(_ url: URL) -> [String] {
        var s = stat()
        guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR else { return [] }
        return (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
    }
    mutating func changes() -> [ChatOwner] {
        var rows: [ChatOwner] = []
        for a in names(folder) where ChatOwner.uuid(a) {
            let account = folder.appending(path: a), who = Text.shortHash(a)
            for o in names(account) where ChatOwner.uuid(o) {
                let place = account.appending(path: o), org = Text.shortHash(o)
                for file in names(place) where file.hasPrefix("local_") && file.hasSuffix(".json") && file.utf8.count > 11 && Clean.mayOpen(file) {
                    let path = place.appending(path: file).path, key = UsageItem.key(path)
                    var s = stat()
                    guard lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1, s.st_size > 0, s.st_size <= 16 << 20,
                          read[key] != Stamp(s), let ids = Self.ids(path, s) else { continue }
                    read[key] = Stamp(s)
                    for id in ids { rows.append(.init(chat: id, at: 0, who: who, org: org)) }
                }
            }
        }
        return rows
    }
    private static func ids(_ path: String, _ expected: stat) -> Set<String>? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC); guard fd >= 0 else { return nil }; defer { close(fd) }
        var s = stat()
        func same() -> Bool { fstat(fd, &s) == 0 && s.st_nlink == 1 && UsageFiles.ID(s) == UsageFiles.ID(expected) && Stamp(s) == Stamp(expected) }
        guard same() else { return nil }
        // The live file can be truncated under us, so take a bounded copy and check it again.
        let n = Int(expected.st_size), p = UnsafeMutablePointer<UInt8>.allocate(capacity: n); defer { p.deallocate() }
        guard pread(fd, p, n, 0) == n, same() else { return nil }
        let b = UsageBytes(p: p, end: n)
        var current: String?, prior: [String] = []
        guard b.isWhole({ k, v, e in
            if k == "cliSessionId", e - v <= 1026 { current = b.text(v, e) }
            if k == "priorCliSessionIds", !JSONDepth.isTooDeep(Data(bytes: p + v, count: e - v), limit: 1) { prior = (try? JSONDecoder().decode([String].self, from: Data(bytes: p + v, count: e - v))) ?? [] }
        }), let current, let chat = Clean.label(current, limit: 160) else { return [] }
        var ids: Set = [chat]
        for id in prior where id.utf8.count <= 1024 { if let name = Clean.label(id, limit: 160) { ids.insert(name) } }
        return ids
    }
}
