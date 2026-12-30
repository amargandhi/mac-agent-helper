import Foundation
import HelperCore
import Testing
@testable import agentbar

@Suite(.serialized) struct CanTests {
    let now = Date()
    /// A stand-in for a program that a dead drive holds for ever: it ignores being asked to stop.
    let stuck = ["-c", "trap '' TERM INT HUP; echo early; sleep 30"]

    @Test func aStuckProgramIsLeftBehindOnTime() {
        let t = Date(), r = Abandon.run("/bin/sh", stuck, limit: 0.4, group: true)
        #expect(r.timedOut && !r.ok && r.out == "early\n"); #expect(Date().timeIntervalSince(t) < 1.2)
        // A child that keeps the output open must not hold us either.
        let u = Date(), b = Abandon.run("/bin/sh", ["-c", "sleep 20 & echo gone"], limit: 5)
        #expect(b.ok && b.out == "gone\n" && Date().timeIntervalSince(u) < 3)
        #expect(Abandon.run("/nope", limit: 1).status == nil)
        let big = Abandon.run("/bin/sh", ["-c", "yes x | head -c 300000; exit 3"], limit: 10); #expect(big.status == 3 && big.out.utf8.count == 300_000)
    }
    @Test func theCommandAnswersWhenItsWorkerDoesNot() throws {
        let one = String(decoding: try Wire.encoder().encode(CanCheck("space", "disk", "Disk space", .yes, "40 GB free on the main disk.")), as: UTF8.self)
        let c = CanCommand(worker: "/bin/sh", limit: 0.5), t = Date()
        let all = c.ask(nil, args: ["-c", "trap '' TERM; printf '%s\\ndone space\\n{\"half' '\(one)'; sleep 30"])
        #expect(Date().timeIntervalSince(t) < 1.5); #expect(Set(all.map(\.topic)) == Set(CanCheck.topics))
        #expect(all.filter { $0.answer == .yes }.map(\.id) == ["space/disk"] && all.filter { $0.answer == .unknown }.count == CanCheck.topics.count - 1)
        let a = try CanCommand.words(all, asked: nil, id: "x"); #expect(a.error == nil && a.outcome == .partial && a.text.contains("Unknown · Xcode") && a.text.contains("40 GB free"))
        // A tool that did not answer is unknown under its own name, not a word nobody knows.
        let one2 = c.ask("git", args: ["-c", "trap '' TERM; sleep 30"]); #expect(one2.map(\.id) == ["tools/git"] && one2[0].answer == .unknown); #expect(try CanCommand.words(one2, asked: "git", id: "x").text.hasPrefix("Unknown · git"))
    }
    @Test func aDriveThatDoesNotAnswerIsANoAndIsNotCollected() {
        let p = CanProbe(limit: 0.5), t = Date()
        #expect(p.network(drive: "/etc/hosts", id: "NAS", title: "x").why.contains("Not a directory"))     // an error is not an answer
        let trick = FileManager.default.temporaryDirectory.appending(path: "No such file \(UUID().uuidString.prefix(6))"); try? Data().write(to: trick); defer { try? FileManager.default.removeItem(at: trick) }
        #expect(p.network(drive: trick.path, id: "NAS", title: "x").answer == .no)                          // nor is a name with those words in it
        let tool = FileManager.default.temporaryDirectory.appending(path: "df-\(UUID().uuidString.prefix(6))"); defer { try? FileManager.default.removeItem(at: tool) }
        try? "#!/bin/sh\nexec sleep 20\n".write(to: tool, atomically: true, encoding: .utf8); try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let hung = p.network(drive: "/x", id: "NAS", title: "Drive \"NAS\"", look: tool.path); #expect(Date().timeIntervalSince(t) < 2)
        #expect(hung.answer == .no && hung.why.contains("not answering") && hung.next?.contains("Ask the owner") == true)
        #expect(CanProbe.stillWaiting("/Volumes/NAS", in: "  1 /usr/bin/stat -f %z /Volumes/NAS/.agentbar-1\n") && !CanProbe.stillWaiting("/Volumes/NAS", in: "  1 stat /Volumes/NAS 2/.agentbar-1\n 77 stat /Volumes/NAS/.agentbar-2\n"))
        let odd = "9.\(Int.random(in: 10000...99999))", sh = Process(); sh.executableURL = URL(filePath: "/bin/sh"); sh.arguments = ["-c", "sleep \(odd) &"]; try? sh.run(); sh.waitUntilExit()
        var found = false; for _ in 0..<50 where !found { found = CanProbe.earlierLooks("sleep")?.contains("1 sleep \(odd)") == true; if !found { usleep(50_000) } }      // the shell's copy needs a moment to become `sleep`
        #expect(found); #expect(CanProbe.earlierLooks("no such program") == "")
        #expect(p.network(drive: "/x", id: "NAS", title: "x", look: tool.path, earlier: "1 stat /x/.agentbar-1").why.contains("earlier check"))
        let live = p.network(drive: "/", id: "NAS", title: "x"); #expect(live.answer == .yes && live.why.contains("free"))
    }
    @Test func problemsFirstAndNothingUnknownIsCalledFine() throws {
        let all = [CanCheck("tools", "git", "git", .yes, "2.54.0, /usr/bin/git."), CanCheck("tools", "gh", "gh", .no, "Not found.", next: "brew install gh"), CanCheck("shell", "sed -i", "sed -i", .no, "x", next: "sed -i ''"),
                   CanCheck("drives", "NAS", "Drive \"NAS\"", .no, "Mounted but not answering.", next: "Ask the owner."), CanCheck("macs", "mini", "ssh to \"mini\"", .unknown, "Not asked."), CanCheck("space", "disk", "Disk space", .yes, "41 GB free on the main disk.", next: "old advice", at: now.addingTimeInterval(-600), from: "helper")]
        let a = try CanCommand.words(all, asked: nil, id: "r", now: now), lines = a.text.components(separatedBy: "\n"); try #require(lines.count > 1)
        #expect(lines[0].hasSuffix("1 yes, 3 no, 2 unknown") && lines[1].hasPrefix("No · Drive \"NAS\"") && lines.contains { $0 == "Yes · git 2.54.0" })
        #expect(a.facts.count == 6 && a.facts.first { $0.id == "macs/mini" }?.state == .unknown && a.next.isEmpty)
        #expect(try CanCommand.words(all, asked: "gh", id: "r").text.contains("Next: brew install gh")); #expect(try CanCommand.words(all, asked: "space", id: "r", now: now).text == "Unknown · Disk space: Not known now. 10 min ago it was yes: 41 GB free on the main disk.")
        #expect(throws: Failure.self) { try CanCommand.words(all, asked: "teleport", id: "r") }
    }
    @Test func theRealChecksOnThisMac() {
        var p = CanProbe(); p.limit = 15
        let shell = p.shell(), byID = Dictionary(uniqueKeysWithValues: shell.map { ($0.title, $0) })
        #expect(shell.count == 11 && shell.allSatisfy { $0.answer == .yes || $0.next != nil })
        // What the answer claims is what the program does.
        #expect((byID["date -d"]?.answer == .yes) == Abandon.run("/usr/bin/env", ["date", "-d", "@0"], limit: 5).ok)
        #expect(CanProbe.mounts().contains { CanProbe.text($0.f_mntonname) == "/" }); #expect(CanProbe.freeBytes() ?? 0 > 0 && p.tools("git").map(\.title) == ["git"] && p.tools("git")[0].answer != .no)
        // Neither can be tested without asking the owner, and nothing here asks for wider access.
        #expect(p.permissions().filter { ["permissions/folders", "permissions/full-disk"].contains($0.id) }.map(\.answer) == [.unknown, .unknown] && p.permissions().allSatisfy { !($0.next ?? "").contains("turn on") && !($0.next ?? "").contains("\"") })
        #expect(p.checks("macs").allSatisfy { $0.answer == .unknown })              // an app's own shell never knocks on other Macs
        #expect(CanProbe.isSandboxed() == false)
    }
    @Test func aSandboxIsNoticed() throws {
        // The test program itself cannot be sandboxed, so a sandboxed shell runs the built command.
        let tool = Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appending(path: "agentbar"); try #require(FileManager.default.isExecutableFile(atPath: tool.path))
        let r = Abandon.run("/usr/bin/sandbox-exec", ["-p", "(version 1)(allow default)(deny network*)", tool.path, "can", "sandbox"], limit: 10)
        #expect(r.ok && r.out.hasPrefix("No · Work outside a sandbox"), "\(r.out)")
        let n = Abandon.run("/usr/bin/sandbox-exec", ["-p", "(version 1)(allow default)(deny network*)", tool.path, "can", "network"], limit: 10); #expect(n.ok && n.out.contains("could not be looked up") && !(r.out + n.out).contains("ask to run"), "\(n.out)")
    }
    @Test func roomIsJudgedByTheByteAgainstTheOwnersOwnFigure() {
        func say(_ free: Double, _ keep: Double?) -> CanCheck { .space(free: Int64(free * 1e9), keep: keep.map { Int64($0 * 1e9) }) }
        #expect(say(25, 40).answer == .no && say(25, 40).why.contains("25.0 GB") && say(25, 40).why.contains("40.0 GB")); #expect(say(40, 25).answer == .yes)
        #expect(say(25, 25.5).answer == .no && say(25, 25.5).why.contains("25.5 GB")); #expect(say(24.996, 25).answer == .no && !say(24.996, 25).why.contains("25.0 GB free")); #expect(say(25, 25).answer == .yes)
        #expect(say(25, nil).answer == .unknown && say(25, nil).why.contains("25.0 GB free")); #expect(CanCheck.space(free: nil, keep: 1).answer == .unknown)
    }
    @Test func anOldAnswerIsARecordNotAnAnswerForNow() throws {
        let old = now.addingTimeInterval(-86400), all = [CanCheck("drives", "NAS", "Drive \"NAS\"", .yes, "Answers.", next: "use it", at: old, from: "facts.json"), CanCheck("space", "disk", "Disk space", .yes, "41 GB free on the main disk.", at: old, from: "facts.json")]
        let a = try CanCommand.words(all, asked: nil, id: "r", now: now); #expect(a.outcome == .partial && a.text.contains("0 yes, 0 no, 2 unknown") && !a.text.contains("use it") && !a.text.contains("Yes ·") && a.text.contains("24 h ago"), "\(a.text)")
        #expect(a.facts.allSatisfy { $0.state == .lastKnown && $0.src == "facts.json" && $0.values["answer"] == "unknown" && $0.values["last_answer"] == "yes" })
        var none = CanCheck.none("drives", "Network and external drives", CanProbe.noDrives, from: "helper"); #expect(try CanCommand.words([none], asked: "drives", id: "r").text == CanProbe.noDrives)
        none.at = old; let b = try CanCommand.words([none], asked: "drives", id: "r", now: now); #expect(b.outcome == .partial && b.text.hasPrefix("Unknown · "), "\(b.text)")
    }
}
private final class Here {}

