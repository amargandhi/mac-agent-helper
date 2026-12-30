import CryptoKit
import Foundation

/// The names one added Claude folder is known by in moves and backups. Shared chats have names of their own, in SyncKit. They are saved, so a folder keeps its names whatever happens to the list.
public struct FolderNames: Codable, Sendable, Equatable { public var storage: String, backup: String
    public init(storage: String, backup: String) { self.storage = storage; self.backup = backup } }

extension Config {
    /// Each added Claude folder once, as the owner wrote it, with its names. Two folders never share a name.
    public var claudeFolders: [(path: String, names: FolderNames)] {
        var seen: Set<String> = []
        return extraClaudeConfigDirs.compactMap { dir in
            guard let k = known(Self.plain(dir)), let n = folderNames?[k], seen.insert(k).inserted else { return nil }
            return (dir, n)
        }
    }
    /// The same for another list, before it is saved.
    public func folders(as dirs: [String]) -> [(path: String, names: FolderNames)] { var c = self; c.extraClaudeConfigDirs = dirs; c.nameFolders(); return c.claudeFolders }
    /// Gives new folders their names. The names of a folder that was taken off the list stay reserved, because its copies are still there.
    /// The first folder gets the names earlier versions gave it, so its moves and backups go on. One that would share them gets its own.
    mutating func nameFolders() {
        var all = folderNames ?? [:]
        for dir in extraClaudeConfigDirs {
            let key = Self.plain(dir), long = (dir as NSString).expandingTildeInPath, own = Self.mark(key); guard all[key] == nil else { continue }
            // Capitals make a different folder only on some drives. When that cannot be seen now, it counts as the one we know.
            if let same = all.keys.first(where: { $0.lowercased() == key.lowercased() }), Self.isAnother(same, key) != true { continue }
            func free(_ old: String, _ of: KeyPath<FolderNames, String>) -> String { old.isEmpty ? own : all.values.contains { $0[keyPath: of] == old } ? old + "-" + own : old }
            all[key] = FolderNames(storage: free(Text.shortHash(long), \.storage), backup: free(Text.shortHash(URL(fileURLWithPath: long).path), \.backup))
        }
        folderNames = all.isEmpty ? nil : all
    }
    private func known(_ key: String) -> String? { guard let f = folderNames else { return nil }; return f[key] != nil ? key : f.keys.filter { $0.lowercased() == key.lowercased() }.min() }
    /// The written path without "~", "." or "..". Never asks the drive, which may not answer.
    static func plain(_ path: String) -> String {
        var out: [Substring] = []
        for p in (path as NSString).expandingTildeInPath.split(separator: "/") where p != "." { if p == ".." { _ = out.popLast() } else { out.append(p) } }
        return "/" + out.joined(separator: "/")
    }
    private static func mark(_ key: String) -> String { SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() }
    private static func isAnother(_ a: String, _ b: String) -> Bool? { var x = stat(), y = stat(); return stat(a, &x) == 0 && stat(b, &y) == 0 ? x.st_dev != y.st_dev || x.st_ino != y.st_ino : nil }
}
