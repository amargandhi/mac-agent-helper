import CryptoKit
import Foundation

/// One thing that tells Claude or Codex about the app, and whether it is already there.
package struct AgentPiece: Identifiable, Sendable, Equatable {
    package enum Kind: Int, Sendable { case skill, rulesLine, codexRules, startHook }
    /// `old` is ours in an earlier wording or place. `own` is the owner's own way of saying it, which is left alone.
    /// `shadowed`: Codex reads its override file instead, which is left alone.
    package enum State: Sendable { case missing, installed, old, own, shadowed }
    package let kind: Kind
    package var tools: [Provider]
    package let text: String          // the exact text that is added
    package let place: URL            // as the tool finds it
    package let target: URL           // links already followed
    package var state: State
    package var isAstray = false      // the line is there, but in a section where it reads as part of that section
    package init(kind: Kind, tools: [Provider], text: String, place: URL, target: URL, state: State, isAstray: Bool = false) {
        self.kind = kind; self.tools = tools; self.text = text; self.place = place; self.target = target; self.state = state; self.isAstray = isAstray
    }
    package var id: String { "\(kind)/" + tools.map(\.rawValue).joined(separator: "+") }
}

package struct AgentFileFault: Error, Equatable, Sendable {
    package enum Kind: String, CaseIterable, Sendable {
        case fileEdited, lineChanged, cantRead, agentFilesMissing, fileBusy, fileBusyKept, copyDiffers, cantWrite, writeDiffers, badJSON, oddHooks, badSnippet
    }
    package var kind: Kind, file: String
    package init(kind: Kind, file: String = "") { self.kind = kind; self.file = file }
}

