import Foundation
import Testing
@testable import AppUI
@testable import HelperCore

struct LocalToolsTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "ah-tools-" + UUID().uuidString)
    private func put(_ name: String, _ text: String) throws -> URL {
        let file = root.appending(path: name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file); return file
    }
    private func tidy() { try? FileManager.default.removeItem(at: root) }

    @Test @MainActor func everyFaultKeepsItsCodeAndWords() {
        let name = "agent.rules", path = NSHomeDirectory() + "/example/AGENTS.md"
        let cases: [(AgentFileFault.Kind, String, ErrorCode, String)] = [
            (.fileEdited, name, .failed, SettingsWords.fileEdited(name)),
            (.lineChanged, path, .failed, SettingsWords.lineChanged("~/example/AGENTS.md")),
            (.cantRead, name, .failed, SettingsWords.cantRead(name)),
            (.agentFilesMissing, "", .notFound, SettingsWords.agentFilesMissing),
            (.badSnippet, "", .failed, SettingsWords.agentFilesMissing),
            (.fileBusy, name, .failed, SettingsWords.fileBusy(name)),
            (.fileBusyKept, name, .failed, SettingsWords.fileBusyKept(name)),
            (.copyDiffers, name, .failed, SettingsWords.copyDiffers(name)),
            (.cantWrite, name, .failed, SettingsWords.cantWrite(name)),
            (.writeDiffers, name, .unconfirmed, SettingsWords.writeDiffers(name)),
            (.badJSON, "", .failed, SettingsWords.badJSON),
            (.oddHooks, "", .failed, SettingsWords.oddHooks)
        ]
        #expect(Set(cases.map { $0.0 }) == Set(AgentFileFault.Kind.allCases))
        for (kind, file, code, words) in cases {
            let f = AgentFilesText.failure(AgentFileFault(kind: kind, file: file))
            #expect(f.code == code && f.message == words && f.fix == nil && f.retry == "no" && f.retryAfter == nil, "\(kind)")
        }
        let other = AgentFilesText.failure(Failure(.notMet, "Wait", fix: "Try again", retry: "safe"))
        #expect(other.code == .notMet && other.message == "Wait" && other.fix == "Try again" && other.retry == "safe")
    }

    @Test @MainActor func aRefusedFileKeepsEveryByte() async throws {
        defer { tidy() }
        let text = "  My own rules\r\n\tCafe\u{301}  ", file = try put("agent.rules", text), setup = AgentSetup(home: root, source: root)
        let piece = AgentPiece(kind: .codexRules, tools: [.codex], text: "Our rule", place: file, target: file, state: .missing)
        #expect(throws: AgentFileFault(kind: .fileEdited, file: "agent.rules")) { try setup.install(piece) }
        let taught = Taught(setup); await taught.install([piece])
        #expect(taught.problems[piece.id]?.code == .failed && taught.problems[piece.id]?.message == SettingsWords.fileEdited("agent.rules"))
        #expect(taught.problem?.code == .notFound && taught.problem?.message == SettingsWords.agentFilesMissing)
        #expect(try Data(contentsOf: file) == Data(text.utf8))
        #expect(throws: AgentFileFault(kind: .agentFilesMissing)) { try setup.pieces() }
        #expect(throws: AgentFileFault(kind: .badSnippet)) { try SettingsJSON.sessionStartEntry(in: "{}") }
    }

    @Test(arguments: ["config.json", "helper.sqlite"]) func eitherFileMeansTheHelperHasRun(_ name: String) throws {
        defer { tidy() }
        #expect(LocalInstall.isNew(home: root))
        _ = try put("Library/Application Support/AgentHelper/" + name, "")
        #expect(LocalInstall.isNew(home: root) == false)
    }

    @Test func theInstallerGivesOnlyItsOutputInOrder() async throws {
        defer { tidy() }
        let file = try put("deploy.sh", #"print -u2 aside; print -rl -- "$@""#)
        var lines: [LocalInstall.Event] = []
        for await event in LocalInstall.run(file, ["first line", "second"]) { lines.append(event) }
        #expect(lines == [.line("first line"), .line("second")])
    }

    @Test(arguments: [true, false]) func missingAndCutShortHaveDifferentEnds(_ missing: Bool) async throws {
        defer { tidy() }
        if !missing { _ = try put("deploy.sh", #"print -r -- '{"schema":"agentbar-install/1","stage":"check","state":"done","ms":1000,"text":"Done."}'; exit 5"#) }
        var got: [InstallRun.Update] = []
        for await event in InstallRun.told(LocalInstall.run(root.appending(path: "deploy.sh"), []), stages: [.check, .copy]) { got.append(event) }
        guard case .ended(let end)? = got.popLast() else { Issue.record("No end"); return }
        var expected: [InstallRun.Update] = [.stage(.init(stage: .check, state: .running, text: InstallStage.check.doing))]
        if !missing {
            expected += [.stage(.init(stage: .check, state: .done, seconds: 1, text: "Done.")), .stage(.init(stage: .copy, state: .running, text: InstallStage.copy.doing))]
        }
        #expect(got == expected)
        #expect(end.outcome == (missing ? .unchanged : .unfinished))
        #expect(end.failure?.message == (missing ? say("InstallRun.theInstallerCouldNot") : say("InstallRun.theInstallerStoppedBefore")))
        #expect(end.failure?.fix == (missing ? say("InstallRun.copyTheAppAgain") : say("InstallRun.runItAgainIt")))
    }

    @Test(.timeLimit(.minutes(1))) func theInstallerFinishesAfterItsListenerGoes() async throws {
        defer { tidy() }
        let file = try put("deploy.sh", """
        print ready
        for i in {1..500}; do [[ -f "$1" ]] && break; /bin/sleep 0.02; done
        [[ -f "$1" ]] || exit 1
        for i in {1..4096}; do print 01234567890123456789012345678901 || exit 2; done
        : > "$2"
        """)
        let go = root.appending(path: "go"), done = root.appending(path: "done")
        func first() async -> LocalInstall.Event? {
            for await event in LocalInstall.run(file, [go.path, done.path]) { return event }
            return nil
        }
        let event = await first(); try #require(event == .line("ready"))
        try Data().write(to: go)
        for _ in 0..<500 {
            if FileManager.default.fileExists(atPath: done.path) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("The installer did not finish")
    }

    @Test(arguments: [0, 113, 7] as [Int32]) func startAsksOnlyForWhatIsNeeded(_ status: Int32) async {
        var calls: [[String]] = []
        let result = await LocalInstall.startHelper { tool, args in
            calls.append([tool] + args)
            return ShellResult(status: calls.count == 1 ? status : 7, out: "", err: "Refused", timedOut: false)
        }
        let job = "gui/\(getuid())/com.agenthelper.helper"
        var expected = [["/bin/launchctl", "kickstart", job]]
        if status == 0 { expected.append(["/bin/launchctl", "kill", "SIGCONT", job]) }
        #expect(calls == expected)
        #expect(result == (status == 0 ? .asked : status == 113 ? .missing : .refused("Refused")))
    }

    @Test(.timeLimit(.minutes(1)), arguments: [0, 5]) func theRemoverDrainsBothPipesAndUsesItsExitCode(_ code: Int) async throws {
        defer { tidy() }
        let out = "out-01234567890123456789012345678901", err = "err-01234567890123456789012345678901"
        let file = try put("uninstall.sh", """
        [[ ${+CLAUDECODE}${+CLAUDE_CODE_SESSION_ID}${+CLAUDE_PID}${+CODEX_THREAD_ID} = 0000 && $1 = --settings-too ]] || exit 9
        for i in {1..4096}; do print \(out); print -u2 \(err); done
        exit "$RESULT"
        """)
        let env = ["CLAUDECODE": "1", "CLAUDE_CODE_SESSION_ID": "2", "CLAUDE_PID": "3", "CODEX_THREAD_ID": "4", "RESULT": String(code)]
        let r = await LocalRemoval.run(file, settingsToo: true, environment: env)
        #expect(r.started && r.ok == (code == 0))
        #expect(r.lines.count == 4096 && r.lines.allSatisfy { $0 == (code == 0 ? out : err) })
    }

    @Test func anUpdateReadsTheKeptBuildAndTheInstallersEnd() async throws {
        defer { tidy() }
        let local = LocalUpdate(base: root), app = root.appending(path: "New.app"), kept = root.appending(path: "updates/was.app")
        #expect(local.was == nil)
        try FileManager.default.createDirectory(at: kept.appending(path: "Contents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": "42"], format: .xml, options: 0).write(to: kept.appending(path: "Contents/Info.plist"))
        #expect(local.was == "42")
        _ = try put("updates/installer.jsonl", #"{"schema":"agentbar-install/1","stage":"total","state":"done","result":"same"}"#)
        _ = try put("New.app/Contents/Resources/install/deploy.sh", """
        [[ $1 = "$0:h:h:h:h" && $2 = auto && $3 = --json && $4 = --was && $5 = "$1:h/updates/was.app" ]] || exit 1
        print -r -- '{"schema":"agentbar-install/1","stage":"check","state":"failed","reason":"busy"}'
        print -r -- '{"schema":"agentbar-install/1","stage":"total","state":"failed","result":"unchanged"}'
        """)
        let end = await local.run(app, withWas: true) { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(end == InstallerEnd(result: .waiting, reason: .busy))
        local.forget()
        #expect(local.was == nil && FileManager.default.fileExists(atPath: kept.path) == false)
    }
}
