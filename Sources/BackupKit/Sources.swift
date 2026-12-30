import Foundation
import CryptoKit
import HelperCore

struct Source: Sendable {
    enum Kind { case claude, codex, antigravity, transcripts, t3, setup, chat }
    let id: String
    let title: String
    let kind: Kind
    let roots: [URL]

    static func standard(home: URL, extra: [(path: String, names: FolderNames)] = []) -> [Source] {
        let codex = home.appending(path: ".codex")
        let gemini = home.appending(path: ".gemini/antigravity")
        let fm = FileManager.default, names = ((try? fm.contentsOfDirectory(atPath: home.path)) ?? []).sorted()
        // More accounts have folders of their own beside the usual one. Only those with chats in them count.
        func others(_ prefix: String, _ inside: [String]) -> [URL] {
            names.filter { $0.hasPrefix(prefix) }.map { home.appending(path: $0) }.filter { folder in inside.contains { fm.fileExists(atPath: folder.appending(path: $0).path) } }
        }
        func code(_ folder: URL) -> String { "-" + digest(Data(folder.path.utf8)).prefix(10) }
        var result = ([codex] + others(".codex-", ["sessions", "archived_sessions"])).enumerated().map { index, folder in
            Source(id: "codex-sessions" + (index == 0 ? "" : code(folder)), title: "Codex sessions and archive" + (index == 0 ? "" : ", " + Text.safe(folder.lastPathComponent)), kind: .codex,
                   roots: [folder.appending(path: "sessions"), folder.appending(path: "archived_sessions")])
        }
        result += [
            Source(id: "antigravity-conversations", title: "Antigravity conversations", kind: .antigravity,
                   roots: [gemini.appending(path: "conversations")]),
            Source(id: "antigravity-transcripts", title: "Antigravity transcripts", kind: .transcripts,
                   roots: Self.variants.map { home.appending(path: ".gemini/\($0)/brain") }),
            Source(id: "t3-earlier", title: "T3 messages, earlier version", kind: .t3, roots: [home.appending(path: ".t3/userdata/state.sqlite")]),
            Source(id: "t3", title: "T3 messages", kind: .t3, roots: [home.appending(path: ".t3/userdata/statev2.sqlite")]),
            Source(id: "codex-setup", title: "Codex setup", kind: .setup, roots: [codex]),
            Source(id: "antigravity-setup", title: "Antigravity setup", kind: .setup, roots: [gemini])
        ]
        // An added folder has a saved name of its own. One that is only found here has the same kind of name, so its backup goes on when it is added.
        var claude = [(home.appending(path: ".claude"), "")]
        for f in extra { claude.append((f.path.hasPrefix("~/") ? home.appending(path: String(f.path.dropFirst(2))) : URL(fileURLWithPath: f.path).standardizedFileURL, "-" + f.names.backup)) }
        for root in others(".claude-", ["projects"]) where !claude.contains(where: { $0.0.path == root.path }) {
            let name = "-" + Text.shortHash(root.path); claude.append((root, claude.contains { $0.1 == name } ? name + code(root) : name))
        }
        for (root, suffix) in claude {
            result.append(Source(id: "claude-projects" + suffix, title: "Claude projects", kind: .claude,
                                 roots: [root.appending(path: "projects")]))
            result.append(Source(id: "claude-setup" + suffix, title: "Claude setup", kind: .setup, roots: [root]))
        }
        return result
    }

    /// The Antigravity app, its command line and its editor each keep a folder of their own.
    static let variants = ["antigravity", "antigravity-cli", "antigravity-ide"]
    /// Where else it keeps chats: the server that other apps start, what an update set aside, and its folder on other systems. Search reads the same ones. Each has a name of its own, so that nothing is mixed.
    static let further = [(name: "antigravity-acp", path: ".gemini/antigravity-acp"), (name: "antigravity-backup", path: ".gemini/antigravity-backup"), (name: "antigravity-config", path: ".config/antigravity")]

    /// Where a file goes in the backup. The same name can be in two of these folders, so the later ones have the folder's own name in front.
    /// Codex moves a finished chat to its archive under the same name with its ID in it. That one is still the same chat.
    func saved(_ path: String, in index: Int) -> String {
        switch kind {
        case .transcripts: return roots[index].deletingLastPathComponent().lastPathComponent + "/" + path
        case .codex where index > 0 && UUID(uuidString: identity(path)) == nil: return roots[index].lastPathComponent + "/" + path
        default: return path
        }
    }