/// Reads, adds, updates and takes out the pieces. Every change keeps a dated copy of a file that was already there.
package struct AgentSetup: Sendable {
    let home: URL, source: URL
    var codexHome: URL? = nil                 // CODEX_HOME, when this app was started with it
    package var beforeSwap: (@Sendable (URL) -> Void)? = nil      // for tests: somebody saves the file at the worst moment
    package init(home: URL, source: URL, codexHome: URL? = nil, beforeSwap: (@Sendable (URL) -> Void)? = nil) {
        self.home = home; self.source = source; self.codexHome = codexHome; self.beforeSwap = beforeSwap
    }
    private var codex: URL { codexHome ?? home.appending(path: ".codex") }
    package static let skillFolder = "agent-history-accounts-and-macs", earlierSkillFolders = ["check-mac-usage-space-and-keep-awake"]
    /// Kept outside the app, at the path both settings snippets name, so an app update does not change the hook Codex has trusted.
    package static let hookScript = ".local/share/agentbar/hook.sh"
    /// The whole command and nothing else: one that only mentions the script, or runs more than it, is the owner's.
    package static func isHook(_ command: String) -> Bool { ["", " claude", " codex"].contains { command == "\"$HOME/\(hookScript)\"" + $0 } }
    private static func isOwnHook(_ command: String) -> Bool { !isHook(command) && (CommandName.has(command, " show --hook") || command.contains(hookScript)) }
    package static var keptCopies: URL { Paths.base.appending(path: "replaced") }

    package static var hasCopies: Bool { there(keptCopies) }
    package static func current() -> AgentSetup? {
        guard let folder = Bundle.main.resourceURL?.appending(path: "agent"), there(folder) else { return nil }
        return AgentSetup(home: FileManager.default.homeDirectoryForCurrentUser, source: folder, codexHome: ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(filePath: $0) })
    }

    // MARK: What is there

    package func pieces() throws -> [AgentPiece] {
        let skill = try read(skillFile()), line = try rulesLine(), rules = try read(source.appending(path: "codex.rules"))
        let tools = [Provider.claude, .codex].filter { Self.there($0 == .claude ? home.appending(path: ".claude") : codex) }
        var all: [AgentPiece] = []
        for t in tools {
            var piece = copied(.skill, t, skill, skillPlace(t))
            // Our own copy under an earlier name is replaced, never left beside this one. Somebody's own words in it are theirs.
            if [.missing, .installed].contains(piece.state), !earlierSkills(t).isEmpty { piece.state = .old }
            all.append(piece)
            all.append(rulesPiece(line, t, tools))
            if t == .codex { all.append(copied(.codexRules, t, rules, rulesPlace(rules))) }
            // Claude keeps start-up hooks in the same file as its keys and servers, so that file is not opened at all.
            if t == .codex { all.append(try hook()) }
        }
        // One file that both tools read is one piece, so it is never added or taken out twice.
        var out: [AgentPiece] = []
        for p in all { if let i = out.firstIndex(where: { $0.kind == p.kind && $0.target == p.target }) { out[i].tools += p.tools } else { out.append(p) } }
        return out.sorted { $0.kind.rawValue < $1.kind.rawValue }
    }
    private func copied(_ kind: AgentPiece.Kind, _ tool: Provider, _ wanted: String, _ place: URL) -> AgentPiece {
        let target = follow(place), now = text(at: target)
        return .init(kind: kind, tools: [tool], text: wanted, place: place, target: target, state: !Self.there(target) ? .missing : now == wanted || kind == .codexRules && now.contains(wanted) ? .installed : Self.isOurs(now) ? .old : .own)
    }
    /// The skill and the rules of every version of this app, by SHA-256. Anything else in their place was written by somebody else. Add the new file's here when one changes: a test asks for it.
    package static let shipped: Set = [
        "351a42859371077fa8149d779ae090f46536e035768e3444691a8c2e9995ea4d",      // the skill as of df978d94
        "617af0697c0ce3a2b6dbb1dad874ecc58758996b0da76a761eb45feefb20ddee",
        "0667c50f212a092cbb907822e9469564b3ddcd04605a090a9aac38ba90291324",
        "cf3ba8b4903813251e247219eb8ca4c12be6f05abd42d99a051c57903230fa59",
        "b0cd9301d0620326d1aa06f9f95a60d45b29d2952a620f207b2f379c2354c216",
        "b83cda1294ab5f38fb8b95a66e7ec72d0f07cc578ff49753bbe6e4cc622ae793",
        "3acaa448d7930b2f7f0f0008305216fcead7695f4aa172ee962ddca1e049b063",
        "32707ff61e47d493a775f3455e7c41b16fcd4c4f3d3929eccee9b255fb50e971",
        "e49c80000ac04ccbdeb954c107075238adb8b66177a69216dd587ce2848f8c55",
        "8736554f5f7c71b29617ceb1e57225c8b42b19ed7584d3cd835a4e4a70dd7db0",
        "0db9f29b73230301526fabc1dff61a4ff68687092527098c215f7cfa022c0fa1",
        "8e35d47beb3f64159fa5c4667d76703c48500e90780349f89435ea364a7b2dfb",
        "848a937e21b387c7c57b5d464b657f9d7e1c1042257e6dbdcbdef9a4978f537c",
        "cb2e40476a3e5a48e32c88049664079b3c056ce3f6b780dba000bc7cdf7c2a9d",
        "0b3a99c7c6a12dbd3e9be3ba303b7e155332c263a1e67565630de97e519eb0d6",
        "00b85ef9bafea2080b7bff0a80b6090bdcc91d525e71f74a654a21e75edc4e09",
        "e362b1b7ecd6e330fb52553ad62fbfe7df539c089e658a4bfa1cb83d4f7e794c",
        "939563e1ab558da6483a89e75c23f1fecfad8aef130b8130f310ab2a7e15e45b",
        "1d9cec70d6756338388b472a27ec0e23a14b2ce8707654c960a55b59ef60baeb",
        "1b0f3366d354330013a14fca907fa8d13601e9161495a5595a0ffb169728f987",
        "8ee0b827149f98cc9a85c3cf4cf8f2cc574e0c5481e4ecf65cafb668a00a139c",
        "df24a923eb0ab1ebe08a348154763f4a4b587441af8da3fcca3c14021ad1a097",
        "d331c8e1a761d5839d29064bf3dcb24860c02b63f3b5265269730483e101cb49",
        "493925f3cb01ab44f490a9280abfadc149c81bdab3d496b5c1c84b2629406a30",
        "8e0451f1a651ddc5817a9f7e5b6fe84ef167a383ddb904634099cc5707f0272f",
        "f7e0a8b555b7b38f1b6b4f48628dd3bffd20c427d124c9e30589860727a43261",
        "a696231afea42ee414f79508000cd7a231f01847c3245a904fafe56282f43f4f",
        "f95f1dc8264e6e04484c5fc3fa721ab4af4fb86e2835188f0b8f7624ed914c4f",
        "e14ccb36c605b93c5f9c1063b579920c55d87e6948124d459ea229ea872e45dd",
        "749b86e28ffa46a6ca8762cc1660c3996d2fe4adbbf77325a26382633e801d23",
        "e92dec4206a483925848334cd9bb6502d9f7520ca8f2b49b3542323d059fde46",
        "64f4e8608dcba475f39447144b61c57d7b1fb3ffff8d73b6f768c59b37ba3f41",
        "1a9f3d832a2001d4a939d84b40f94274ebf29f165a86ae696143e7a7bc046382",
        "df47d871c88fa463e8e2befa363555fff1bdcd50cf5f997d2a1902ca9ebb6ab4"]
    package static func isOurs(_ text: String) -> Bool { shipped.contains(SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()) }
    private func skillPlaces(_ t: Provider, _ name: String) -> [URL] { (t == .claude ? [home.appending(path: ".claude/skills")] : [home.appending(path: ".agents/skills"), codex.appending(path: "skills")]).map { $0.appending(path: "\(name)/SKILL.md") } }
    private func skillPlace(_ t: Provider) -> URL { let all = skillPlaces(t, Self.skillFolder); return all.first(where: Self.there) ?? all[0] }
    private func earlierSkills(_ t: Provider) -> [URL] { Self.earlierSkillFolders.flatMap { skillPlaces(t, $0) }.filter { Self.there($0) && Self.isOurs(text(at: follow($0))) } }
    /// Codex reads every .rules file in the folder, so the same text in another one counts.
    private func rulesPlace(_ wanted: String) -> URL {
        let folder = codex.appending(path: "rules"), ours = folder.appending(path: "agenthelper.rules")
        guard !Self.there(ours), let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) else { return ours }
        return names.sorted().filter { $0.hasSuffix(".rules") }.map { folder.appending(path: $0) }.first { text(at: $0).contains(wanted) } ?? ours
    }
    private func rulesPiece(_ line: String, _ t: Provider, _ tools: [Provider]) -> AgentPiece {
        // Codex reads the first of its two files that says something, and brings in no others.
        let instead = codex.appending(path: "AGENTS.override.md"), isShadowed = t == .codex && !text(at: instead).allSatisfy(\.isWhitespace)
        let own = t == .claude ? home.appending(path: ".claude/CLAUDE.md") : isShadowed ? instead : codex.appending(path: "AGENTS.md"), files = t == .claude ? reachable(from: follow(own)) : [follow(own)]
        func piece(_ file: URL, _ s: AgentPiece.State, astray: Bool = false) -> AgentPiece { .init(kind: .rulesLine, tools: [t], text: line, place: file == follow(own) ? own : file, target: file, state: s, isAstray: astray) }
        let found = files.map { ($0, RulesLine.find(line, in: text(at: $0))) }
        for (want, s) in [(RulesLine.Found.exact, AgentPiece.State.installed), (.misplaced, .old), (.old, .old), (.own, .own)] {
            if let f = found.first(where: { $0.1 == want }) { return piece(f.0, s, astray: want == .misplaced) }
        }
        if isShadowed { return piece(files[0], .shadowed) }
        // When Claude already brings in the file Codex reads, the line goes there once.
        let shared = follow(codex.appending(path: "AGENTS.md"))
        return piece(t == .claude && tools.contains(.codex) && files.contains(shared) ? shared : files[0], .missing)
    }
    private func hook() throws -> AgentPiece {
        let place = codex.appending(path: "hooks.json"), target = follow(place), now = text(at: target)
        let entry = try SettingsJSON.sessionStartEntry(in: read(source.appending(path: "codex-hooks.json")))
        let isOurs = SettingsJSON.hasSessionStart(now, where: Self.isHook), isSame = try SettingsJSON.runs(entry, in: now) && text(at: script) == read(source.appending(path: "hook.sh"))
        return .init(kind: .startHook, tools: [.codex], text: entry, place: place, target: target, state: isOurs ? (isSame ? .installed : .old) : SettingsJSON.hasSessionStart(now, where: Self.isOwnHook) ? .own : .missing)
    }
    private var script: URL { follow(home.appending(path: Self.hookScript)) }
    private func rulesLine() throws -> String { try read(source.appending(path: "rules-line.md")).trimmingCharacters(in: .whitespacesAndNewlines) }

    // MARK: Changing it

    /// Adds a piece, or brings an older one up to date.
    package func install(_ p: AgentPiece) throws {
        guard p.state != .own, p.state != .shadowed else { return }
        switch p.kind {
        case .skill, .codexRules:
            let now = try existing(p.target)
            if now != p.text {
                guard !Self.there(p.target) || Self.isOurs(now) else { throw AgentFileFault(kind: .fileEdited, file: p.target.lastPathComponent) }      // edited since it was looked at
                try write(p.text, to: p.target, from: now)
            }
            if p.kind == .skill { try setAsideEarlier(p) }
        case .rulesLine:
            let old = try existing(p.target), new = RulesLine.adding(p.text, to: old)
            if new != old { try write(new, to: p.target, from: old) }
        case .startHook:
            let old = try existing(p.target), isThere = SettingsJSON.hasSessionStart(old, where: Self.isHook)
            let isSame = isThere && SettingsJSON.runs(p.text, in: old)      // an earlier version's entry did not say which tool it is for
            let new = isSame ? old : try SettingsJSON.addingSessionStart(p.text, to: isThere ? SettingsJSON.removingSessionStart(where: Self.isHook, from: old) : old)
            // The script first, so the settings never name a file that is not there.
            let wanted = try read(source.appending(path: "hook.sh"))
            let kept = try existing(script); if kept != wanted { try write(wanted, to: script, from: kept) }
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path(percentEncoded: false))
            if !isSame { try write(new, to: p.target, from: old) }
        }
    }
    /// Takes out what `install` added. Files of ours are moved to the kept copies, never deleted. The owner's files lose only our words.
    package func remove(_ p: AgentPiece) throws {
        guard p.state == .installed || p.state == .old else { return }
        switch p.kind {
        case .skill:
            if Self.there(p.target) || p.state == .installed {
                let now = try existing(p.target); guard now == p.text || Self.isOurs(now) else { throw AgentFileFault(kind: .fileEdited, file: p.target.lastPathComponent) }
                try setAsideSkill(p.place, now)
            }
            try setAsideEarlier(p)
        case .codexRules:
            let now = try existing(p.target)
            if now == p.text || Self.isOurs(now) { try setAside(p.place, from: now) } else if !now.contains(p.text) { throw AgentFileFault(kind: .fileEdited, file: p.target.lastPathComponent) } else { try write(now.replacingOccurrences(of: p.text, with: ""), to: p.target, from: now) }
        case .rulesLine:
            let old = try existing(p.target), new = RulesLine.removing(old.contains(p.text) ? p.text : RulesLine.older(p.text, in: old) ?? p.text, from: old)
            guard new != old else { throw AgentFileFault(kind: .lineChanged, file: p.target.path(percentEncoded: false)) }
            if new.allSatisfy(\.isWhitespace), p.place == p.target { try setAside(p.target, from: old) } else { try write(new, to: p.target, from: old) }
        case .startHook:
            let old = try existing(p.target), new = try SettingsJSON.removingSessionStart(where: Self.isHook, from: old)
            if new != old { try write(new, to: p.target, from: old) }
            // The script stays: Claude's settings may name it, and they are not read.
        }
    }
    private func setAsideEarlier(_ p: AgentPiece) throws { for t in p.tools { for u in earlierSkills(t) { try setAsideSkill(u, existing(follow(u))) } } }
    private func setAsideSkill(_ place: URL, _ now: String) throws {
        let folder = place.deletingLastPathComponent()
        if isLink(folder) { return try FileManager.default.moveItem(at: folder, to: keptPlace(for: folder)) }   // only the link goes. What it points to belongs to somebody else
        try setAside(place, from: now)
        if let left = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)), left.allSatisfy({ $0 == ".DS_Store" }) { try FileManager.default.removeItem(at: folder) }
    }

    // MARK: Files

    private func skillFile() -> URL {
        let all = ["skill/\(Self.skillFolder)/SKILL.md", "\(Self.skillFolder)/SKILL.md", "skill/SKILL.md"].map { source.appending(path: $0) }
        return all.first(where: Self.there) ?? all[0]
    }
    /// The file and what it brings in with "@path" lines, as far as Claude follows them: four files deep.
    private func reachable(from start: URL) -> [URL] {
        var seen: [URL] = [], queue = [(start, 0)]
        while !queue.isEmpty, seen.count < 50 {
            let (file, depth) = queue.removeFirst()
            guard !seen.contains(file) else { continue }
            seen.append(file); guard depth < 4 else { continue }
            for line in text(at: file).split(whereSeparator: \.isNewline) where line.hasPrefix("@") {
                let path = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
                queue.append((follow(path.hasPrefix("~/") ? home.appending(path: String(path.dropFirst(2))) : path.hasPrefix("/") ? URL(filePath: path) : file.deletingLastPathComponent().appending(path: path)), depth + 1))
            }
        }
        return seen
    }
    private static func there(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path(percentEncoded: false)) }
    private func follow(_ u: URL) -> URL { u.resolvingSymlinksInPath().standardizedFileURL }
    private func isLink(_ u: URL) -> Bool { (try? FileManager.default.attributesOfItem(atPath: u.path(percentEncoded: false)))?[.type] as? FileAttributeType == .typeSymbolicLink }
    /// Files that can hold keys, sign-ins or servers. Never opened or copied, also when a link or an "@path" line leads there.
    package static func isPrivate(_ file: URL) -> Bool {
        let n = file.resolvingSymlinksInPath().lastPathComponent.lowercased()
        return ["settings.json", "settings.local.json", "managed-settings.json", ".claude.json", ".mcp.json", "auth.json", "config.toml", ".env"].contains(n) || n.hasPrefix(".credentials") || n.contains("token") || n.contains("secret")
    }
    private func text(at file: URL) -> String { Self.isPrivate(file) ? "" : (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
    /// Unlike `text(at:)`, a file that is there but cannot be read is an error, so it is never replaced by an empty one.
    private func existing(_ file: URL) throws -> String {
        guard Self.there(file) else { return "" }
        guard !Self.isPrivate(file) else { throw AgentFileFault(kind: .cantRead, file: file.lastPathComponent) }
        do { return try String(contentsOf: file, encoding: .utf8) } catch { throw AgentFileFault(kind: .cantRead, file: file.lastPathComponent) }
    }
    private func read(_ file: URL) throws -> String {
        do { return try String(contentsOf: file, encoding: .utf8) } catch { throw AgentFileFault(kind: .agentFilesMissing) }
    }

    /// Kept in our own private folder: a copy beside a skill or rule could be picked up as a second one. The random part keeps two copies made in one millisecond apart.
    private func keptPlace(for file: URL) throws -> URL {
        try FileManager.default.createDirectory(at: Self.keptCopies, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return Self.keptCopies.appending(path: "\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8))-\(file.lastPathComponent)")
    }
    /// Takes the file out of its place under another name beside it, and only if it still says what the change was made from. Otherwise it goes straight back.
    private func take(_ file: URL, from old: String) throws -> URL {
        let aside = beside(file); beforeSwap?(file)
        guard try Self.rename(file, to: aside) else { throw AgentFileFault(kind: .fileBusy, file: file.lastPathComponent) }
        if !isLink(aside), (try? existing(aside))?.utf8.elementsEqual(old.utf8) != true { throw try putBack(aside, at: file) }
        return aside
    }
    /// Never over something newer: then both stay, the older one among the kept copies.
    private func putBack(_ aside: URL, at file: URL) throws -> AgentFileFault {
        if try Self.rename(aside, to: file) { return AgentFileFault(kind: .fileBusy, file: file.lastPathComponent) }
        try FileManager.default.moveItem(at: aside, to: keptPlace(for: file)); return AgentFileFault(kind: .fileBusyKept, file: file.lastPathComponent)
    }
    private func beside(_ file: URL) -> URL { file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).\(UUID().uuidString.prefix(8))") }
    /// False when the new place is taken, or there is nothing to move.
    private static func rename(_ from: URL, to: URL) throws -> Bool {
        if renamex_np(from.path(percentEncoded: false), to.path(percentEncoded: false), UInt32(RENAME_EXCL)) == 0 { return true }
        let e = errno; guard e == EEXIST || e == ENOENT else { throw AgentFileFault(kind: .cantWrite, file: to.lastPathComponent) }
        return false
    }
    private func setAside(_ file: URL, from old: String) throws {
        let aside = try take(file, from: old)
        do { try FileManager.default.moveItem(at: aside, to: keptPlace(for: file)) } catch { _ = try putBack(aside, at: file); throw error }
    }
    /// `old` is the text the change was made from. The new text is made ready first, then the original is set aside, compared and replaced, so a save by somebody else is never lost.
    private func write(_ text: String, to file: URL, from old: String) throws {
        let m = FileManager.default, isNew = !Self.there(file)
        try m.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let ready = beside(file); try Data(text.utf8).write(to: ready, options: .withoutOverwriting); defer { try? m.removeItem(at: ready) }      // ours, and gone already once it is in place
        if isNew { beforeSwap?(file) } else {
            if let mode = try m.attributesOfItem(atPath: file.path(percentEncoded: false))[.posixPermissions] { try m.setAttributes([.posixPermissions: mode], ofItemAtPath: ready.path(percentEncoded: false)) }
            let aside = try take(file, from: old), copy: URL
            do { copy = try keptPlace(for: file); try m.copyItem(at: aside, to: copy) } catch { _ = try putBack(aside, at: file); throw error }
            guard m.contentsEqual(atPath: aside.path(percentEncoded: false), andPath: copy.path(percentEncoded: false)) else { _ = try putBack(aside, at: file); throw AgentFileFault(kind: .copyDiffers, file: file.lastPathComponent) }
            let isIn: Bool; do { isIn = try Self.rename(ready, to: file) } catch { _ = try putBack(aside, at: file); throw error }
            guard isIn else { try m.removeItem(at: aside); throw AgentFileFault(kind: .fileBusyKept, file: file.lastPathComponent) }      // somebody saved a new one: theirs stays, the old one is among the kept copies
            try m.removeItem(at: aside); return try readBack(text, file)      // the same words are among the kept copies
        }
        guard try Self.rename(ready, to: file) else { throw AgentFileFault(kind: .fileBusy, file: file.lastPathComponent) }
        try readBack(text, file)
    }
    private func readBack(_ text: String, _ file: URL) throws { guard try Data(contentsOf: file) == Data(text.utf8) else { throw AgentFileFault(kind: .writeDiffers, file: file.lastPathComponent) } }
}
