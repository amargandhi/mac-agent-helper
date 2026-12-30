import Foundation
import Testing
import HelperCore
@testable import agentbar

/// What an agent is told that has never heard of the app, from a downloaded copy to the end of set-up.
@Suite struct SetupGuideTests {
    private let app = URL(fileURLWithPath: "/Volumes/New/Mac Agent Helper.app")

    @Test func aNewcomerLearnsWhatToDo() {
        let t = SetupGuideText.text(.here, app: app)
        #expect(t.hasPrefix("Mac Agent Helper saves the agent history") && t.contains("never runs or directs agents"))
        for part in ["LOOK", "ASK the owner only these", "CHOOSE the rest", "SAVE", "UNDO", "Cannot be undone", "ONLY THE OWNER", "END", "plain words"] { #expect(t.contains(part), "\(part)") }
        #expect(!t.contains("..") && !t.contains("deploy.sh") && !t.contains("INSTALL. Not"))
        #expect(t.utf8.count < 7500, "\(t.utf8.count)")       // it costs tokens each time
    }
    /// History, then Macs, then accounts, in that order, and also in what is asked. The extras are never asked about or shown as a choice to make.
    @Test func whatTheAppIsForComesFirst() throws {
        let t = SetupGuideText.text(.here), at = ["  History:", "  Macs:", "  Accounts:", "Extras, only if the owner asks"].map { t.range(of: $0)?.lowerBound }
        #expect(!at.contains(nil) && at.compactMap(\.self) == at.compactMap(\.self).sorted()); #expect(SetupGuideText.parts.map(\.field).prefix(2) == ["history.place", "macs.others"])
        let main = SetupFields.all.filter(\.main); #expect(main.first?.group == "history" && !main.contains { SetupFields.extras.contains($0.group) } && !SetupGuideText.parts.contains { p in SetupFields.extras.contains { p.field.hasPrefix($0) } })
        #expect(Set(SetupFields.all.map(\.group)) == Set(SetupFields.groups.map(\.id)))       // a field in no group would be lost
        for c in [["find", "WORDS"], ["usage", "--by", "account"], ["show"], ["show", "usage"]] { #expect(t.contains("MacAgentHelper " + c.joined(separator: " ").replacing("WORDS", with: "\"WORDS\""))); #expect(throws: Never.self, "\(c)") { try Command.parse(c, environment: ["CLAUDECODE": "1"]) } }
    }
    /// A main choice that is added later has to be put in the guide too.
    @Test func everyMainChoiceIsInIt() {
        let there = Set(SetupGuideText.parts.map(\.field)), all = Set(SetupFields.all.filter(\.main).map(\.id))
        #expect(all.subtracting(there) == ["access.level"] && SetupGuideText.text(.here).contains("what agents may do here")); #expect(there.allSatisfy { SetupFields.byID[$0] != nil })
        // What an agent cannot settle by itself is asked, never chosen.
        for p in SetupGuideText.parts { let s = SetupFields.byID[p.field]!; if s.words || s.askOnly { #expect(p.asks != nil, "\(p.field)") } }
    }
    /// Every command it names is one this version understands.
    @Test func itsCommandsWork() throws {
        let words = SetupGuideText.text(.here) + SetupGuideText.text(.new(isOpen: true), app: app)
        for m in words.matches(of: #/MacAgentHelper setup ([a-z]+(?:\.[a-z_]+)?)/#) {
            let w = String(m.1); if ["guide", "shows", "says"].contains(w) { continue }
            let more = ["set": ["drives.watch=all"], "step": ["x"]][w] ?? []
            #expect(throws: Never.self, "\(w)") { try Command.parse(["setup", w] + more, environment: ["CLAUDECODE": "1"]) }
        }
        #expect(throws: Never.self) { try Command.parse(["peer-discover", "--owner-said", "Set this Mac up"], environment: ["CLAUDECODE": "1"]) }
        #expect(try OwnCommands.answer(["setup", "guide"])?.text.contains("LOOK") == true); #expect(try SetupGuideText.answer(["setup", "drives"]) == nil); #expect(try SetupGuideText.answer(["guide"]) == nil)
    }
    @Test func aCopyThatIsNotInstalledSaysHow() {
        for open in [true, false] {
            let t = SetupGuideText.text(.new(isOpen: open), app: app); #expect(t.contains("\"/Volumes/New/Mac Agent Helper.app/Contents/MacOS/MacAgentHelper\" install --owner-said")); #expect(t.contains("first screen") == open)
            let f = SetupStart.why(.new(isOpen: open), app: app); #expect(f?.message.contains("first screen") == open && f?.fix?.contains("MacAgentHelper\" install --owner-said") == true)
        }
        #expect(SetupStart.why(.here) == nil); #expect(SetupStart.why(.held)?.fix?.contains("App Background Activity") == true); #expect(SetupGuideText.text(.held).contains("WAITING FOR THE OWNER"))
        #expect(SetupStart.place(installed: true, item: { "held" }, open: { true }) == .held && SetupStart.place(installed: true, item: { "on" }, open: { true }) == .here && SetupStart.place(installed: false, item: { "held" }, open: { true }) == .new(isOpen: true))
    }
    /// Without a helper, a set-up command says what is in the way. Other commands answer as before.
    @Test func setUpSaysWhatIsInTheWay() throws {
        let none = URL(fileURLWithPath: "/nowhere/facts.json"), down: (Request, TimeInterval) throws -> Answer = { _, _ in throw Failure(.appDown, "No reply.") }
        func run(_ a: [String], _ p: SetupStart.Place) throws -> Answer { try Command.parse(a, environment: ["CLAUDECODE": "1"]).run(facts: none, place: { p }, send: down) }
        for a in [["setup"], ["setup", "status"], ["setup", "set", "drives.watch=all"]] {
            #expect(try run(a, .new(isOpen: true)).error?.message.contains("open on its first screen") == true); #expect(try run(a, .held).error?.fix?.contains("Login Items") == true); #expect(try run(a, .here).error?.message.contains("No reply.") == true)
        }
        #expect(try run(["show"], .new(isOpen: true)).error?.message.contains("first screen") != true)
    }
    /// The line in the app, the one in the notes and the rules all lead to the guide.
    @Test func theNotesLeadToIt() throws {
        let f = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "packaging/agent")
        let notes = try String(contentsOf: f.appending(path: "README.md"), encoding: .utf8)
        #expect(notes.contains("Run MacAgentHelper setup guide and follow it.")); #expect(try String(contentsOf: f.appending(path: "skill/agent-history-accounts-and-macs/SKILL.md"), encoding: .utf8).contains("MacAgentHelper setup guide"))
        // Here both are placeholders, and no address could be taken for a real one. In the copy for GitHub both are filled in, never one of them.
        let isFilled = !notes.contains("MAC_AGENT_HELPER_"), address = notes.contains(#/"https://github\.com/[\w.-]+/[\w.-]+/releases/latest/download/Mac-Agent-Helper\.zip"/#), team = notes.contains(#/leaf\[subject\.OU\] = \\"[A-Z0-9]{10}\\"/#)
        #expect(isFilled ? address && team : notes.contains("$MAC_AGENT_HELPER_DOWNLOAD_URL") && notes.contains("$MAC_AGENT_HELPER_TEAM_ID") && !address && !team && !notes.contains("releases/"))
    }

    /// The install steps as an agent runs them, with made-up tools. Whatever is wrong with the copy, nothing of it is started.
    @Test(arguments: [("", true), ("TEAM=OTHERTEAM1", false), ("SIGN=1", false), ("APPLE=1", false), ("FETCH=1", false), ("MAC_AGENT_HELPER_TEAM_ID=", false)]) func theInstallStepsStopAtAWrongCopy(wrong: String, installs: Bool) throws {
        let notes = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "packaging/agent/README.md"), encoding: .utf8)
        let steps = try #require(notes.components(separatedBy: "```zsh\n").dropFirst().first { $0.contains("install --owner-said") }?.components(separatedBy: "\n```").first)
            .replacing(#/leaf\[subject\.OU\] = \\"[A-Z0-9]{10}\\"/#, with: "leaf[subject.OU] = \\\"$MAC_AGENT_HELPER_TEAM_ID\\\"")       // filled in, in the copy for GitHub
        let home = URL(fileURLWithPath: "/tmp/ahi-" + UUID().uuidString.prefix(8)), bin = home.appending(path: "bin"); defer { try? FileManager.default.removeItem(at: home) }
        func tool(_ path: String, _ body: String) throws { let u = home.appending(path: path); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try ("#!/bin/sh\n" + body + "\n").write(to: u, atomically: true, encoding: .utf8); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path) }
        try tool("bin/curl", "exit ${FETCH:-0}"); try tool("bin/spctl", "exit ${APPLE:-0}"); try tool(".local/bin/MacAgentHelper", "exit 0")
        try tool("bin/ditto", "mkdir -p \"$4/Mac Agent Helper.app/Contents/MacOS\"; printf '#!/bin/sh\\necho x > \"$HOME/started\"\\n' > \"$4/Mac Agent Helper.app/Contents/MacOS/MacAgentHelper\"; chmod 755 \"$4/Mac Agent Helper.app/Contents/MacOS/MacAgentHelper\"")
        // The rule is read by Apple's own tool, so a slip in it is seen here. Whether it fits is then made up.
        try tool("bin/codesign", "for a; do case \"$a\" in -R=*) /usr/bin/csreq -r=\"${a#-R=}\" -t >/dev/null || exit 3; case \"$a\" in *'anchor apple generic and certificate leaf[subject.OU] = \"'\"${TEAM:-RIGHTTEAM1}\"'\"'*) exit 0;; esac; exit 3;; esac; done; exit ${SIGN:-0}")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-fc", steps]; p.standardOutput = Pipe(); p.standardError = Pipe()
        var env = ["HOME": home.path, "PATH": bin.path + ":/usr/bin:/bin", "TMPDIR": home.path, "MAC_AGENT_HELPER_DOWNLOAD_URL": "https://example.invalid/app.zip", "MAC_AGENT_HELPER_TEAM_ID": "RIGHTTEAM1"]
        if let i = wrong.firstIndex(of: "=") { env[String(wrong[..<i])] = String(wrong[wrong.index(after: i)...]) }
        p.environment = env; try p.run(); p.waitUntilExit()
        #expect(FileManager.default.fileExists(atPath: home.appending(path: "started").path) == installs, "\(wrong)"); #expect((p.terminationStatus == 0) == installs)
    }
}