    static func explicit(_ sources: [String: URL]) -> [Source] {
        var result: [Source] = []
        for id in sources.keys.sorted() {
            guard let root = sources[id] else { continue }
            if id == "codex-archive", sources["codex-sessions"] != nil { continue }
            let kind: Kind
            switch id {
            case "codex-sessions", "codex-archive", "codex": kind = .codex
            case "claude-projects", "claude": kind = .claude
            case "antigravity-conversations", "antigravity": kind = .antigravity
            case "antigravity-transcripts": kind = .transcripts
            case "t3", "t3-messages": kind = .t3
            default: kind = id.hasSuffix("setup") ? .setup : .chat
            }
            var roots = [root]
            if id == "codex-sessions", let archive = sources["codex-archive"] { roots.append(archive) }
            if kind == .t3 && root.pathExtension != "sqlite" { roots = [root.appending(path: "statev2.sqlite")] }
            result.append(Source(id: id, title: Text.safe(id), kind: kind, roots: roots))
        }
        return result
    }

    func accepts(_ path: String) -> Bool {
        if Self.mayHoldLogin(path) { return false }
        return switch kind {
        case .setup: Setup.accepts(path)
        case .t3: false
        case .transcripts: ["transcript.jsonl", "transcript_full.jsonl"].contains((path as NSString).lastPathComponent)
        case .claude: path.hasSuffix(".jsonl") || !Self.isPicture(path) && !Self.isDatabase(path)
        case .codex: path.hasSuffix(".jsonl") || path.hasSuffix(".jsonl.zst")
        case .antigravity: path.hasSuffix(".pb") || path.hasSuffix(".db") || path.hasSuffix(".jsonl")
        case .chat: path.hasSuffix(".jsonl") || path.hasSuffix(".jsonl.zst") || path.hasSuffix(".pb")
        }
    }

    /// Judged whatever the case. Folders are named after projects, such as "token-meter", so only a folder that is surely for logins counts.
    static func mayHoldLogin(_ path: String) -> Bool {
        let parts = path.lowercased().utf8.split(separator: 47).map { String(decoding: $0, as: UTF8.self) }
        guard let name = parts.last else { return false }
        return parts.contains { $0 == "secrets" || $0.hasPrefix(".credentials") || $0 == "auth.json" }
            || ["token", "credential", "secret"].contains(where: name.contains) || name.hasPrefix(".env") || name.hasSuffix(".pem") || name.hasSuffix(".key")
            || PrivateNames.has(name) || ["settings.json", "settings.local.json", ".mcp.json", ".claude.json", "config.toml"].contains(name)
    }
    /// Claude keeps long results and notes beside its chats, and the chats point to them. Screenshots are not backed up.
    static func isPicture(_ path: String) -> Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tif", "tiff"].contains((path as NSString).pathExtension.lowercased())
    }
    static func isDatabase(_ path: String) -> Bool {
        let name = path.lowercased()
        return [".db", ".db3", ".sqlite", ".sqlite3", ".vscdb", "-wal", "-shm", "-journal", ".sock", ".lock"].contains(where: name.hasSuffix)
    }
    private static func hasDatabaseInside(_ file: URL) -> Bool {
        guard !["jsonl", "txt", "md", "json", "png", "jpg", "jpeg", "webp", "gif", "pdf", "html", "csv", "log"].contains(file.pathExtension.lowercased()),
              let input = try? openReader(file) else { return false }
        defer { try? input.close() }
        return (try? input.read(upToCount: 16)) == Data("SQLite format 3\0".utf8)
    }

    func identity(_ path: String) -> String {
        guard kind == .codex else { return path }
        let leaf = (path as NSString).lastPathComponent
        let stem = String(leaf.dropLast(leaf.hasSuffix(".zst") ? 10 : 6))
        if let uuid = UUID(uuidString: String(stem.suffix(36))) { return uuid.uuidString.lowercased() }
        return path.hasSuffix(".zst") ? String(path.dropLast(4)) : path         // two folders can hold the same plain name
    }

    /// `trouble`: a folder inside that cannot be read. The rest is still visited. `other`: files that are not saved, so that they can be named.
    func scan(_ root: URL, trouble: (Error) -> Void, other: (String) -> Void = { _ in }, visit: (URL, String) throws -> Void) throws {
        func walk(_ dir: URL, _ prefix: String) throws {
            let contents = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            for file in contents {
                let name = file.lastPathComponent
                // Chat folders are named after projects ("author-site", "token-meter"), so only setup files are judged by words.
                // Beside these transcripts are pictures and web pages. Only the way to the transcript is followed.
                if kind == .transcripts, let way = [0: name.hasPrefix(".") ? "" : name, 1: ".system_generated", 2: "logs"][prefix.split(separator: "/").count], way != name { continue }
                if kind == .setup ? Setup.excluded(name) : name.hasPrefix(".") && kind != .transcripts || name.lowercased() == "secrets" { continue }
                if kind == .setup && prefix.isEmpty && !Setup.accepts(name) && !["rules","skills"].contains(name) {
                    continue
                }
                var info = stat()
                if lstat(file.path, &info) != 0 {
                    if errno != ENOENT { trouble(ArchiveError.unreadable) }
                    continue                                // deleted since the folder was read
                }
                let path = prefix + name
                if info.st_mode & S_IFMT == S_IFDIR {
                    if kind == .setup && prefix.isEmpty && !["rules","skills"].contains(name) { continue }
                    do { try walk(file, path + "/") } catch { if !absent(file) { trouble(ArchiveError.unreadable) } }
                } else if info.st_mode & S_IFMT == S_IFREG && accepts(path) && !(kind == .claude && Self.hasDatabaseInside(file)) {
                    do { try visit(file, path) } catch { if !absent(file) { trouble(error) } }
                } else if kind != .setup && kind != .transcripts && !(kind == .antigravity && Self.isDatabase(path)) {
                    other(path)
                }
            }
        }
        let real = root.resolvingSymlinksInPath()
        // The folder may have been moved and linked, but not to a place for logins.
        guard !Self.mayHoldLogin(real.path + "/x"), !Self.mayHoldLogin(root.path + "/x") else { throw ArchiveError.unsafePath }
        try walk(real, "")
    }
}

