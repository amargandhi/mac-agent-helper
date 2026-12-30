import Foundation
import Testing
import HelperCore
@testable import AppUI

let fixtures = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "packaging/agent")
@Suite(.serialized) struct SettingsTests {   // some set AGENTHELPER_HOME
    let entry = try! SettingsJSON.sessionStartEntry(in: String(contentsOf: fixtures.appending(path: "claude-settings.json"), encoding: .utf8))

    @Test(arguments: ["", "{}", "{ }\n", "{\"model\": \"x\"}", "{\n  \"env\": {\"hooks\": \"a } \\\" [\"},\n  \"hooks\": {}\n}", "{\"hooks\": {\"SessionStart\": []}}",
        "{\"a\":[1,{\"b\":\"}\"}],\"hooks\": {\"Stop\": [{\"hooks\":[]}], \"SessionStart\": [{\"hooks\":[{\"type\":\"command\",\"command\":\"mine\"}]}]}, \"z\": true}"])
    func hookIsAdded(_ old: String) throws {
        let new = try SettingsJSON.addingSessionStart(entry, to: old)
        #expect(SettingsJSON.hasSessionStart(new, where: AgentSetup.isHook))
        #expect(!SettingsJSON.hasSessionStart(old, where: AgentSetup.isHook))
        if old.contains("mine") { #expect(SettingsJSON.hasSessionStart(new) { $0 == "mine" }) }
    }
    @Test(arguments: ["{ broken", "{\"hooks\": []}", "{\"hooks\": {\"SessionStart\": {}}}", "// note\n{}"])
    func strangeFilesAreRefused(_ old: String) { #expect(throws: AgentFileFault.self) { try SettingsJSON.addingSessionStart(entry, to: old) } }

    @Test func installsKeepsLinksAndTicks() throws {
        let f = FileManager.default, root = f.temporaryDirectory.appending(path: "ah-" + UUID().uuidString).resolvingSymlinksInPath()
        defer { try? f.removeItem(at: root) }
        setenv("AGENTHELPER_HOME", root.appending(path: "data").path, 1)
        let home = root.appending(path: "home"), src = fixtures
        for d in [home.appending(path: ".claude"), home.appending(path: ".codex"), home.appending(path: "cfg")] { try f.createDirectory(at: d, withIntermediateDirectories: true) }
        func put(_ t: String, _ u: URL) throws { try Data(t.utf8).write(to: u) }
        let shared = home.appending(path: "cfg/AGENTS.md"); try put("# Mine", shared)
        try put("@~/cfg/AGENTS.md\n", home.appending(path: ".claude/CLAUDE.md"))
        try f.createSymbolicLink(at: home.appending(path: ".codex/AGENTS.md"), withDestinationURL: shared)
        let settings = home.appending(path: ".claude/settings.json"); try put("{\"model\":\"x\"}", settings)
        try f.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settings.path)
        let s = AgentSetup(home: home, source: src)
        let line = try String(contentsOf: fixtures.appending(path: "rules-line.md"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        var pieces = try s.pieces(); #expect(pieces.count == 5); #expect(pieces.allSatisfy { $0.state == .missing })   // the shared rules file is one piece for both tools
        for p in pieces { try s.install(p) }
        pieces = try s.pieces(); #expect(pieces.allSatisfy { $0.state == .installed })
        try #expect(String(contentsOf: shared, encoding: .utf8) == "# Mine\n\n\(line)\n")          // once, though both tools read it
        try #expect(String(contentsOf: home.appending(path: ".claude/CLAUDE.md"), encoding: .utf8) == "@~/cfg/AGENTS.md\n")
        let link = try f.destinationOfSymbolicLink(atPath: home.appending(path: ".codex/AGENTS.md").path); #expect(link == shared.path)
        let mode = try f.attributesOfItem(atPath: settings.path)[.posixPermissions] as? Int; #expect(mode == 0o600)
        let kept = try f.contentsOfDirectory(atPath: root.appending(path: "data/replaced").path); #expect(kept.count == 1)
        #expect(FileManager.default.isExecutableFile(atPath: home.appending(path: AgentSetup.hookScript).path))
        for p in pieces { try s.install(p) }
        try #expect(String(contentsOf: settings, encoding: .utf8) == "{\"model\":\"x\"}")
    }
    /// Several moves together must leave the drive's floor alone, though each one fits by itself.
    @Test func movesTogetherKeepTheFloor() {
        #expect(MoveMaths.fits([10, 20], free: 45, keepFree: 15)); #expect(!MoveMaths.fits([10, 20], free: 44, keepFree: 15))
    }
    @Test func uncountedIsNotZero() {
        var s = PreviewData.firstStorage.stores[0]; #expect(!s.isUncounted)
        s.bytes = 0; s.files = 0; #expect(!s.isUncounted); s.message = "On UNAS. Its size has not been counted yet."; #expect(s.isUncounted)
    }
    @Test @MainActor func moveTellsTheHelperWhatWasChosen() async throws {
        let seen = Sent(), path = NSTemporaryDirectory() + "move\(getpid()).s"
        let server = try TinyHelper(path) { r in
            seen.add(r)
            switch r.verb {
            case "config": return Answer(req: r.id, data: Wire.value(Config(macID: "pro", macTitle: "Pro")))
            case "snapshot": return Answer(req: r.id, data: Wire.value(PreviewData.fleet(needs: false, bare: true)))
            case "storage-root-add": return Answer(req: r.id, text: "Added.")
            default: return Answer(req: r.id, outcome: .notDone, error: Failure(.failed, "Not moved.", fix: "Try again."))
            }
        }
        defer { server.stop() }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload()
        #expect(s.config?.macID == "pro"); #expect(s.storage?.roots.isEmpty == true); #expect(s.storage?.stores.count == 4)
        #expect(await s.run("add", "storage-root-add", ["title": "UNAS", "kind": "network", "path": "/Volumes/Archive/AgentHelper"]) != nil)
        #expect(seen.last("storage-root-add")?.args["kind"]?.string == "network"); #expect(seen.last("storage-root-add")?.caller.isApp == true)
        #expect(await s.run("m", "storage-move", ["store": "codex-sessions", "root": "unas"]) == nil); #expect(s.problems["m"]?.message == "Not moved."); #expect(s.running.isEmpty)
    }
    @Test func aWholePathIsShown() { #expect(PathWords.shown("/A  b/c") == "/A \\u{20}b/c" && PathWords.shown("/a\u{202E}b\n") == "/a\\u{202e}b\\u{a}" && PathWords.shown("/Volumes/Work SSD") == "/Volumes/Work SSD") }
    /// The app can meet a helper that deletes more than it compared, so no screen may send this at all.
    @Test func theAppNeverAsksForAnOriginalToBeDeleted() throws {
        let app = fixtures.deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources/AppUI/Settings"), files = try #require(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 20); for f in files { #expect(try !String(contentsOf: f, encoding: .utf8).contains("storage-delete"), "\(f.lastPathComponent)") }
    }
    @Test(arguments: [1, 2]) @MainActor func stoppingSendsNoMoreMoves(at stop: Int) async {
        let m = MoveSender(); var sent: [String] = [], all: Bool?
        m.start(["a", "b", "c"], send: { sent.append($0); if sent.count == stop { m.stop() } }) { all = $0 }
        #expect(m.isSending); m.start(["a"], send: { _ in sent.append("again") }) { _ in }          // a second press
        await m.finished(); #expect(sent.count == stop && m.started.count == stop && all == false && !m.isSending)
    }
    @Test func domains() {
        #expect(VPNRules.domain(from: " https://API.Example.com:443/x ") == "api.example.com"); #expect(VPNRules.domain(from: "*.openai.com") == "openai.com")
        for bad in ["", "com", "a..b", "a b.com", "-a.com"] { #expect(VPNRules.domain(from: bad) == nil) }
    }
    @Test func addresses() {
        for ok in ["proxy.example.com:1080", "[::1]:80"] { #expect(VPNRules.problem(withAddress: ok) == nil) }
        for bad in ["me:pw@host:1", "host", ":80", "host:0", "host:99999", "http://a:80"] { #expect(VPNRules.problem(withAddress: bad) != nil) }
    }
    @Test func placeUsesTheClosestDrive() {
        func d(_ id: String, _ k: DriveInfo.Kind, _ m: String?) -> DriveInfo { .init(id: id, name: id, kind: k, mountPath: m, totalBytes: 1, freeBytes: 1, keepFreeBytes: 0) }
        let all = [d("mac", .internal, "/"), d("ssd", .external, "/Volumes/SSD"), d("nas", .network, "/Users/x/UNAS")]
        #expect(PlaceMatch.drive(holding: "/Volumes/SSD/a", in: all)?.id == "ssd"); #expect(PlaceMatch.drive(holding: "/Volumes/SSD2", in: all)?.id == "mac")
        #expect(PlaceMatch.kind(of: "/Users/x/UNAS/a", drive: all[2]) == .network)
    }
    @Test @MainActor func configSurvivesMissingParts() throws {
        guard case .object(var o) = Wire.value(Config(macID: "pro", macTitle: "Pro")) else { return }
        o["proxy"] = .object(["kind": "socks5"]); o["notify"] = nil; o["syncMinutes"] = 7
        let c = try SettingsStore.config(from: .object(o)); #expect(c.proxy.kind == "socks5"); #expect(c.proxy.domains.count == 8); #expect(c.syncMinutes == 7); #expect(!c.notify)
    }

    // MARK: The line for agents

    static let line = try! String(contentsOf: fixtures.appending(path: "rules-line.md"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    static let older = "For Mac load, usage limits or disk space during long jobs, start with `agentbar show`."
    /// The owner's own rules end with a section for one Mac only. The line must not be read as belonging to it.
    @Test func lineGoesBeforeTheFirstSection() {
        let file = "# How I work\n\nAgents write my code.\nFinish the job.\n\n## Ask first\n- Publishing\n\n## On the Mac mini only\nUse the sample footage.\n"
        let new = RulesLine.adding(Self.line, to: file)
        #expect(new == "# How I work\n\nAgents write my code.\nFinish the job.\n\(Self.line)\n\n## Ask first\n- Publishing\n\n## On the Mac mini only\nUse the sample footage.\n")
        #expect(RulesLine.find(Self.line, in: new) == .exact); #expect(RulesLine.adding(Self.line, to: new) == new); #expect(RulesLine.removing(Self.line, from: new) == file)
        // The first version of this app put it at the end.
        let astray = file + Self.line + "\n"; #expect(RulesLine.find(Self.line, in: astray) == .misplaced); #expect(RulesLine.adding(Self.line, to: astray) == new)
    }
    @Test func anOlderWordingIsReplacedOnce() {
        #expect(RulesLine.earlier.allSatisfy { $0.contains("`agentbar ") && !$0.contains("MacAgentHelper") } && !Self.line.contains("agentbar"))
        let was = RulesLine.earlier[0], file = "# Mine\n\n- \(was)\n- Other\n\n## More\ntext\n", new = RulesLine.adding(Self.line, to: file)
        #expect(RulesLine.find(Self.line, in: file) == .old); #expect(new == file.replacingOccurrences(of: was, with: Self.line)); #expect(new.components(separatedBy: "MacAgentHelper show").count == 2)
        // The wording on Macs that were set up on 26 December 2026, with the owner's words after it on the same line.
        for old in RulesLine.earlier where old != Self.line { let real = "Hello.\n\(old) Ask me first.\n\n## More\n"; #expect(RulesLine.find(Self.line, in: real) == .old); #expect(RulesLine.adding(Self.line, to: real) == "Hello.\n\(Self.line) Ask me first.\n\n## More\n")
            let both = "\(Self.line)\n\(old)\n"; #expect(RulesLine.adding(Self.line, to: both) == Self.line + "\n") }
        #expect(RulesLine.earlier.map(\.count) == RulesLine.earlier.map(\.count).sorted(by: >))
        let next = "Start with `MacAgentHelper show`."; for e in RulesLine.earlier { #expect(RulesLine.adding(next, to: "A\n\(e)\n\n## B\n") == "A\n\(next)\n\n## B\n") }
        // Words that only sound like ours are the owner's, and one of these says the opposite.
        for own in ["Run MacAgentHelper show when you feel like it.\n", "Run agentbar show when you feel like it.\n", Self.older + "\n", "For Mac load, disk space or usage limits, never run `MacAgentHelper show`.\n"] {
            #expect(RulesLine.find(Self.line, in: own) == .own); #expect(RulesLine.adding(Self.line, to: own) == own); #expect(RulesLine.older(Self.line, in: own) == nil)
        }
    }
    /// Files of ours are known by their exact contents. When one changes, its new hash joins the list, so the version before it is still recognised.
    @Test(arguments: ["skill/\(AgentSetup.skillFolder)/SKILL.md", "codex.rules"]) func shippedFilesAreListed(_ f: String) throws { #expect(AgentSetup.isOurs(try String(contentsOf: fixtures.appending(path: f), encoding: .utf8))) }
    @Test func theOwnersOwnFilesAreLeftAlone() throws {
        let f = FileManager.default, root = f.temporaryDirectory.appending(path: "ah-" + UUID().uuidString).resolvingSymlinksInPath(); defer { try? f.removeItem(at: root) }
        setenv("AGENTHELPER_HOME", root.appending(path: "data").path, 1)
        let home = root.appending(path: "home"), codex = root.appending(path: "elsewhere"), s = AgentSetup(home: home, source: fixtures, codexHome: codex)
        func put(_ t: String, _ u: URL) throws { try f.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(t.utf8).write(to: u) }
        func read(_ u: URL) throws -> String { try String(contentsOf: u, encoding: .utf8) }
        func piece(_ k: AgentPiece.Kind, _ t: Provider) throws -> AgentPiece { try #require(try s.pieces().first { $0.kind == k && $0.tools.contains(t) }) }
        let rules = codex.appending(path: "rules/agenthelper.rules"), mine = "prefix_rule(pattern=[\"make\"], decision=\"allow\")\n"; try put(mine, rules)
        let own = try piece(.codexRules, .codex); #expect(own.state == .own); try s.install(own); try s.remove(own); #expect(try read(rules) == mine)
        // Edited after it was looked at.
        let skill = try piece(.skill, .codex); #expect(skill.state == .missing); try s.install(skill); let ours = try piece(.skill, .codex); #expect(ours.state == .installed)
        try put("mine now", ours.target); #expect(throws: AgentFileFault.self) { try s.install(ours) }; #expect(throws: AgentFileFault.self) { try s.remove(ours) }; #expect(try read(ours.target) == "mine now")
        // Codex reads its override file first. An empty one does not count.
        try put(Self.line + "\n", codex.appending(path: "AGENTS.md")); try put(" \n", codex.appending(path: "AGENTS.override.md")); #expect(try piece(.rulesLine, .codex).state == .installed)
        try put("Be brief.\n", codex.appending(path: "AGENTS.override.md")); let hidden = try piece(.rulesLine, .codex); #expect(hidden.state == .shadowed); try s.install(hidden); #expect(try read(codex.appending(path: "AGENTS.override.md")) == "Be brief.\n")
        // Claude follows four files, not five. Codex follows none.
        try put("@a1.md\n", home.appending(path: ".claude/CLAUDE.md")); for i in 1...4 { try put("@a\(i + 1).md\n", home.appending(path: ".claude/a\(i).md")) }
        try put(Self.line, home.appending(path: ".claude/a5.md")); #expect(try piece(.rulesLine, .claude).state == .missing); try put(Self.line, home.appending(path: ".claude/a4.md")); #expect(try piece(.rulesLine, .claude).state == .installed)
    }
    @Test(arguments: ["", "One line without an end", "## Straight into a section\ntext\n", "---\nname: x\n---\n# T\n\nHello.\n\n## A\n", "# T\r\n\r\nHello.\r\n\r\n## A\r\nb\r\n",
        "@~/other.md\n", "```\n# not a heading\n```\n\n## A\n", "Hello.\n\n\n## A\n", "- a list\n- of two\n\n## A\n"])
    func theRestOfTheFileStays(_ file: String) throws {
        let new = RulesLine.adding(Self.line, to: file); #expect(RulesLine.find(Self.line, in: new) == .exact)
        if let a = new.range(of: Self.line), let b = new.range(of: "## A") { #expect(a.lowerBound < b.lowerBound) }
        let lines = { (s: String) in s.split(whereSeparator: \.isNewline).map(String.init) }
        #expect(lines(RulesLine.removing(Self.line, from: new)) == lines(file)); if file.contains("\r\n") { #expect(!new.replacingOccurrences(of: "\r\n", with: "").contains("\n")) }
        if file.hasPrefix("---") { #expect(new.hasPrefix("---\nname: x\n---\n")) }
    }
    /// The skill had another name before. Set-up puts the new one in its place, once, and leaves a copy the owner has changed.
    @Test func aSkillUnderItsEarlierNameIsReplaced() throws {
        let f = FileManager.default, root = f.temporaryDirectory.appending(path: "ah-" + UUID().uuidString).resolvingSymlinksInPath(); defer { try? f.removeItem(at: root) }
        setenv("AGENTHELPER_HOME", root.appending(path: "data").path, 1)
        let home = root.appending(path: "home"), s = AgentSetup(home: home, source: fixtures), skills = home.appending(path: ".claude/skills"), text = try String(contentsOf: fixtures.appending(path: "skill/\(AgentSetup.skillFolder)/SKILL.md"), encoding: .utf8)
        func put(_ folder: String, _ t: String) throws { let u = skills.appending(path: folder); try f.createDirectory(at: u, withIntermediateDirectories: true); try Data(t.utf8).write(to: u.appending(path: "SKILL.md")) }
        func skill() throws -> AgentPiece { try #require(try s.pieces().first { $0.kind == .skill && $0.tools.contains(.claude) }) }
        let was = AgentSetup.earlierSkillFolders[0]; try put(was, text)         // ours, known by its contents
        #expect(try skill().state == .old); try s.install(skill()); #expect(try f.contentsOfDirectory(atPath: skills.path) == [AgentSetup.skillFolder]); #expect(try skill().state == .installed)
        try put(was, text); #expect(try skill().state == .old); try s.remove(skill()); #expect(try f.contentsOfDirectory(atPath: skills.path).isEmpty)
        try put(was, "my own words"); #expect(try skill().state == .missing); try s.install(skill()); #expect(try String(contentsOf: skills.appending(path: "\(was)/SKILL.md"), encoding: .utf8) == "my own words")
    }
    /// Pieces put in by hand, some with older words, are offered as an update and never as a second copy.
    @Test func handInstalledPiecesAreRecognised() throws {
        let f = FileManager.default, root = f.temporaryDirectory.appending(path: "ah-" + UUID().uuidString).resolvingSymlinksInPath(); defer { try? f.removeItem(at: root) }
        setenv("AGENTHELPER_HOME", root.appending(path: "data").path, 1)
        let home = root.appending(path: "home"), s = AgentSetup(home: home, source: fixtures)
        for d in [".claude/" + "skills", ".codex", ".agents"] { try f.createDirectory(at: home.appending(path: d), withIntermediateDirectories: true) }
        let rules = home.appending(path: ".claude/CLAUDE.md"); try Data("Hello.\n\(RulesLine.earlier[0])\n\n## Mini\nx\n".utf8).write(to: rules)
        let skill = try #require(s.pieces().first { $0.kind == .skill && $0.tools.contains(.claude) }); try f.createDirectory(at: skill.target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try s.install(skill); var pieces = try s.pieces()
        #expect(pieces.first { $0.id == skill.id }?.state == .installed); #expect(pieces.first { $0.kind == .rulesLine && $0.tools.contains(.claude) }?.state == .old)
        for p in pieces where p.state == .old { try s.install(p) }
        #expect(try String(contentsOf: rules, encoding: .utf8).components(separatedBy: "MacAgentHelper show").count == 2)
        pieces = try s.pieces(); let mine = try #require(pieces.first { $0.kind == .rulesLine && $0.tools.contains(.claude) }); #expect(mine.state == .installed)
        try s.remove(mine); #expect(try String(contentsOf: rules, encoding: .utf8) == "Hello.\n\n## Mini\nx\n")
    }
    @Test(arguments: ["{\"model\": \"x\"}", "{\"hooks\": {\"Stop\": [{\"hooks\":[]}], \"SessionStart\": [{\"hooks\":[{\"type\":\"command\",\"command\":\"mine\"}]}]}, \"z\": true}"])
    func hookIsTakenOutAgain(_ old: String) throws {
        let new = try SettingsJSON.removingSessionStart(where: AgentSetup.isHook, from: SettingsJSON.addingSessionStart(entry, to: old))
        #expect(!SettingsJSON.hasSessionStart(new, where: AgentSetup.isHook)); #expect(SettingsJSON.hasSessionStart(new) { $0 == "mine" } == old.contains("mine")); #expect(new.contains("\"model\"") == old.contains("\"model\""))
    }
    /// Only the exact command is ours. One that mentions the script, or does more, is the owner's.
    @Test(arguments: ["echo .local/share/agentbar/hook.sh", "\"$HOME/.local/share/agentbar/hook.sh\" && say hi"]) func aHookThatOnlyMentionsOursStays(_ command: String) throws {
        let f = FileManager.default, root = f.temporaryDirectory.appending(path: "ah-" + UUID().uuidString).resolvingSymlinksInPath(); defer { try? f.removeItem(at: root) }
        let hooks = root.appending(path: ".codex/hooks.json"); try f.createDirectory(at: hooks.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = String(decoding: try JSONSerialization.data(withJSONObject: ["hooks": ["SessionStart": [["hooks": [["type": "command", "command": command]]]]]]), as: UTF8.self); try Data(text.utf8).write(to: hooks)
        let s = AgentSetup(home: root, source: fixtures), p = try #require(s.pieces().first { $0.kind == .startHook }); #expect(p.state == .own)
        try s.install(p); try s.remove(p); #expect(try String(contentsOf: hooks, encoding: .utf8) == text && SettingsJSON.removingSessionStart(where: AgentSetup.isHook, from: text) == text)
    }
    /// Somebody saves the file between the look and the change. Their words stay in force, whether they changed it or made it.
    @Test(arguments: [true, false]) func aSaveInBetweenIsNeverLost(_ isRemoval: Bool) throws {
        let f = FileManager.default, root = f.temporaryDirectory.appending(path: "ah-" + UUID().uuidString).resolvingSymlinksInPath(); defer { try? f.removeItem(at: root) }
        setenv("AGENTHELPER_HOME", root.appending(path: "data").path, 1)
        let rules = root.appending(path: ".codex/AGENTS.md"); try f.createDirectory(at: rules.deletingLastPathComponent(), withIntermediateDirectories: true)
        var s = AgentSetup(home: root, source: fixtures); let before = isRemoval ? "Hello.\n\n\(Self.line)\n" : "Hello.\n\n\(RulesLine.earlier[0])\n"; try Data(before.utf8).write(to: rules)
        let p = try #require(s.pieces().first { $0.kind == .rulesLine }); #expect(p.state == (isRemoval ? .installed : .old))
        s.beforeSwap = { try? Data("Never publish.\n".utf8).write(to: $0, options: .atomic) }
        #expect(throws: AgentFileFault.self) { if isRemoval { try s.remove(p) } else { try s.install(p) } }
        #expect(try String(contentsOf: rules, encoding: .utf8) == "Never publish.\n")
        // Made just now, where there was no file.
        try f.removeItem(at: rules); let new = try #require(s.pieces().first { $0.kind == .rulesLine }); #expect(new.state == .missing); #expect(throws: AgentFileFault.self) { try s.install(new) }
        #expect(try String(contentsOf: rules, encoding: .utf8) == "Never publish.\n" && f.contentsOfDirectory(atPath: rules.deletingLastPathComponent().path) == ["AGENTS.md"])
    }

    /// An entry from before each one said whose it is. It is brought up to date in its place, never added a second time.
    @Test func anOlderStartEntryIsReplaced() throws {
        let f = FileManager.default, root = f.temporaryDirectory.appending(path: "ah-" + UUID().uuidString).resolvingSymlinksInPath(); defer { try? f.removeItem(at: root) }
        setenv("AGENTHELPER_HOME", root.appending(path: "data").path, 1)
        let home = root.appending(path: "home"), s = AgentSetup(home: home, source: fixtures), file = home.appending(path: ".codex/hooks.json"); try f.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"model":"x","hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"\"$HOME/.local/share/agentbar/hook.sh\"","timeout":2}]}]}}"#.utf8).write(to: file)
        func piece() throws -> AgentPiece { try #require(try s.pieces().first { $0.kind == .startHook && $0.tools.contains(.codex) }) }
        #expect(try piece().state == .old); try s.install(piece()); let now = try String(contentsOf: file, encoding: .utf8)
        #expect(try piece().state == .installed); #expect(now.components(separatedBy: "hook.sh").count == 2 && now.contains(#"hook.sh\" codex""#) && now.contains("\"model\""), "\(now)")
    }

    // MARK: Set-up

    /// Looking at a question sends nothing, a found drive is never picked for the owner, and only the list that was chosen is sent.
    @Test @MainActor func setUpSendsOnlyWhatWasChanged() {
        let r = SettingsPreview.first.report!
        for s in SetupStep.allCases { #expect(SetupDraft().values(s, r).isEmpty && SetupDraft().problem(s, r) == nil) }
        var d = SetupDraft(); d.noting(.history, r); d.keeps = true; #expect(d.place(r) == nil && d.problem(.history, r) == SettingsWords.chooseCopies)
        d.place = "/Volumes/Shuttle/AgentHelper"; #expect(d.problem(.history, r) == nil && d.values(.history, r)["history.place"] == "/Volumes/Shuttle/AgentHelper")
        d.keeps = false; #expect(d.values(.history, r) == ["history.on": false])
        d.drop(.history); #expect(d == SetupDraft())
    }
    /// Closing the window keeps the question and every change. One that fails keeps nothing else back, and trying again sends only that.
    @Test @MainActor func setUpGoesOnWhereItWasLeft() async throws {
        let name = "setup-\(UUID().uuidString)", memory = try #require(UserDefaults(suiteName: name)); defer { memory.removePersistentDomain(forName: name) }
        let seen = Sent(), path = NSTemporaryDirectory() + "setup\(getpid()).s", report = SettingsPreview.first.report!, answers = Switchable()
        let server = try TinyHelper(path) { r in
            seen.add(r); if let a = Self.basics(r, report) { return a }
            return r.args["values"]?["access.level"] != nil && !answers.ok ? Answer(req: r.id, outcome: .notDone, error: Failure(.peerDown, "No reply.")) : Answer(req: r.id)
        }
        defer { server.stop() }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload()
        let first = SetupGuide(memory: memory); #expect(!first.canGoOn); first.begin(s); #expect(first.page == .ask(.macs) && first.canGoOn && !first.hasChanges)
        first.change(.history, s) { $0.keeps = true; $0.place = "/Volumes/Shuttle/AgentHelper" }; first.go(.ask(.access)); first.change(.access, s) { $0.level = "manage" }
        let again = SetupGuide(memory: memory); again.begin(s); #expect(again.page == .ask(.access) && again.draft == first.draft)
        #expect(await !again.finish(s)); #expect(again.page == .done && again.saved == [.history] && again.failed[.access]?.message == "No reply." && again.previous == .ask(.access)); #expect(seen.last("setup-set")?.args["action"] == "set")
        answers.ok = true; #expect(await again.finish(s)); #expect(again.failed.isEmpty && again.saved == [.history, .access]); #expect(seen.last("setup-set")?.args["action"] == "done")
        #expect(memory.data(forKey: "setupDraft") == nil && !again.hasChanges)      // nothing is left that could undo a later choice
    }
    /// The switch beside a drive in Settings: "all" stays "all" until one is taken out, and one that is away stays chosen.
    @Test @MainActor func drivesThatAreAwayStay() { #expect(Watching.setting("a", on: false, .array(["gone", "a"]), all: ["a", "b"]) == .array(["gone"])) }
    /// Changed elsewhere since it was picked here: it is not sent, and the question shows what is true now.
    @Test @MainActor func anOldChoiceDoesNotComeBack() async throws {
        let seen = Sent(), path = NSTemporaryDirectory() + "else\(getpid()).s", later = Switchable(), report = SettingsPreview.first.report!
        let server = try TinyHelper(path) { r in seen.add(r); var now = report; if later.ok { now.access.level = "read"; if let i = now.fields.firstIndex(where: { $0.id == "access.level" }) { now.fields[i].value = "read" } }; return Self.basics(r, now) ?? Answer(req: r.id) }
        defer { server.stop() }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload(); let g = SetupGuide(memory: nil); g.begin(s); g.change(.access, s) { $0.level = "manage" }
        later.ok = true; #expect(await !g.finish(s)); #expect(g.page == .ask(.access) && g.failed[.access]?.message == SettingsWords.changedElsewhere && seen.last("setup-set") == nil && g.draft.level(s.report!) == "read")
    }
    /// An answer that got lost is looked up by its request ID and never sent twice. No record of it is no proof: it stays unconfirmed until it is known, or the owner answers the question again.
    @Test(arguments: [true, false]) @MainActor func aLostAnswerIsLookedUp(_ wasSaved: Bool) async throws {
        let seen = Sent(), path = NSTemporaryDirectory() + "lost\(getpid()).s", report = SettingsPreview.first.report!
        let server = try TinyHelper(path) { r in
            seen.add(r); if let a = Self.basics(r, report) { return a }
            if r.verb == "show" { return wasSaved ? Answer(req: r.id, text: "Done.") : Answer(req: r.id, outcome: .notDone, error: Failure(.notFound, "No such request.")) }
            return r.args["action"] == "set" ? Answer(req: r.id, outcome: .unconfirmed, error: Failure(.unconfirmed, "No answer.", fix: "MacAgentHelper show request r9")) : Answer(req: r.id)
        }
        defer { server.stop() }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload(); let g = SetupGuide(memory: nil); g.begin(s); g.change(.history, s) { $0.keeps = true; $0.place = "/Volumes/Shuttle/AgentHelper" }
        #expect(await !g.finish(s)); #expect(g.lost[.history] == "r9" && g.page == .done && g.saved.isEmpty)
        let done = await g.finish(s); #expect(done == wasSaved && g.lost.isEmpty == wasSaved && (g.saved == [.history]) == wasSaved); #expect(seen.last("show")?.args["id"] == "r9" && seen.count("setup-set") == (wasSaved ? 2 : 1))
        if !wasSaved { #expect(g.previous == .ask(.history) && g.failed[.history]?.code == .unconfirmed); g.change(.history, s) { $0.keeps = false }; #expect(g.lost.isEmpty && g.failed.isEmpty) }
    }
    /// One choice that cannot be saved stops everything before the first request, and its question is shown with the reason.
    @Test @MainActor func nothingIsSentWhileAnAnswerIsMissing() async throws {
        let seen = Sent(), path = NSTemporaryDirectory() + "check\(getpid()).s", report = SettingsPreview.first.report!, server = try TinyHelper(path) { r in seen.add(r); return Self.basics(r, report) ?? Answer(req: r.id) }; defer { server.stop() }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload(); let g = SetupGuide(memory: nil); g.begin(s)
        g.change(.history, s) { $0.keeps = true }; g.change(.access, s) { $0.level = "manage" }
        #expect(await !g.finish(s)); #expect(g.page == .ask(.history) && g.failed[.history]?.message == SettingsWords.chooseCopies && seen.count("setup-set") == 0 && g.draft.level != nil)
        g.change(.history, s) { $0.place = "/Volumes/Shuttle/AgentHelper" }; #expect(g.failed.isEmpty); #expect(await g.finish(s)); #expect(seen.count("setup-set") == 3)
    }
    /// What an agent could not do is shown before the set-up is closed, because closing it clears that list.
    @Test @MainActor func anAgentsFailuresAreNotPassedOver() async throws {
        let seen = Sent(), path = NSTemporaryDirectory() + "left\(getpid()).s", report = SettingsPreview.agentFailed.report!, server = try TinyHelper(path) { r in seen.add(r); return Self.basics(r, report) ?? Answer(req: r.id) }; defer { server.stop() }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload(); let g = SetupGuide(memory: nil); g.begin(s); g.go(.ask(.access))
        #expect(await !g.finish(s)); #expect(g.page == .agent && seen.count("setup-set") == 0); #expect(await g.finish(s)); #expect(seen.last("setup-set")?.args["action"] == "done")
    }
    /// macOS is asked when somebody turns notifications on here, and at no other time. What is in the way is said beside the switch.
    @Test @MainActor func notificationsAskOnlyWhenTurnedOn() async {
        var p = SettingsPreview.first; p.alerts = .notAsked; let s = SettingsStore(model: .preview(.calm), preview: p)
        #expect(s.alertProblem == nil); _ = await s.setAlerts(false); #expect(s.system.alerts == .notAsked); _ = await s.setAlerts(true); #expect(s.system.alerts == .on)
        func at(_ access: NoticeAccess?, _ alerts: SystemSettings.Alerts = .on, _ f: [String: JSONValue] = [:]) -> SettingsStore {
            var p = SettingsPreview.ready; p.alerts = alerts; p.access = access
            for i in p.report!.fields.indices { if let v = f[p.report!.fields[i].id] { p.report!.fields[i].value = v } }
            return SettingsStore(model: .preview(.calm), preview: p)
        }
        let all = NoticeAccess(isAllowed: true, desktop: true, centre: true, lockScreen: true), denied = NoticeAccess(isAllowed: false)
        #expect(at(all).alertProblem == nil); #expect(at(nil, .notAsked).alertProblem?.asks == true); #expect(at(denied, .off).alertProblem == AlertProblem(text: "Notifications are off in System Settings.", asks: false))
        #expect(at(all, .on, ["notify.sound": true]).alertProblem?.text == "Sound is off in System Settings.")
        #expect(at(denied, .off, ["notify.on": false]).alertProblem == nil)
        let away = at(denied, .notAsked, ["notify.target": "mini"]); #expect(away.alertProblem == nil); _ = await away.setAlerts(true); #expect(away.system.alerts == .notAsked)
        let failed = at(all); failed.model.notices.trouble = NoticeState.unavailable; #expect(failed.alertProblem?.text == NoticeState.unavailable)
    }
    /// A move is said at the top with how far it is, not "Backed up" with the move out of sight.
    @Test @MainActor func aMoveIsSaidAtTheTop() {
        let c = CopiesState(SettingsPreview.changing.live["history"]!); #expect(c.title == "Changing folder" && c.detail.hasPrefix("1,204 of 6,630 checked") && !c.canRun)
        #expect(CopiesState(["state": "moving", "on": true, "message": "Waiting for the new drive."]).detail == "Waiting for the new drive.")
        let moving = AppModel.preview(.moving).me?.storage?.stores.first { $0.isMoving }; #expect(moving?.moveWords.hasSuffix("\(SettingsWords.copyingNow) · 42%") == true)
    }
    /// Off until somebody chooses: opening the question sends nothing, and choosing the answer already shown is still a choice.
    @Test @MainActor func onlyAChoiceIsSent() throws {
        let r = SettingsPreview.first.report!; #expect(SetupDraft().values(.history, r).isEmpty); var d = SetupDraft(); d.noting(.history, r); d.keeps = false; #expect(d.values(.history, r) == ["history.on": false])
        #expect(!CopiesState.checking.canRun && CopiesState(["state": "waiting", "on": true, "message": "Choose the folder again."]).title == "Choose the folder again")
    }
    /// The yes names the list that was on screen. When something changed meanwhile, the new list is shown under its own ID.
    @Test @MainActor func aYesIsForTheListThatWasShown() async throws {
        let seen = Sent(), path = NSTemporaryDirectory() + "asked\(getpid()).s", report = SettingsPreview.first.report!, later = Switchable(), first = SetupRequest(by: "codex", run: nil, fields: [.init("history.on", before: false, after: true), .init("macs.name", before: "Pro", after: "Studio")], each: false), next = SetupRequest(by: "codex", run: nil, fields: [first.fields[0]], each: false)
        let server = try TinyHelper(path) { r in
            seen.add(r); var p = report; p.asked = later.ok ? next : first; if let a = Self.basics(r, p) { return a }
            if r.args["id"] == .string(first.id), r.args["action"] == "approve" { later.ok = true; return Answer(req: r.id, outcome: .notDone, error: Failure(.notMet, "Settings changed elsewhere.")) }; return Answer(req: r.id)
        }
        defer { server.stop() }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload(); let a = try #require(s.report?.waiting); #expect(a.id == first.id); await s.answer(a, "approve"); #expect(s.report?.waiting?.id == next.id && s.problems[AskedCard.key]?.code == .notMet)
        await s.answer(next, "decline"); let sent = seen.last("setup-set")!.args; #expect(sent["action"] == "decline" && sent["id"] == .string(next.id)); var over = s.report!; over.asked?.state = .declined; #expect(over.waiting == nil)
        #expect(FieldWords.exact(.array([["title": "mini", "hosts": ["mini.local"], "shareChats": true]]), nil).contains("mini.local") && FieldWords.exact(nil, nil) == SettingsWords.none)
        #expect(FieldWords.value("UNAS", nil) == "UNAS" && FieldWords.exact("UNAS", nil) == SettingsWords.quote("UNAS"))      // alone in a row, and in what a person is asked to say yes to
        let mini: JSONValue = ["id": "mini", "title": "mini", "hosts": ["mini.local"], "shareChats": false], shared: JSONValue = ["id": "mini", "title": "mini", "hosts": ["mini.local"], "shareChats": true], air: JSONValue = ["id": "air", "title": "Air", "hosts": ["air.local"]]
        let d = try #require(FieldWords.difference(.array([mini]), .array([shared, air]))); #expect(d.count == 2 && d[0].contains(SettingsWords.copiesOn) && d[0].contains(SettingsWords.copiesOff) && d[1].hasPrefix("Add “Air”"))
        #expect(FieldWords.difference(.array([mini, air]), .array([mini])) == [SettingsWords.removes(FieldWords.exact(air, nil))] && FieldWords.difference(true, false) == nil)
    }
    /// A level lowered while Finish was at work stays lowered, and the other answers are still saved.
    @Test @MainActor func aLevelLoweredMeanwhileStaysLowered() async throws {
        let seen = Sent(), path = NSTemporaryDirectory() + "lower\(getpid()).s", later = Switchable(); var first = SettingsPreview.first.report!; first.revision = "c1"; let report = first
        let server = try TinyHelper(path) { r in
            var now = report; if later.ok { now.revision = "c3"; now.access.level = "read"; if let i = now.fields.firstIndex(where: { $0.id == "access.level" }) { now.fields[i].value = "read" } }
            if let a = Self.basics(r, now) { return a }
            seen.add(r); guard r.args["action"] == "set" else { return Answer(req: r.id) }
            if r.args["values"]?["history.place"] != nil { later.ok = true; return Answer(req: r.id, data: ["id": "c2"]) }      // lowered elsewhere just after this one
            return r.args["if_revision"] == "c3" ? Answer(req: r.id) : Answer(req: r.id, outcome: .notDone, error: Failure(.notMet, "The settings changed since you read them."))
        }
        defer { server.stop() }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload(); let g = SetupGuide(memory: nil); g.begin(s); g.change(.history, s) { $0.keeps = true; $0.place = "/Volumes/Shuttle/AgentHelper" }; g.change(.access, s) { $0.level = "manage" }
        #expect(await !g.finish(s)); #expect(seen.all("setup-set").map { $0.args["if_revision"] } == ["c1", "c2"] && g.saved == [.history] && g.failed[.access]?.message == SettingsWords.changedElsewhere && g.draft.level(s.report!) == "read")
    }
    /// Finishing what an agent did sends nothing that was left behind on the other route, and an open request is shown before anything is closed.
    @Test @MainActor func finishingTheAgentsSetUpSendsNoOldAnswers() async throws {
        let seen = Sent(), path = NSTemporaryDirectory() + "route\(getpid()).s", report = SettingsPreview.first.report!, asks = Switchable(), asked = SetupRequest(by: "codex", run: nil, fields: [.init("notify.on", before: true, after: false)], each: false)
        let server = try TinyHelper(path) { r in var p = report; if asks.ok { p.asked = asked }; if let a = Self.basics(r, p) { return a }; seen.add(r); return Answer(req: r.id) }; defer { server.stop() }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload(); let g = SetupGuide(memory: nil); g.begin(s); g.change(.access, s) { $0.level = "manage" }; g.go(.agent)
        #expect(await g.finish(s)); #expect(seen.all("setup-set").map { $0.args["action"] } == ["done"])
        asks.ok = true; await s.reload(); let h = SetupGuide(memory: nil); h.begin(s); h.go(.ask(.access)); #expect(await !h.finish(s)); #expect(h.page == .agent && h.endsWithAgent && seen.count("setup-set") == 1)
    }
    /// A helper from before these fields is named as the reason, what an earlier one said goes, and the newer one is picked up again.
    @Test @MainActor func anOlderHelperIsSaid() async throws {
        let seen = Sent(), path = NSTemporaryDirectory() + "old\(getpid()).s", report = SettingsPreview.first.report!, old = Switchable()
        let server = try TinyHelper(path) { r in seen.add(r); return old.ok && r.verb.hasPrefix("setup") ? Answer(req: r.id, outcome: .notDone, error: Failure(.usage, "There is no command called “setup”.")) : Self.basics(r, report) ?? Answer(req: r.id) }; defer { server.stop() }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload(); #expect(s.report != nil && s.reportProblem == nil); old.ok = true; await s.reload(); #expect(s.report == nil && s.reportProblem?.message == SettingsWords.oldHelper); old.ok = false; await s.reload(); #expect(s.report != nil && !s.isOlder)
    }
    /// `build`: what the helper says of itself. nil: it is from before that was said.
    private static func basics(_ r: Request, _ report: SetupReport, build: String? = nil) -> Answer? {
        switch r.verb {
        case "config": Answer(req: r.id, data: Wire.value(Config(macID: "pro", macTitle: "Pro")))
        case "setup": Answer(req: r.id, data: Wire.value(report))
        case "snapshot": Answer(req: r.id, data: Wire.value({ var f = PreviewData.fleet(needs: false, bare: true); if let i = f.macs.firstIndex(where: { $0.id == f.me }) { f.macs[i].update = build.map { .init(build: $0, version: "1.0", hasSource: false) } }; return f }()))
        default: nil
        }
    }
    /// Choices that cannot be read are said to be so, and the window still opens and closes.
    @Test @MainActor func aReportThatFailsIsSaid() async throws {
        let path = NSTemporaryDirectory() + "noreport\(getpid()).s", report = SettingsPreview.first.report!
        let server = try TinyHelper(path) { r in r.verb == "setup" ? Answer(req: r.id, data: "nonsense") : Self.basics(r, report, build: "202612280900") ?? Answer(req: r.id) }
        defer { server.stop() }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload(); let g = SetupGuide(memory: nil); g.begin(s); #expect(s.reportProblem?.message == SettingsWords.cantLoadSetup && !s.isOlder && !g.canGoOn && s.config != nil)
    }
    /// The middle of an update: the app is new, the helper of build 202612271627 still answers. It knows set-up, but not this app, and its answer to that is a refusal. The helper's age is what is said, not a fault.
    @Test @MainActor func aHelperThatDoesNotKnowTheNewAppIsSaidToBeOlder() async throws {
        let path = NSTemporaryDirectory() + "between\(getpid()).s", report = SettingsPreview.first.report!, new = Switchable()
        let server = try TinyHelper(path) { r in
            if r.verb == "setup", !new.ok, r.args["window"] != nil { return Answer(req: r.id, outcome: .notDone, error: Failure(.ownerOnly, "Only the app says what its window shows.")) }
            return Self.basics(r, report, build: new.ok ? "202612280900" : nil) ?? Answer(req: r.id)
        }
        defer { server.stop() }
        let s = SettingsStore(model: AppModel(socket: path)); await s.shows(SetupWindow(.ask, group: "macs", number: 1, count: 4))
        #expect(s.isOlder && s.reportProblem?.message == SettingsWords.oldHelper)
        new.ok = true; await s.reload(); #expect(!s.isOlder && s.reportProblem == nil && s.report != nil)
    }
    @Test @MainActor func whichHelperIsOlder() {
        func me(_ build: String?) -> MacSnapshot { var m = MacSnapshot(id: "pro", title: "Pro", state: .live); m.update = build.map { .init(build: $0, version: "1.0", hasSource: false) }; return m }
        #expect(SettingsStore.isOlder(me(nil), than: "202612280900") && SettingsStore.isOlder(me("202612271627"), than: "202612280900"))
        #expect(!SettingsStore.isOlder(me("202612280900"), than: "202612280900") && !SettingsStore.isOlder(me("202612290900"), than: "202612280900") && !SettingsStore.isOlder(me("202612280900"), than: nil) && !SettingsStore.isOlder(nil, than: "202612280900"))
    }
    /// Pressing Continue all the way is a good set-up, and nothing about chats, drives or the VPN is turned on. The other Macs come first, also when none was found yet.
    @Test @MainActor func oneMacIsAskedLittle() async throws {
        let s = SettingsStore(model: .preview(.firstRun), preview: { var p = SettingsPreview.first; p.found = nil; return p }()), g = SetupGuide(memory: nil); g.begin(s)
        var clicks = 1; while let n = g.next { g.go(n); clicks += 1 }; #expect(g.steps == [.macs, .history, .access] && g.page == .last && DashPage.extras.contains(.vpn) == VPNFileKind.shown && MenuPart.offered.contains(.vpn) == VPNFileKind.shown && clicks <= 4)      // three questions and two switches, whatever was found
        for x in SetupStep.allCases { #expect(g.draft.values(x, s.report!).isEmpty) }
        let many = SetupGuide(memory: nil), t = SettingsStore(model: .preview(.firstRun), preview: .first); many.begin(t); #expect(many.steps == [.macs, .history, .access] && many.page == .ask(.macs) && many.toInstall(t).map(\.id) == ["mini", "air"]); many.change(.macs, t) { $0.unticked = ["air"] }; #expect(many.toInstall(t).map(\.id) == ["mini"])
        g.add(" studio ", s); #expect(g.toInstall(s).map(\.hosts) == [["studio"]])
    }
    /// A row is ticked only by the installer's own word, and the seldom ones show only when they happen.
    @Test func installationRowsSayWhatIsKnown() {
        func e(_ s: InstallStage, _ st: InstallEvent.State, _ f: InstallFailure? = nil) -> InstallRun.Update { .stage(InstallEvent(stage: s, state: st, seconds: nil, text: "", failure: f)) }
        var p = InstallProgress([e(.check, .done)]); #expect(p.rows(other: false).map(\.row) == [.copy, .place, .start] && p.state(of: .copy) == .running && p.state(of: .start) == .waiting)
        p.take(e(.copy, .done)); p.take(e(.stop, .done)); #expect(p.state(of: .copy) == .done && p.state(of: .place) == .running && p.rows(other: true).map(\.row) == [.connect, .copy, .place, .start])
        p.take(e(.start, .failed, InstallFailure(reason: .noAnswer, message: "No answer.", fix: "Try again."))); p.take(.ended(InstallResult(outcome: .restored, from: nil, to: nil, seconds: 3)))
        #expect(!p.isInstalled && p.state(of: .start) == .failed && p.problem(isRunning: false, mac: "Air")?.message == say("Install.noAnswer", "Air") && p.said == "No answer. Try again."); #expect(InstallProgress().problem(isRunning: false, mac: "Air")?.code == .unconfirmed && InstallProgress().problem(isRunning: true, mac: "Air") == nil)
    }
    /// Everything is in place and running, and only opening the new app failed. The window stays and offers to open it.
    @Test func anInstalledAppThatDidNotOpenIsNotTheEnd() {
        func e(_ s: InstallStage, _ st: InstallEvent.State, _ f: InstallFailure? = nil) -> InstallRun.Update { .stage(InstallEvent(stage: s, state: st, seconds: nil, text: "", failure: f)) }
        let all: [InstallRun.Update] = [e(.copy, .done), e(.switch, .done), e(.start, .done)], end = InstallRun.Update.ended(InstallResult(outcome: .installed, seconds: 3))
        let shut = InstallProgress(all + [e(.open, .failed, InstallFailure(reason: .other, message: "It could not be opened.", fix: "Open it."))] + [end]); #expect(shut.isInstalled && shut.isNotOpen)
        let open = InstallProgress(all + [e(.open, .done), end]); #expect(open.isInstalled && !open.isNotOpen); #expect(!InstallProgress(all + [end]).isNotOpen)
    }
    /// No reason an installation can fail for is left in English in another language, and each names the Mac and a way on.
    @Test func everyInstallFailureIsSaidInEveryLanguage() throws {
        for r in InstallFailure.Reason.allCases { for l in Language.all.map { Language($0) } {
            let m = l.text("Install.\(r.key)", ["Air"]) ?? "", f = l.text("Install.\(r.key).fix", []) ?? ""; #expect(m.contains("Air") && !f.isEmpty && !f.contains("Install."), "\(r) \(l.code)")
            if !l.code.hasPrefix("en") { let en = Language("en-GB"); #expect(m != en.text("Install.\(r.key)", ["Air"]) && f != en.text("Install.\(r.key).fix", []), "\(r) \(l.code)") }
        } }
    }
    /// One Mac that fails does not hold up the next, only installed ones join the list, with chats off, and trying again leaves the good ones alone.
    @Test @MainActor func otherMacsAreInstalledOneByOne() async throws {
        let seen = Sent(), path = NSTemporaryDirectory() + "others\(getpid()).s", report = SettingsPreview.first.report!
        let server = try TinyHelper(path) { r in
            seen.add(r)
            switch r.verb {
            case "config": return Answer(req: r.id, data: Wire.value(Config(macID: "pro", macTitle: "Pro")))
            case "setup": return Answer(req: r.id, data: Wire.value(report))
            case "snapshot": return Answer(req: r.id, data: Wire.value(PreviewData.fleet(needs: false, bare: true)))
            default: return Answer(req: r.id)
            }
        }
        defer { server.stop() }
        var asked: [[String]] = [], works = false
        let g = InstallGuide { m in
            asked.append(m.hosts); let ok = works || m.id == "air"
            return InstallRun.made(up: ok ? [.ended(InstallResult(outcome: .installed, from: nil, to: "2", seconds: 1))] : [.stage(InstallEvent(stage: .connect, state: .failed, seconds: 1, text: "", failure: InstallFailure(reason: .unreachable, message: "No reply.", fix: "Wake it."))), .ended(InstallResult(outcome: .unchanged, from: nil, to: nil, seconds: 1))])
        }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload()
        await g.install(on: [SettingsPreview.mini, SettingsPreview.air], s); #expect(asked == [["mini.local", "mini"], ["air.local"]] && !g.isDone("mini") && g.isDone("air") && g.now == nil)
        #expect(seen.last("peer-add")?.args["id"] == "air" && seen.last("peer-add")?.args["sync_chats"] == false)
        works = true; await g.install(on: [SettingsPreview.mini, SettingsPreview.air], s); #expect(asked.count == 3 && asked.last == ["mini.local", "mini"] && g.isDone("mini"))
    }

    /// A Mac added from the command while the page was open is still there after a switch on the page is pressed.
    @Test @MainActor func aSwitchDoesNotDropAMacAddedElsewhere() async throws {
        let seen = Sent(), path = NSTemporaryDirectory() + "macs\(getpid()).s", later = Switchable(), report = SettingsPreview.first.report!
        let server = try TinyHelper(path) { r in
            seen.add(r)
            switch r.verb {
            case "config": var c = Config(macID: "pro", macTitle: "Pro"); c.peers = later.ok ? [SettingsPreview.mini, SettingsPreview.air] : [SettingsPreview.mini]; return Answer(req: r.id, data: Wire.value(c))
            case "setup": return Answer(req: r.id, data: Wire.value(report))
            case "snapshot": return Answer(req: r.id, data: Wire.value(PreviewData.fleet(needs: false, bare: true)))
            default: return Answer(req: r.id)
            }
        }
        defer { server.stop() }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload(); #expect(s.peers.map(\.id) == ["mini"]); later.ok = true
        await s.copyChats(SettingsPreview.mini, false); let sent = seen.last("setup-set")?.args
        #expect(Set(sent?["values"]?["macs.others"]?.items.compactMap { $0["id"]?.string } ?? []) == ["mini", "air"]); #expect(sent?["if_revision"]?.string == report.revision)
        // The first VPN: its kind and its server go together.
        #expect(await s.saveVPN("vpn.server", "proxy.example.com:1080", as: .socks5)); #expect(seen.last("setup-set")?.args["values"] == ["vpn.kind": "socks5", "vpn.server": "proxy.example.com:1080"])
    }

    /// Edits made faster than the helper answers are sent one by one, each from what the one before it left. None is lost and none is put back.
    @Test @MainActor func quickEditsAllSurvive() async throws {
        let seen = Sent(), path = NSTemporaryDirectory() + "quick\(getpid()).s", report = SettingsPreview.first.report!, kept = Kept()
        let server = try TinyHelper(path) { r in
            seen.add(r); usleep(20_000)
            switch r.verb {
            case "config": var c = Config(macID: "pro", macTitle: "Pro"); c.peers = kept.peers; return Answer(req: r.id, data: Wire.value(c))
            case "setup": var p = report; if let i = p.fields.firstIndex(where: { $0.id == "history.providers" }) { p.fields[i].value = kept.tools }; return Answer(req: r.id, data: Wire.value(p))
            case "setup-set": if let m = r.args["values"]?["macs.others"] { kept.share(m.items) }; if let t = r.args["values"]?["history.providers"] { kept.tools = t }; return Answer(req: r.id)
            default: return Self.basics(r, report) ?? Answer(req: r.id)
            }
        }
        defer { server.stop() }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload(); let all: [JSONValue] = ["claude", "codex", "antigravity"]
        async let a: Void = s.copyChats(kept.peers[0], false); async let b: Void = s.copyChats(kept.peers[1], false); _ = await (a, b); #expect(kept.peers.map(\.syncChats) == [false, false])
        func untick(_ v: JSONValue) async { await s.change("history.providers") { Ticks.setting(v, on: false, Ticks.picked($0, all: all), all: all, alone: []) } }
        async let c: Void = untick("claude"); async let d: Void = untick("codex"); _ = await (c, d); #expect(kept.tools == .array(["antigravity"]))
        // A new name leaves the sharing as the helper has it.
        #expect(await s.savePeer("k", id: "mini", title: "Mini", hosts: ["mini"])); #expect(seen.last("peer-add").map { $0.args["sync_chats"] == nil } == true)
        // The menu: both edits are on screen at once and both are sent, each as only what it touched.
        s.model.panel = Catalogue.builtIn.panel; var one = s.model.panel; one.size = .compact; async let e = s.arrange(one); await Task.yield(); var two = s.model.panel; two.limits = two.limits == .used ? .left : .used; async let f = s.arrange(two); _ = await (e, f)
        #expect(seen.all("catalogue").filter { $0.args["action"] == "set" }.count == 2 && s.settledPanel == nil && !s.running.contains(MenuBarTab.key))
    }

    // MARK: Pages

    @Test func layoutMovesOnlyItsOwnKind() {
        let all = Catalogue.builtIn.panel.sections, moved = MenuLayout.moving(.macs, to: 0, in: all)
        #expect(MenuLayout.order(of: [.accounts, .macs], in: moved) == [.macs, .accounts]); #expect(moved.filter { $0 != .usage && $0 != .macs } == all.filter { $0 != .usage && $0 != .macs }); #expect(MenuLayout.moving(.history, to: 9, in: all) == all)
        let off = MenuLayout.setting(.awake, on: false, in: all + [.awake]); #expect(!off.contains(.awake) && MenuLayout.order(of: [.awake, .vpn], in: off) == [.awake, .vpn]); #expect(MenuLayout.setting(.awake, on: true, in: all).last == .awake && Catalogue.builtIn.panel.preset == .simple)
        var mine = CataloguePanel(); mine.limits = .left; mine.hidden = ["macs": ["air"]]
        for p in CataloguePanel.Preset.allCases { let n = mine.applying(p); #expect(n.sections.first == .needs && n.preset == p && n.limits == .left && n.hidden == mine.hidden) }
    }
    /// By Mac, the Macs, accounts and agents move as the one part they are, and keep their own order for the day they are listed apart again.
    @Test func theListByMacMovesAsOne() {
        let all: [CataloguePanel.Section] = [.needs, .usage, .history, .agents, .macs, .today, .graph]
        #expect(MenuPart.sections(isByMac: true, in: all) == [.macs, .history, .today, .storage] && MenuPart.sections(isByMac: false, in: all + [.backups]).contains(.backups))
        #expect(MenuLayout.joined(all) == [.needs, .macs, .history, .today, .graph])
        #expect(MenuLayout.moving(.macs, to: 1, in: all, isByMac: true) == [.needs, .history, .usage, .agents, .macs, .today, .graph])
        #expect(MenuLayout.moving(.today, to: 0, in: all, isByMac: true) == [.needs, .today, .usage, .agents, .macs, .history, .graph])
    }
    /// One choice sends one key, so a choice made elsewhere meanwhile stays.
    @Test func onlyWhatChangedIsSent() throws {
        var old = CataloguePanel(); old.hidden = ["macs": ["air"]]; var new = old; new.size = .compact; #expect(new.changes(from: old) == ["size": "compact"])
        var now = old; now.icon = .number; now.hidden["usage"] = ["x"]; let got = try now.changed(by: new.changes(from: old)); #expect(got.icon == .number && got.size == .compact && got.hidden == now.hidden)
        new.hidden["macs"] = nil; #expect(new.changes(from: old) == ["size": "compact", "hidden": ["macs": .null]])
    }
    @Test func clearingAColourLeavesAnotherMacsChoiceAlone() throws {
        let old = CataloguePanel(colours: ["claude": "#ABCDEF"])
        let edit = CataloguePanel().changes(from: old)
        #expect(edit == ["colours": ["claude": .null]])
        let now = CataloguePanel(colours: ["claude": "#ABCDEF", "codex": "#123456"])
        #expect(try now.changed(by: edit).colours == ["codex": "#123456"])
    }
    @Test func itemsMoveAndHideWithoutLosingWhatIsAway() {
        #expect(MenuLayout.moved("b", to: 0, shown: ["a", "b", "c"], kept: ["c", "gone"]) == ["b", "a", "c", "gone"])
        #expect(MenuLayout.hiding("a", true, in: ["gone"]) == ["gone", "a"] && MenuLayout.hiding("a", false, in: ["a"]) == nil)
        #expect(MenuLayout.sorted([.init(id: "a", title: "A"), .init(id: "b", title: "B"), .init(id: "c", title: "C")], by: ["c", "gone"]).map(\.id) == ["c", "a", "b"])
        #expect(SettingsWords.listLine(rows: nil, needed: true, hidden: 2) == "All rows · when needed · 2 hidden")
    }
    @Test func watchingOneDriveLessNamesTheOthers() {
        #expect(Watching.setting("a", on: false, "all", all: ["a", "b"]) == .array(["b"])); #expect(Watching.setting("a", on: true, .array(["b"]), all: ["a", "b"]) == "all"); #expect(Watching.setting("b", on: false, .array(["b"]), all: ["a", "b"]) == "none"); #expect(!Watching.isOn("a", .array(["b"])))
    }
    /// A network drive is offered for copies, never for a chat that is in use.
    @Test func networkDrivesHoldCopiesOnly() {
        let drives = [PreviewData.drive("d0", "HD", nil, .internal, 9, 9), PreviewData.drive("d1", "Shuttle", nil, .external, 9, 9), PreviewData.drive("n", "U", nil, .network, 9, 9)], roots = [StorageRoot(id: "r", title: "SSD", kind: .external, driveID: "d1", path: "/Volumes/Shuttle/AgentHelper")]
        let p = Place.all(roots, drives); #expect(p.map(\.id) == ["r", "n"]); #expect(p.map(\.holdsChats) == [true, false]); #expect(p[0].isHere)
    }
    /// The page says only what is known. Nothing used yet is not called allowed.
    @Test func permissionsAreNotGuessed() {
        let rows = PermissionRow.rows(me: PreviewData.fleet(needs: false, bare: true).macs[0], isDown: false, login: .off, alerts: .notAsked, roots: [], peers: [SettingsPreview_mini])
        #expect(rows.first { $0.id == "network" }?.state == SettingsWords.notCheckedYet); #expect(rows.first { $0.id == "alerts" }?.fix == .askAlerts); #expect(rows.first { $0.id == "ssh/mini" }?.state == SettingsWords.notCheckedYet); #expect(Set(rows.map(\.id)).count == rows.count)
        // The menu app and the helper are allowed apart from each other.
        func state(_ id: String, _ login: SystemSettings.Login, _ blocked: Bool) -> String? { PermissionRow.rows(me: nil, isDown: blocked, login: login, helperBlocked: blocked, alerts: .on, roots: [], peers: []).first { $0.id == id }?.state }
        #expect(state("background", .on, true) == SettingsWords.approval && state("login", .on, true) == SettingsWords.on); #expect(state("background", .needsApproval, false) == SettingsWords.replying && state("login", .needsApproval, false) == SettingsWords.approval)
        #expect(rows.first { $0.id == "full-disk" }?.state == SettingsWords.accessUnknown); #expect(PermissionRow.rows(me: nil, isDown: false, isChecking: true, login: .off, alerts: .on, roots: [], peers: []).first { $0.id == "background" }?.state == SettingsWords.checkingHelper)
    }
    @Test func copiesSayWhatHappened() {
        func b(_ h: Health, saved: Int, at: Date? = Date()) -> BackupStatus { BackupStatus(running: false, destination: "UNAS", lastFinished: at, sources: [.init(id: "claude", title: "", found: 10, saved: saved, skipped: 0, oldestUnprotected: nil, verifiedTo: nil, error: nil)], health: h, message: "x") }
        #expect(CopiesState(nil, isOn: true, hasPlace: false).title == SettingsWords.noCopies); #expect(CopiesState(b(.ok, saved: 10), isOn: false, hasPlace: true).title == SettingsWords.copiesPaused); #expect(CopiesState(b(.ok, saved: 8), isOn: true, hasPlace: true).detail.contains("2 waiting")); #expect(CopiesState(b(.problem, saved: 8), isOn: true, hasPlace: true).level == .critical)
        #expect(!CopiesState(b(.ok, saved: 10, at: nil), isOn: true, hasPlace: true).title.contains(SettingsWords.backedUp))
    }
    /// "Nothing" and "Same as the rest" stand alone, and an empty list is never sent where the field has a word for it.
    @Test func ticksKeepTheOrderAndTheWords() {
        let all: [JSONValue] = ["chats", "plans", "skills"]
        #expect(Ticks.setting("chats", on: true, ["skills"], all: all, alone: ["same", "none"]) == .array(["chats", "skills"])); #expect(Ticks.setting("skills", on: false, ["skills"], all: all, alone: ["same", "none"]) == "none"); #expect(Ticks.setting("skills", on: false, ["skills"], all: all, alone: []) == .array([]))
    }
    @Test @MainActor func reportsAreReadByName() {
        let ok = CopiesState(SettingsPreview.history); #expect(ok.title.hasPrefix("Saved ") && ok.title.count > 8 && ok.detail.hasPrefix(SettingsWords.nextCopy("")) && ok.level == .calm && ok.canRun)      // when, and when next. How much there is stands in its own card
        // Paused is not off, and it says since when nothing was copied.
        let held = CopiesState(["on": true, "paused": true, "state": "paused", "message": "Backed up.", "gap": ["from": Wire.value(Date(timeIntervalSinceNow: -60)), "to": .null]]); #expect(held.title == SettingsWords.copiesHeld && !held.canRun && held.detail.contains(String(SettingsWords.gap("\u{1}").prefix { $0 != "\u{1}" })))
        let none = HoursMenu.choices(nil, 5).map(\.0); #expect(none.first == 1 && none.contains(5)); #expect(SettingsWords.every(hours: 0) == "Only when asked")
        for (state, runs) in [("off", false), ("no_place", false), ("running", false), ("paused", false), ("incomplete", true), ("something new", false)] { let s = CopiesState(.object(["state": .string(state)])); #expect(s.canRun == runs); #expect(s.level != .critical); #expect((s.title == SettingsWords.unknown) == (state == "something new")) }
        let apps = SettingsPreview.vpn["apps"]!.items, vendors = SettingsPreview.vpn["vendors"]!.items
        #expect(VPNApps.words(apps[0], vendors).hasPrefix("OpenAI · \(SettingsWords.through)")); #expect(VPNApps.words(apps[1], vendors) == SettingsWords.waitingConnection); #expect(VPNApps.words(.null, vendors) == SettingsWords.unknown)
    }
    /// The page reads the report by name, so its sample has to be one the helper could send.
    @Test @MainActor func samplesAreRealReports() throws {
        let v = try Wire.decode(VPNReport.self, from: SettingsPreview.vpn); #expect(v.apps.count == 4 && v.vendors.count == 3 && v.exit?.same == false && v.state == .on)
        let r = try Wire.decode(AwakeReport.self, from: SettingsPreview.awake); #expect(r.reasons.count == 3 && r.rules.count == 2 && r.choices?.count == 4 && r.settings.drives == ["d1"] && r.settings.battery == 20)
        #expect(Wire.value(r)["settings"]?["low_power"] == true)
    }
    /// The date is the last time all of a Mac's chats were copied. A missing folder on this Mac counts as incomplete, whatever the other Macs did.
    @Test @MainActor func aCopyIsNotCompleteUntilConfirmed() {
        let start = Date(), p = PeerSpec(id: "mini", title: "mini", hosts: ["mini"], syncChats: true); var off = p; off.syncChats = false
        func row(_ ok: Bool = true, at: Date? = nil, files: Int = 0, error: String? = nil, id: String = "mini") -> SyncStatus.PeerSync { .init(id: id, reachable: ok, route: nil, lastSynced: at, filesMoved: files, bytesMoved: 9, conflicts: 0, error: error) }
        func s(_ rows: SyncStatus.PeerSync..., running: Bool = false) -> SyncStatus { .init(running: running, lastStarted: start, lastFinished: start, lastForced: nil, perPeer: rows, message: "") }
        #expect(CopyResult(p, s(row(at: start))).state == .copied); #expect(CopyResult(p, s(row(files: 3))).state == .partial); #expect(CopyResult(p, s(row())).words.contains(SettingsWords.neverCopied)); #expect(CopyResult(p, s(row(at: start), running: true)).state == .checking)
        #expect(CopyResult(p, s(row(false))).level == .fast); let full = CopyResult(p, s(row(at: start, error: "No room."))); #expect(full.state == .trouble && full.words.hasPrefix("No room. Last full copy ") && !full.words.contains("all copied")); #expect(CopyResult(off, s(row(at: start))).state == .off); #expect(CopyResult(p, s()).state == .unknown && CopyResult(p, nil).state == .unknown)
        let none = row(at: nil, error: "Choose a folder to share chats.", id: "pro"), all = s(none, row(at: start)); #expect(CopyResult.sum(all, [CopyResult(none, isRunning: false), CopyResult(p, all)]).contains("1 incomplete"))
        #expect(!SettingsStore(model: .preview(.calm), preview: .ready).sharesChats)      // no switch while it cannot be turned on
    }
    @Test @MainActor func aMacInTheMenuListHasItsOwnShape() {
        let made = ["MacBook Pro", "Mac mini", "Mac Studio", ""].map { MenuItemRow.mac(.init(id: $0, title: "Desk", model: $0)).symbol }
        #expect(made == [Symbols.laptop, Symbols.macMini, Symbols.macStudio, Symbols.otherMac])
    }
    @Test func factsAreJoinedOnce() { #expect(SettingsWords.join("One.", nil, "", "two", "three") == "One. two · three"); #expect(SettingsWords.join(nil) == "") }
}
private let SettingsPreview_mini = PeerSpec(id: "mini", title: "mini", hosts: ["mini"])
/// What a made-up helper has saved.
private final class Kept: @unchecked Sendable {
    private let l = NSLock(); private var p = [PeerSpec(id: "mini", title: "mini", hosts: ["mini"], syncChats: true), PeerSpec(id: "air", title: "Air", hosts: ["air"], syncChats: true)], t: JSONValue = .array(["claude", "codex", "antigravity"])
    var peers: [PeerSpec] { l.withLock { p } }; var tools: JSONValue { get { l.withLock { t } } set { l.withLock { t = newValue } } }
    func share(_ m: [JSONValue]) { l.withLock { for i in p.indices { if let on = m.first(where: { $0["id"]?.string == p[i].id })?["shareChats"]?.bool { p[i].syncChats = on } } } }
}
/// What a made-up helper was sent.
private final class Sent: @unchecked Sendable {
    private let l = NSLock(); private var r: [Request] = []; func add(_ x: Request) { l.withLock { r.append(x) } }
    func all(_ v: String) -> [Request] { l.withLock { r.filter { $0.verb == v } } }; func last(_ v: String) -> Request? { all(v).last }; func count(_ v: String) -> Int { all(v).count }
}
private final class Switchable: @unchecked Sendable { private let l = NSLock(); private var v = false; var ok: Bool { get { l.withLock { v } } set { l.withLock { v = newValue } } } }