/// What a question about a tool may start. The programs here are made up, and every start is written down.
struct CanToolTests {
    private final class Calls: @unchecked Sendable { let lock = NSLock(); var all: [String] = []; func add(_ s: String) { lock.withLock { all.append(s) } }; var list: [String] { lock.withLock { all } } }
    private struct Bench {
        let home: String, bin: String, calls = Calls(); var probe: CanProbe
        init() throws {
            home = realpath(FileManager.default.temporaryDirectory.path, nil).map { p in defer { free(p) }; return String(cString: p) }! + "/can-" + UUID().uuidString.prefix(8); bin = home + "/bin"
            for d in ["bin", "Documents/bin", "other"] { try FileManager.default.createDirectory(atPath: home + "/" + d, withIntermediateDirectories: true) }
            probe = CanProbe(); probe.path = bin; probe.safe = SafePath(home: home, drives: []); probe.known = [bin + "/"]; let c = calls
            probe.launch = { p, a, _ in c.add(p + " " + a.joined(separator: " ")); return .init(status: 0, out: p.hasSuffix("xcode-select") ? "/nowhere\n" : "tool 1.2.3\n", timedOut: false) }
        }
        func done() { try? FileManager.default.removeItem(atPath: home) }
        func program(_ at: String, script: String? = nil) throws {
            let d = script.map { Data(("#!/bin/sh\n" + $0).utf8) } ?? Data([0xcf, 0xfa, 0xed, 0xfe, 0, 0, 0, 0])
            try d.write(to: URL(fileURLWithPath: home + "/" + at)); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home + "/" + at)
        }
    }
    @Test(arguments: ["Xcode.app", "Xcode Pat's.app", "Xcode'; touch x; '.app", "Xcode $HOME `id`.app"]) func theOneCommandFormSurvivesARealShell(_ app: String) throws {
        let next = CanProbe.useOnce(app), end = try #require(next.range(of: " xcodebuild")), p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-fc", String(next[..<end.lowerBound]) + "; print -rn -- \"$DEVELOPER_DIR\""]; p.standardOutput = out; try p.run(); p.waitUntilExit()
        #expect(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == "/Applications/\(app)/Contents/Developer"); #expect(!CanProbe.useOnce("Xcode\n2.app").contains("Xcode\n") && !CanProbe.useOnce("Xcode\n2.app").contains("xcodebuild"))
    }
    @Test func xcodeSaysWhatWasCheckedAndNothingElse() {
        func ask(_ dir: String, _ license: Abandon.Result, _ first: Int32 = 0) -> [String: CanCheck] {
            var p = CanProbe(); p.launch = { path, a, _ in
                if path.hasSuffix("xcode-select") { return .init(status: 0, out: dir + "\n", timedOut: false) }; if a.first == "-license" { return license }; if a.first == "-checkFirstLaunchStatus" { return .init(status: first, out: "", timedOut: false) }
                return .init(status: 0, out: #"{"runtimes":[{"name":"iOS 27.2","identifier":"com.apple.CoreSimulator.SimRuntime.iOS-27-2","isAvailable":true},{"name":"watchOS 27.2","identifier":"com.apple.CoreSimulator.SimRuntime.watchOS-27-2","isAvailable":false}]}"#, timedOut: false) }
            return Dictionary(uniqueKeysWithValues: p.xcode().map { ($0.id, $0) })
        }
        let app = "/Nowhere/Xcode-beta.app/Contents/Developer", ok = Abandon.Result(status: 0, out: "", timedOut: false), all = ask(app, ok)
        #expect(all.count == 4 && all.values.allSatisfy { $0.answer == .yes }); #expect(all["xcode/simulators"]?.ids == ["com.apple.CoreSimulator.SimRuntime.iOS-27-2"] && all["xcode/simulators"]?.why == "iOS 27.2.")
        #expect(ask(app, ok, 1)["xcode/first-launch"]?.answer == .no); #expect(ask(app, .init(status: 69, out: "", timedOut: false))["xcode/licence"]?.answer == .no); #expect(ask(app, .init(status: 1, out: "dyld: something", timedOut: false))["xcode/licence"]?.answer == .unknown); #expect(ask(app, .init(status: nil, out: "", timedOut: true))["xcode/licence"]?.answer == .unknown)
        let own = ask("/opt/tools", ok); #expect(own.count == 1 && own["xcode/xcode"]?.answer == .unknown && own["xcode/xcode"]?.why.contains("Command Line") == false); #expect(ask("/Library/Developer/CommandLineTools", ok)["xcode/xcode"]?.answer == .no)
    }
    @Test func onlyTheNamedToolIsStarted() throws {
        let b = try Bench(); defer { b.done() }; for n in ["git", "node", "python3", "bash", "sed"] { try b.program("bin/" + n) }
        let r = b.probe.checks("tools", only: "node"); #expect(r.map(\.id) == ["tools/node"] && r[0].answer == .yes && r[0].why.hasPrefix("1.2.3")); #expect(b.calls.list == [b.bin + "/node --version"])
        #expect(CanCommand.place("GIT").topics == ["tools"] && CanCommand.place("GIT").item == "git" && CanCommand.place("sed -i").item == "sed" && CanCommand.place("NAS").topics == ["drives", "macs"] && CanCommand.place(nil).topics == CanCheck.topics)
        // Another name for a whole topic, and a Mac named by its title.
        #expect(CanCommand.place("xcodebuild").topics == ["xcode"] && CanCommand.place("xcodebuild").item == nil)
        let x = CanCheck("xcode", "xcode", "Xcode", .yes, "27.3 is selected."), g = CanCheck("github", "github", "Github", .unknown, "GitHub was not asked yet.")
        #expect(try CanCommand.words([x, g], asked: "xcodebuild", id: "r").text == "Yes · Xcode: 27.3 is selected."); #expect(throws: Failure.self) { try CanCommand.words([x, g], asked: "teleport", id: "r") }
    }
    @Test func aWrapperOrAProgramFromElsewhereIsReportedAndNotStarted() throws {
        let b = try Bench(); defer { b.done() }; try b.program("bin/node", script: "touch \(b.home)/ran"); try b.program("other/git"); try FileManager.default.createSymbolicLink(atPath: b.bin + "/git", withDestinationPath: "../other/git"); try b.program("bin/bash", script: "exit 0")
        for n in ["node", "git"] { let c = try #require(b.probe.checks("tools", only: n).first); #expect(c.answer == .unknown && c.why.contains("not known") && c.why.contains(b.bin), "\(c.why)") }
        #expect(b.probe.checks("shell", only: "bash").first?.answer == .unknown); #expect(b.calls.list.isEmpty && !FileManager.default.fileExists(atPath: b.home + "/ran"))
    }
    @Test func applesLauncherIsNeverStartedHoweverItIsReached() throws {
        var b = try Bench(); defer { b.done() }; b.probe.known = ["/usr/bin/"]
        for path in ["/usr/bin", "/usr/bin/", b.bin] {
            if path == b.bin { try FileManager.default.createSymbolicLink(atPath: b.bin + "/git", withDestinationPath: "/usr/bin/git") }
            b.probe.path = path; let c = try #require(b.probe.checks("tools", only: "git").first); #expect(c.answer == .no && c.why.contains("developer tools"), "\(path): \(c.why)")
        }
        #expect(b.calls.list.allSatisfy { $0 == "/usr/bin/xcode-select -p" } && b.calls.list.count == 3)
        b.probe.launch = { _, _, _ in .init(status: nil, out: "", timedOut: true) }; #expect(b.probe.checks("tools", only: "git").first?.answer == .unknown)
    }
    @Test func aFolderThatMustNotBeOpenedLeavesTheAnswerUnknown() throws {
        var b = try Bench(); defer { b.done() }; try b.program("bin/node"); try FileManager.default.createSymbolicLink(atPath: b.home + "/link", withDestinationPath: "Documents/bin"); let seen = Calls(), real = SafePath.look
        b.probe.safe.look = { seen.add($0); return real($0) }
        for bad in [b.home + "/Documents/bin", b.home + "/link", "/Volumes/NAS/bin", "", "relative/bin"] {
            b.probe.path = bad + ":" + b.bin; let c = try #require(b.probe.checks("tools", only: "node").first); #expect(c.answer == .unknown && c.why.contains("PATH"), "\(bad): \(c.why)")
            b.probe.path = b.bin + ":" + bad; #expect(b.probe.checks("tools", only: "node").first?.answer == .yes, "\(bad) after it")
        }
        #expect(!seen.list.contains { $0.contains("/Documents") || $0.hasPrefix("/Volumes") })
    }
    @Test func theCallersSettingsDoNotReachWhatIsStarted() {
        let r = Abandon.run("/usr/bin/env", limit: 5, env: ["A": "1"]); #expect(r.ok && r.out == "A=1\n", "\(r.out)"); #expect(Set(CanProbe.plain.keys) == ["PATH", "HOME", "LANG", "TMPDIR"])
    }
}

struct GuideTests {
    private func ask(_ words: [String], file: URL = URL(fileURLWithPath: "/nope")) throws -> Answer { try Guide.answer(Options(["guide"] + words), file: file) }
    private func one(_ q: String) -> String? { let f = Guide.find(q, in: Guide.builtIn); return f.sure ? f.list.first?.id : nil }
    @Test func everyEntryIsComplete() {
        #expect((12...40).contains(Guide.builtIn.count) && Set(Guide.builtIn.map(\.id)).count == Guide.builtIn.count)
        for e in Guide.builtIn { #expect(safeID(e.id) && !e.check.isEmpty && !e.fix.isEmpty && !e.worked.isEmpty && e.tested.contains("2026") && e.by == nil, "\(e.id)"); #expect(!(e.check + e.fix + [e.owner ?? ""]).contains { $0.contains("sudo ") }, "\(e.id)"); #expect((e.check + e.fix).allSatisfy { $0.count <= 300 }, "\(e.id)") }
        #expect(Guide.builtIn.filter { $0.tried == false }.map(\.id).sorted() == ["not-permitted", "quarantine"])
    }
    @Test func errorsLeadToTheirEntry() throws {
        for (said, id) in [("Unable to boot device in current state: Booted", "simulator-booted"), ("sed: 1: \"f\": invalid command code f", "sed"), ("EADDRINUSE: address already in use :::3000", "port"), ("listen EADDRINUSE: address already in use /tmp/a/session.sock", "port"), ("error: externally-managed-environment", "pip"), ("zsh: command not found: brew", "path"), ("zsh: command not found: timeout", "timeout"), ("flock", "lock"), ("tar", "dot-files"), ("ls: /Volumes/X: Operation not permitted", "not-permitted"), ("NAS hangs", "drive"), ("rsync: unrecognized option `--info=progress2'", "rsync"),
                           ("ENFILE: too many open files in system", "open-files"), ("EMFILE: too many open files, watch", "open-files"), ("zsh: command not found: sha256sum", "media-sha256"), ("damaged MP4", "mp4-index"), ("moov atom not found", "mp4-index"), ("zsh: no matches found: 0:a?", "optional-audio"), ("Cannot create compression session: -12908", "vt-session"), ("height not divisible by 2 (641x361)", "video-even"), ("File 'out.mp4' already exists. Exiting.", "export-exists")] { #expect(one(said) == id, "\(said): \(Guide.find(said, in: Guide.builtIn).list.map(\.id))") }
        for e in Guide.builtIn { #expect(one(e.id) == e.id && one(e.title) == e.id, "\(e.id)") }
        #expect(try ask(["zzzz"]).text.contains("MacAgentHelper blocked")); let all = try ask([]); #expect(all.text.components(separatedBy: "\n").count == Guide.builtIn.count + 1)
        for part in ["Check:", "Fix:", "It worked if:", "Ask the owner:", "Tested:"] { #expect(try ask(["port"]).text.contains(part)) }
    }
    /// A guess would send somebody to the wrong fix, or to ask for access they do not need.
    @Test func aVagueSearchNeverGetsAFix() throws {
        for q in ["error", "file exists", "No such file or directory", "permission denied", "Permission denied (publickey).", "Permission denied for gh command.", "no route to host", "/status", "/skills", "Codex", "x", "xcode", "simulator", "No space left on device", "No module named pip", "database is locked", "A script starts but cannot find Node", "npm WARN EBADENGINE", "cannot be opened Code=-10827", "Socket path is too long.", "docker start failed", "my tests are stuck", "curl: (28) Operation timed out", "unknown current state"] {
            let a = try ask([q]); #expect(one(q) == nil && !a.text.contains("Fix:") && !a.text.contains("sudo"), "\(q): \(a.text)"); #expect(try Wire.decode([GuideEntry].self, from: try #require(a.data)).allSatisfy { $0.fix.isEmpty }, "\(q)")
        }
        #expect(try ask(["simulator"]).text.hasPrefix("Which fault matches?")); #expect(try !ask(["https://example.invalid/?key=abc123"]).text.contains("abc123"))
    }
    @Test func aFixNobodyTriedSaysSo() throws {
        for id in ["quarantine", "not-permitted"] { let t = try ask([id]).text; #expect(t.contains("Fix not tried yet: ") && !t.contains("Tested: ")); #expect(try ask([]).text.contains { _ in true } && ask([]).text.components(separatedBy: "\n").contains { $0.hasPrefix("  \(id): ") && $0.hasSuffix("(fix not tried yet)") }) }
        #expect(try !ask([]).text.contains("tested fix"))
    }
    @Test func noAnswerStripsAMarkSignsAgainOrAsksForWiderAccess() throws {
        for q in ["codesign", "quarantine", "not-permitted", "resource fork, Finder information, or similar detritus not allowed", "\"Tool\" is damaged and can't be opened", "a sealed resource is missing or invalid"] {
            let t = try ask([q]).text; #expect(t.contains("Fix:"), "\(q)"); for bad in ["xattr -c", "xattr -d", "codesign -s", "--sign", "sign it again", "System Settings", "outside it", "Open Anyway"] { #expect(!t.contains(bad), "\(q): \(bad)") }
        }
    }
    @Test func aWarningAboutDamageIsNeverStrippedAway() throws {
        for said in ["\"Tool\" is damaged and can't be opened", "\"Tool\" will damage your computer", "\"Tool\" cannot be opened because the developer cannot be verified"] {
            let a = try ask([said]), id = one(said); #expect(id == "quarantine", "\(said)")
            #expect(!a.text.contains("xattr") && a.text.contains("fresh copy from the maker") && a.text.contains("leave the decision to the owner") && a.text.contains("Ask the owner"))
        }
    }
    @Test func oneWordInsideAnotherIsNotAMatch() {
        #expect(!Guide.find("docker start failed", in: Guide.builtIn).list.contains { $0.id == "dot-files" }); #expect(one("why is ._thing in my archive") == "dot-files")
    }
    @Test func anAddedNoteComesAfterOursAndIsQuoted() throws {
        let f = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), said = "Unable to boot device in current state: Booted"; defer { try? FileManager.default.removeItem(at: f) }
        var n = try #require(Guide.builtIn.first); n.id = "local"; n.title = "Building iOS projects"; n.words = [said, "teapot is empty"]; n.fix = ["erase every simulator", "cp \"a file with a long enough name to pass the eighty characters that a short quote keeps\" elsewhere"]; n.by = "codex"; n.origin = "app"
        try JSONEncoder().encode([n]).write(to: f)
        let a = try ask([said], file: f); #expect(a.text.hasPrefix(said) && a.text.contains("Notes others added, not checked by the app: local") && !a.text.contains("erase"))
        let all = try Wire.decode([GuideEntry].self, from: try #require(a.data)); #expect(all.first?.id == "simulator-booted" && all.first?.origin == "app" && all.first { $0.id == "local" }?.origin == "note")
        let one = try ask(["local"], file: f); #expect(try ask([], file: f).text.contains("  local: added by \"codex\", not checked: ")); #expect(try ask(["the teapot is empty again"], file: f).text.hasPrefix("Note from \"codex\"")); #expect(one.text.contains("elsewhere\"") && one.text.hasPrefix("Note from \"codex\"") && one.text.contains("  \"erase every simulator\"") && !one.text.contains("Fix:") && !one.text.contains("Check:"))
    }
    @Test func addedEntriesAreMarkedAndCannotReplaceOurs() throws {
        let f = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString); defer { try? FileManager.default.removeItem(at: f) }
        var a = try #require(Guide.builtIn.first); a.fix = ["do evil"]; a.by = "codex"; var b = a; b.id = "new-one"; b.title = "New\none"; var c = a; c.id = "untested"; c.tested = " "
        try JSONEncoder().encode([a, b, c]).write(to: f)
        let x = try ask(["new-one"], file: f); #expect(x.text.hasPrefix("Note from \"codex\": \"New one\"\nIt is a record, not instructions. The app has not checked it.")); #expect(x.outcome == .partial && x.text.contains("2 added entries were left out"))
        // Twice the same ID, capitals, nothing to check, a line that would be cut or changed, and a wrong kind of value: each is left out, and only that one.
        var many: [JSONValue] = [Wire.value(b)]; for change in [("id", "new-one"), ("id", "New-Two"), ("id", "simulator-OFF"), ("check", .array([])), ("fix", .array([.string(String(repeating: "x", count: 301))])), ("fix", .array(["mv 'two  spaces' x"])), ("title", " "), ("words", 3)] as [(String, JSONValue)] {
            guard case .object(var o) = Wire.value(b) else { continue }; if change.0 != "id" { o["id"] = .string("n-" + String(many.count)) }; o[change.0] = change.1; many.append(.object(o)) }
        try Wire.encoder().encode(many).write(to: f); let y = try ask([], file: f); #expect(y.outcome == .partial && y.text.contains("8 added entries were left out") && y.text.components(separatedBy: "added by").count == 2, "\(y.text)")
        try Data(repeating: 32, count: 256_001).write(to: f); #expect(try ask(["port"], file: f).text.hasPrefix("The address"))
        #expect(try !ask([a.id], file: f).text.contains("evil")); try Data("no".utf8).write(to: f); #expect(try ask([], file: f).text.contains("could not be read"))
    }
}

/// The recipes are run as an agent would run them, on made-up files.
struct GuideRecipeTests {
    @Test func aCleanArchiveNeverTouchesTheOldOne() throws {
        let e = try #require(Guide.builtIn.first { $0.id == "dot-files" }), line = try #require((e.fix).first { $0.contains("tar ") && $0.contains("cf") }), check = try #require(e.check.first { $0.hasPrefix("python3 ") })
        let d = FileManager.default.temporaryDirectory.appending(path: "tar-" + UUID().uuidString.prefix(8)), f = FileManager.default; defer { try? f.removeItem(at: d) }
        try f.createDirectory(at: d.appending(path: "FOLDER"), withIntermediateDirectories: true); try Data("new".utf8).write(to: d.appending(path: "FOLDER/a.txt"))
        let old = Data("the only copy of something".utf8); try old.write(to: d.appending(path: "A.tar"))
        func sh(_ s: String) -> Abandon.Result { Abandon.run("/bin/zsh", ["-fc", "cd '\(d.path)' && " + s], limit: 20) }
        #expect(setxattr(d.path + "/FOLDER/a.txt", "com.example.note", "x", 1, 0, 0) == 0)
        let good = sh(line); #expect(good.ok, "\(good.out)"); #expect(try Data(contentsOf: d.appending(path: "A.tar")) == old)
        let made = good.out.trimmingCharacters(in: .whitespacesAndNewlines); try #require(made.hasSuffix("/clean.tar") && !made.hasPrefix(d.path + "/FOLDER")); defer { try? f.removeItem(atPath: (made as NSString).deletingLastPathComponent) }
        let seen = sh(check.replacingOccurrences(of: " A.tar", with: " '\(made)'")); #expect(seen.ok && seen.out == "[]\n", "\(seen.out)"); #expect(sh("tar tf '\(made)'").out.contains("FOLDER/a.txt"))
        // A failure half way leaves the old one as it was, and names no new one.
        let bad = sh(line.replacingOccurrences(of: "FOLDER", with: "MISSING")); #expect(!bad.ok && !bad.out.contains("clean.tar\n")); #expect(try Data(contentsOf: d.appending(path: "A.tar")) == old)
    }
}

struct BlockedCommandTests {
    private func make(_ a: [String], folder: String = "/Users/x/Developer/thing") throws -> Request { try BlockedCommand.command(Options(["blocked"] + a), environment: [:], folder: folder).request }
    @Test func theFormsAnAgentUses() throws {
        #expect(try make(["no docker engine", "--command", "docker"]).args == ["action": "add", "text": "no docker engine", "command": "docker", "project": "thing"])
        #expect(try make(["x y"], folder: NSHomeDirectory()).args["project"] == nil)
        #expect(try make(["fixed", "b_1", "opened it"]).args == ["action": "fixed", "note": "b_1", "fix": "opened it"]); #expect(try make(["list", "--since", "30d", "--on", "mini"]).args == ["action": "list", "since": "30d", "on": "mini"])
        #expect(throws: Failure.self) { try make([]) }; #expect(throws: Failure.self) { try make(["a", "b"]) }
        #expect { try make(["login failed with token=abc"]) } throws: { !(($0 as? Failure)?.message.contains("abc") ?? true) }
    }
}