func withScratch<T>(_ body: (URL) throws -> T) throws -> T {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try directory(folder, create: true, exclusive: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try body(folder.appending(path: "input"))
}

extension Source {
    func save(_ file: URL, path: String, stamp: Stamp, old: Entry?, in folder: OpenFolder, made: NewParts = NewParts(), bad: (String) -> Void = { _ in }) throws -> Entry {
        var complete = false
        defer { if !complete { made.undo(in: folder) } }
        func consume(_ url: URL) throws -> Entry {
            let input = try openReader(url)
            defer { try? input.close() }
            let restorePath = path.hasSuffix(".zst") ? String(path.dropLast(4)) : path
            return try saveStream(input, old: old, folder: folder, key: identity(path), path: restorePath, stamp: stamp, packed: file.pathExtension == "zst", made: made, bad: bad)
        }
        let entry: Entry
        let scratch = kind == .antigravity ? stamp.size : 0
        if scratch > 0, let free = freeBytes(FileManager.default.temporaryDirectory), free < scratch + 2_000_000_000 { throw ArchiveError.scratchFull }
        if kind == .antigravity && file.pathExtension == "db" {
            entry = try withScratch { try ReadOnlyStore(file).snapshot(to: $0); try ReadOnlyStore($0, still: true).examine(); return try consume($0) }
        } else if kind == .setup {
            let data = try Setup.copy(file)
            entry = try withScratch { try data.write(to: $0, options: .withoutOverwriting); return try consume($0) }
        } else {
            entry = try consume(file)
        }
        let latest = try Stamp(file)
        if latest != stamp {
            // Retain a stable prefix even if an active chat grew during the transfer.
            guard file.pathExtension == "jsonl", latest.inode == stamp.inode, latest.size > entry.bytes,
                  entry.bytes >= stamp.size else { throw ArchiveError.changed }
            let check = try openReader(file)
            defer { try? check.close() }
            var hash = SHA256()
            var remaining = entry.bytes
            while remaining > 0 {
                try checkLoad()
                let n = Int(min(remaining, Int64(Part.limit)))
                guard let data = try check.read(upToCount: n), !data.isEmpty else { throw ArchiveError.changed }
                hash.update(data: data)
                remaining -= Int64(data.count)
            }
            guard hex(hash.finalize()) == entry.hash else { throw ArchiveError.changed }
        }
        complete = true
        return entry
    }
}
