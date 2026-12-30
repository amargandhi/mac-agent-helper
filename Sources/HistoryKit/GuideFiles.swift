import Darwin
import Foundation
import HelperCore

/// Memories and skills are changed where they lie, and then the words before are gone. Each version is kept once, in the same place as those of AGENTS.md.
/// Looked at with the walk over the chats. A file that has the same size and date as last time is not opened. HistoryEngine's indexing flag gives the worker sole use of this.
final class GuideFiles: @unchecked Sendable {
    struct Folder: Sendable, Equatable { var url: URL, kind: JobCard.Rule.Kind }
    private struct Item: Sendable { var path: String, mark: String, kind: JobCard.Rule.Kind, changed: Double, size: Int }
    var clock: @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }
    private(set) var opened = 0
    private var seen: [String: String] = [:], cleared: String?, passed: Double?
    private static let files = 5000, depth = 5

    /// `folders`: the chat folders that are counted. `home`: nil when a test names its own, so nothing else is looked at.
    static func places(_ folders: [URL], home: URL?) -> [Folder] {
        var out: [Folder] = []
        for f in folders { let base = f.deletingLastPathComponent()
            switch f.lastPathComponent {
            case "projects": out += [.init(url: f, kind: .memory), .init(url: base.appending(path: "agent-memory"), kind: .memory), .init(url: base.appending(path: "skills"), kind: .skill)]
            case "sessions": out += [.init(url: base.appending(path: "memories"), kind: .memory), .init(url: base.appending(path: "memories_v2"), kind: .memory), .init(url: base.appending(path: "skills"), kind: .skill)]
            default: break } }
        if let home { out += [.init(url: home.appending(path: ".agents/skills"), kind: .skill), .init(url: home.appending(path: ".gemini/config/skills"), kind: .skill)] }
        return out.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// Gives how many versions are new. Every half hour at most, or when all the chats were looked through.
    func run(_ db: Database, _ places: [Folder], home: String, walked: Bool, rest: Double?) async throws -> Int {
        let now = clock(); guard walked || passed.map({ now - $0 >= 1800 }) ?? true else { return 0 }
        let (isOn, last) = try await db.reading { try (SavedPart.guides.isOn($0), $0.get("records.chats")) }
        guard isOn else { seen = [:]; return 0 }
        // The owner cleared what chats said. What the files say today is written down again.
        if last != cleared { seen = [:]; cleared = last }
        passed = now
        let items = places.flatMap { Self.look($0) }.prefix(Self.files).filter { seen[$0.path] != $0.mark }
        var pace = Pace(rest: rest ?? 0, end: .infinity), fresh = 0, from = items.startIndex
        while from < items.endIndex, !Task.isCancelled {
            let some = items[from..<min(items.endIndex, from + 20)]; from = some.endIndex
            let read = some.compactMap { i in Self.read(i).map { (i, $0) } }, at = Date().timeIntervalSince1970; opened += some.count
            fresh += try await db.atomically { d in
                var n = 0
                for (i, text) in read {
                    let url = URL(fileURLWithPath: i.path), name = i.kind == .skill ? Clean.label(url.deletingLastPathComponent().lastPathComponent) : nil
                    let r = JobEvidence.Rule(hash: RuleTexts.hash(text), kind: i.kind, name: name.flatMap { $0.utf8.count <= JobTables.name ? $0 : nil }, bytes: text.utf8.count, at: at, text: text)
                    guard let id = try RuleTexts.version(r, d) else { continue }
                    if try d.run("SELECT 1 x FROM rule_text WHERE rule=?", [.int(id)]).isEmpty { n += 1 }
                    try RuleTexts.keep(id, r, d); try RuleTexts.found(id, RuleTexts.short(i.path, home: home), i.kind, min(i.changed, at), at, d)
                }
                return n
            }
            for i in some { seen[i.path] = i.mark }
            await pace.breathe()
        }
        return fresh
    }

    private static func isPrivate(_ name: String) -> Bool { let n = name.lowercased(); return PrivateNames.has(n) || !Clean.mayOpen(n) || ["secret", "credent", "passw"].contains(where: n.contains) }
    /// Ordinary files only. A link is not followed: what it leads to is looked at where it is, or belongs to somebody else.
    private static func look(_ f: Folder) -> [Item] {
        var out: [Item] = []; let projects = f.kind == .memory && f.url.lastPathComponent == "projects"
        func walk(_ dir: String, _ part: [String]) {
            guard part.count <= depth, out.count < files, let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
            for n in names.sorted() where !n.hasPrefix(".") && !isPrivate(n) {
                // Beside the memory of a project are its chats, by the thousand.
                if projects, part.count == 1, n != "memory" { continue }
                let path = dir + "/" + n; var s = stat(); guard lstat(path, &s) == 0 else { continue }
                if s.st_mode & S_IFMT == S_IFDIR { walk(path, part + [n]); continue }
                guard s.st_mode & S_IFMT == S_IFREG, s.st_size > 0, s.st_size <= RuleTexts.guide, f.kind == .skill ? n == "SKILL.md" : n.lowercased().hasSuffix(".md"), !projects || part.count >= 2 else { continue }
                let changed = Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9
                out.append(Item(path: path, mark: "\(s.st_size) \(s.st_ino) \(changed)", kind: f.kind, changed: changed, size: Int(s.st_size)))
            }
        }
        // The folder itself may be a link: the owner can move it.
        let top = f.url.resolvingSymlinksInPath(); guard top.pathComponents.allSatisfy(Clean.mayOpen) else { return [] }
        walk(top.path, []); return out
    }
    private static func read(_ i: Item) -> String? {
        let fd = open(i.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK); guard fd >= 0 else { return nil }; let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard let d = try? file.read(upToCount: RuleTexts.guide + 1), d.count <= RuleTexts.guide, let s = String(data: d, encoding: .utf8) else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t
    }
}
