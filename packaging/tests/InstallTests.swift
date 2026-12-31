import Foundation
import Testing

/// What an install reports, and what it leaves alone. The stages are in docs/CONTRACT.md under "Installing".
struct InstallTests {
    private struct Line: Decodable { var schema: String, mac: String, stage: String, state: String, ms: Int, text: String, error: String?, fix: String?, reason: String?, result: String?, from: String?, to: String? }
    private let files = FileManager.default, ask = "--json snapshot me"
    private let here = ["check", "copy", "stop", "switch", "start"]

    /// Runs it with --json. Standard output has to be nothing but whole lines of ours.
    private func run(_ mac: Mac, _ script: String, _ args: [String], env: [String: String] = [:]) throws -> (code: Int32?, lines: [Line]) {
        let log = mac.home.appending(path: "said"), p = Process()
        files.createFile(atPath: log.path, contents: nil)
        p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-f", mac.project.appending(path: script).path] + args + ["--json"]
        p.environment = ["HOME": mac.home.path, "TEST_ROOT": mac.home.deletingLastPathComponent().path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"].merging(env) { $1 }
        p.standardOutput = try FileHandle(forWritingTo: log); p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        let text = try String(contentsOf: log, encoding: .utf8), lines = try text.split(separator: "\n").map { try JSONDecoder().decode(Line.self, from: Data($0.utf8)) }
        #expect(lines.allSatisfy { $0.schema == "agentbar-install/1" && $0.ms >= 0 }, "\(text)")
        if p.terminationReason == .exit {
            #expect(lines.filter { $0.stage == "total" }.count == 1 && lines.last?.stage == "total" && lines.last?.result != nil, "\(text)")
            #expect((p.terminationStatus == 0) == (lines.last?.state == "done" && !lines.contains { $0.state == "failed" }), "\(p.terminationStatus) \(text)")
            #expect(lines.filter { $0.state == "failed" && $0.stage != "total" }.allSatisfy { !($0.error ?? "").isEmpty && !($0.fix ?? "").isEmpty && $0.reason != nil }, "\(text)")
        }
        return (p.terminationReason == .exit ? p.terminationStatus : nil, lines)
    }
    private func deploy(_ mac: Mac, _ app: URL, _ open: String = "auto", env: [String: String] = [:], more: [String] = []) throws -> (code: Int32?, lines: [Line]) {
        try run(mac, "packaging/deploy.sh", [app.path, open] + more, env: env)
    }
    private func node(_ url: URL) throws -> Int { try #require(files.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int) }

    @Test func eachStageIsReportedOnceAndTimed() throws {
        let mac = try Mac(), new = try mac.info(Mac.newApp, "CFBundleVersion")
        let first = try deploy(mac, Mac.oldApp())
        #expect(first.code == 0 && first.lines.map(\.stage) == here + ["open", "total"])
        #expect(first.lines.last?.result == "installed" && first.lines.last?.from == nil && first.lines.last?.to == "202602010000")
        #expect(first.lines.dropLast().map(\.ms).reduce(0, +) <= first.lines.last!.ms)
        #expect(try mac.events().last == "open setup")

        let update = try deploy(mac, Mac.newApp)       // the menu was closed, so it stays closed
        #expect(update.code == 0 && update.lines.map(\.stage) == here + ["total"])
        #expect(update.lines.last?.result == "updated" && update.lines.last?.from == "202602010000" && update.lines.last?.to == new)
        #expect(try mac.events().last == ask)
        #expect(try mac.settled() == Mac.newName)
    }

    @Test func theSameHealthyBuildRestartsNothing() throws {
        let mac = try Mac()
        try mac.deploy(Mac.newApp)
        let app = try node(mac.app()), job = try node(mac.job), before = try mac.events()
        for source in [Mac.newApp, mac.app()] {
            let again = try deploy(mac, source)
            #expect(again.code == 0 && again.lines.map(\.stage) == ["check", "total"] && again.lines.last?.result == "same")
        }
        #expect(try mac.events() == before + [ask, ask])
        #expect(try node(mac.app()) == app && node(mac.job) == job && !files.fileExists(atPath: mac.previous.path))
        #expect(try deploy(mac, Mac.newApp, "yes").lines.map(\.stage) == ["check", "open", "total"])
        #expect(try mac.events().last == "open")
    }

    /// The folder of the app has two paths, and the menu was opened by the other one.
    @Test func aMenuOpenedByAnotherPathIsSeen() throws {
        let mac = try Mac(); try mac.deploy(Mac.newApp)
        let other = mac.home.deletingLastPathComponent().appending(path: "other-" + UUID().uuidString); try files.createSymbolicLink(at: other, withDestinationURL: mac.home); defer { try? files.removeItem(at: other) }
        let menu = try mac.openMenu(other.appending(path: "Applications/" + mac.app().lastPathComponent)); defer { if menu.isRunning { menu.terminate() } }
        Thread.sleep(forTimeInterval: 0.5)
        try files.removeItem(at: mac.link)
        let fixed = try deploy(mac, mac.app(), "yes")
        #expect(fixed.code == 0 && fixed.lines.last?.result == "repaired" && fixed.lines.map(\.stage) == here + ["total"], "\(fixed.lines.map(\.stage))")
        #expect(menu.isRunning)
    }

    /// The installed app puts back its job or its link. The app itself, and an open menu, are left alone.
    @Test(arguments: ["job", "link", "named", "helper"]) func repairLeavesTheAppAlone(_ missing: String) throws {
        let mac = try Mac()
        try mac.deploy(Mac.newApp)
        let menu = try mac.openMenu(mac.app()); defer { if menu.isRunning { menu.terminate() } }
        Thread.sleep(forTimeInterval: 0.5)
        let app = try node(mac.app())
        if !["link", "named"].contains(missing) { try files.removeItem(at: mac.home.appending(path: "running")) }
        if missing == "job" { try files.removeItem(at: mac.job) } else if missing == "link" { try files.removeItem(at: mac.link) } else if missing == "named" { try files.removeItem(at: mac.named) }
        let fixed = try deploy(mac, mac.app(), "yes")
        #expect(fixed.code == 0 && fixed.lines.last?.result == "repaired" && fixed.lines.map(\.stage) == here + ["total"])
        #expect(try node(mac.app()) == app && menu.isRunning && !files.fileExists(atPath: mac.previous.path))
        #expect(try mac.settled() == Mac.newName)
    }

    @Test(arguments: 1...38) func interruptedRepair(at step: Int) throws {
        let mac = try Mac(); defer { mac.clear() }
        try mac.deploy(Mac.newApp)
        let app = try node(mac.app())
        try files.removeItem(at: mac.job); try files.removeItem(at: mac.home.appending(path: "running"))
        _ = try deploy(mac, mac.app(), "no", env: ["STOP_AT": "\(step)"])
        let again = try deploy(mac, mac.app(), "no")
        #expect(again.code == 0 && ["repaired", "same"].contains(again.lines.last?.result))
        #expect(try mac.settled() == Mac.newName && node(mac.app()) == app)
    }

    @Test func aNewerVersionStaysUnlessTold() throws {
        let mac = try Mac()
        try mac.deploy(Mac.newApp)
        let before = try mac.events()
        let older = try deploy(mac, Mac.oldApp())
        #expect(older.code == 4 && older.lines.first?.reason == "newer" && older.lines.last?.result == "unchanged")
        #expect(try mac.events() == before)
        #expect(try deploy(mac, Mac.oldApp(), more: ["--replace-newer"]).code == 0)
        #expect(try mac.settled() == Mac.oldName)
        try mac.deploy(mac.previous)      // going back to the saved copy is telling it
        try mac.deploy(mac.previous)
        #expect(try mac.settled() == Mac.oldName)
    }

    /// Made-up commits: a is older than b. Between different commits their times decide, whatever the build numbers say.
    private static let a = String(repeating: "a", count: 40), b = String(repeating: "b", count: 40)
    private static func commit(_ id: String, _ time: String) -> [String: String] { ["AgentHelperCommit": id, "AgentHelperCommitTime": time] }

    @Test func anOlderCommitBuiltLaterStays() throws {
        let mac = try Mac(); defer { mac.clear() }
        try mac.deploy(made(mac, "b", build: "202701030000", keys: Self.commit(Self.b, "1798948800")))
        let before = try mac.events()
        let older = try made(mac, "a", build: "202701040000", keys: Self.commit(Self.a, "1798862400"))
        let refused = try deploy(mac, older)
        #expect(refused.code == 4 && refused.lines.first?.reason == "newer" && refused.lines.first?.error?.hasPrefix("The installed app was built from a later commit than this one") == true && refused.lines.last?.result == "unchanged", "\(refused.lines)")
        #expect(try mac.events() == before && mac.info(mac.app(), "AgentHelperCommit") == Self.b)
        #expect(try deploy(mac, older, more: ["--replace-newer"]).code == 0 && mac.info(mac.app(), "AgentHelperCommit") == Self.a)
        // The newer commit goes on, even with a smaller number from a wrong clock, and so does the same commit with changes not yet committed.
        #expect(try deploy(mac, made(mac, "c", build: "202701020000", keys: Self.commit(Self.b, "1798948800"))).code == 0 && mac.info(mac.app(), "AgentHelperCommit") == Self.b)
        #expect(try deploy(mac, made(mac, "d", build: "202701020000", keys: Self.commit(Self.b + "-dirty", "1798948800"))).code == 0)
    }

    /// 1.0.0 has no commit in it, and a build without one meets only the build numbers, as before.
    @Test func withoutACommitTheNumbersDecide() throws {
        let mac = try Mac(); defer { mac.clear() }
        try mac.deploy(made(mac, "old", build: "202612302112"))
        #expect(try deploy(mac, made(mac, "new", build: "202612310930", keys: Self.commit(Self.b, "1798709400"))).code == 0)
        let back = try deploy(mac, made(mac, "back", build: "202612302039"))
        #expect(back.code == 4 && back.lines.first?.reason == "newer" && back.lines.first?.error?.hasPrefix("A newer version is installed") == true, "\(back.lines)")
    }

    /// Nothing is stopped for an update that cannot go ahead, or while the helper is in the middle of something.
    @Test(arguments: [["SYNCING": "1"]: "busy", ["STORES": #"[{"phase":"copying"}]"#]: "busy", ["FULL": "1"]: "space", ["SOCKET_BYTES": "20"]: "in_the_way", ["LOGIN_ITEM": "held"]: "login_items"])
    func whatStandsInTheWayIsSaidFirst(_ env: [String: String], _ reason: String) throws {
        let mac = try Mac()
        try mac.deploy(Mac.oldApp())
        let (code, lines) = try deploy(mac, Mac.newApp, env: env)
        #expect(code == 4 && lines.contains { $0.state == "failed" && $0.reason == reason } && lines.last?.result == "unchanged")
        #expect(try mac.events().allSatisfy { ["bootstrap", ask].contains($0) } && mac.events().filter { $0 == "bootstrap" }.count == 1)
        #expect(try mac.settled() == Mac.oldName)
    }

    @Test func aDownloadedCopyIsRefusedAndKeepsItsMark() throws {
        let mac = try Mac(), copy = mac.home.appending(path: "Downloads/Mac Agent Helper.app"), mark = "0081;00000000;Example;"
        try files.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: Mac.newApp, to: copy)
        #expect(try deploy(mac, copy).code == 0)
        try mac.script("tools/uninstall.sh")
        #expect(mark.withCString { setxattr(copy.path, "com.apple.quarantine", $0, strlen($0), 0, 0) } == 0)
        let (code, lines) = try deploy(mac, copy)
        #expect(code == 4 && lines.first?.reason == "signature" && !files.fileExists(atPath: mac.app().path))
        #expect(getxattr(copy.path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
    }

    // MARK: Who signed it

    /// A copy of the app with these notes in it, see `codesign` in SimulatedMac.sh.
    private func made(_ mac: Mac, _ folder: String, build: String? = nil, keys: [String: String] = [:], _ notes: [String: String] = [:]) throws -> URL {
        let copy = mac.home.appending(path: "\(folder)/Mac Agent Helper.app"), info = copy.appending(path: "Contents/Info.plist")
        try files.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: Mac.newApp, to: copy)
        for (name, text) in notes { try Data(text.utf8).write(to: copy.appending(path: "Contents/Resources/\(name)")) }
        if build != nil || !keys.isEmpty {
            var all = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: info), format: nil) as? [String: Any])
            if let build { all["CFBundleVersion"] = build }
            all.merge(keys) { $1 }
            try PropertyListSerialization.data(fromPropertyList: all, format: .xml, options: 0).write(to: info)
        }
        let sign = Process(); sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--options", "runtime", "--timestamp=none", "--sign", "-", copy.path]; sign.standardError = FileHandle.nullDevice
        try sign.run(); sign.waitUntilExit(); try #require(sign.terminationStatus == 0)
        return copy
    }
    /// A browser marks the download, and unpacking it marks every file.
    private func whole(_ app: URL) throws -> [String] { try [app.path] + files.subpathsOfDirectory(atPath: app.path).map { app.path + "/" + $0 } }
    private func mark(_ app: URL) throws { let m = "0081;00000000;Example;"; for p in try whole(app) { #expect(m.withCString { setxattr(p, "com.apple.quarantine", $0, strlen($0), 0, XATTR_NOFOLLOW) } == 0, "\(p)") } }
    private func marked(_ app: URL) throws -> Int { try whole(app).count { getxattr($0, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) > 0 } }

    /// A release that Apple checked is installed from the download. Only the installed copy loses the mark.
    @Test func aDownloadedReleaseIsInstalled() throws {
        let mac = try Mac(), copy = try made(mac, "Downloads", ["team": "TEAMONE", "released": ""]); try mark(copy)
        let (code, lines) = try deploy(mac, copy, env: ["SIGNERS": "pretend"])
        #expect(code == 0 && lines.last?.result == "installed", "\(lines)")
        #expect(try marked(copy) == whole(copy).count && marked(mac.app()) == 0)
        #expect(try mac.settled() == Mac.newName)
        // The same as an update, over a development build of the same team, and back again.
        let other = try Mac(), pretend = ["SIGNERS": "pretend"]
        #expect(try deploy(other, made(other, "a", build: "202601010000", ["team": "TEAMONE"]), env: pretend).code == 0)
        let release = try made(other, "b", build: "209901010000", ["team": "TEAMONE", "released": ""]); try mark(release)
        let held = try deploy(other, release, env: pretend.merging(["LOGIN_ITEM": "held"]) { $1 })
        #expect(held.code != 0 && held.lines.last?.result == "unchanged" && held.lines.contains { $0.reason == "login_items" }, "\(held.lines)")
        let update = try deploy(other, release, env: pretend)
        #expect(update.code == 0 && update.lines.last?.result == "updated", "\(update.lines)")
        #expect(try marked(other.app()) == 0)
        #expect(try deploy(other, other.previous, env: pretend).code == 0 && other.info(other.app(), "CFBundleVersion") == "202601010000")
    }

    /// The usual way: dragged to Applications, then opened. The app is in its place already, with the mark on every program in it.
    @Test func aReleaseDraggedToApplicationsStartsWithoutTheMark() throws {
        let mac = try Mac(), there = try made(mac, "Shared", ["team": "TEAMONE", "released": ""]); try mark(there)
        let (code, lines) = try deploy(mac, there, env: ["SIGNERS": "pretend"])
        #expect(code == 0 && lines.last?.result == "repaired" && mac.isRunning, "\(lines)"); #expect(try marked(there) == 0)
        // One that Apple has not checked keeps its mark and is not started.
        let other = try Mac(), bad = try made(other, "Shared", ["team": "TEAMONE"]); try mark(bad)
        let refused = try deploy(other, bad, env: ["SIGNERS": "pretend"])
        #expect(refused.code == 4 && refused.lines.first?.reason == "signature" && !other.isRunning, "\(refused.lines)"); #expect(try marked(bad) == whole(bad).count)
    }

    /// One marked program inside is held back like a marked app, so it counts as a download too.
    @Test func aMarkInsideCounts() throws {
        for released in [false, true] {
            let mac = try Mac(), copy = try made(mac, "Downloads", released ? ["team": "TEAMONE", "released": ""] : ["team": "TEAMONE"]), m = "0081;00000000;Example;"
            #expect(m.withCString { setxattr(copy.path + "/Contents/MacOS/agent-helperd", "com.apple.quarantine", $0, strlen($0), 0, 0) } == 0)
            let (code, lines) = try deploy(mac, copy, env: ["SIGNERS": "pretend"])
            #expect(released ? code == 0 : code == 4 && lines.first?.reason == "signature", "\(lines)"); #expect(try marked(copy) == 1)
            if released { #expect(try marked(mac.app()) == 0) }
        }
    }

    /// A program of ours that says nothing and does not listen. It is stopped, no other is, and nothing stays half done.
    @Test func aProgramThatHangsEndsAFirstInstall() throws {
        let mac = try Mac(), other = try Hanging(mac); defer { other.stop() }
        let (code, lines) = try deploy(mac, Mac.newApp, env: ["HANG": "1", "ASK_SECONDS": "2"])
        let start = lines.first { $0.stage == "start" }
        #expect(code == 5 && lines.last?.result == "restored" && start?.reason == "no_answer" && start?.error?.contains("did not answer within 2 seconds") == true && start?.fix?.contains("question from macOS") == true, "\(lines)")
        #expect(try files.contentsOfDirectory(atPath: mac.apps.path).isEmpty && !mac.isRunning)
        for left in [mac.link, mac.job, mac.previous, mac.data.appending(path: ".restart-needed")] { #expect(!files.fileExists(atPath: left.path), "\(left.path)") }
        #expect(try files.contentsOfDirectory(atPath: mac.data.path).allSatisfy { !$0.hasPrefix(".saved-copy") })
        #expect(try other.isAlone())
        #expect(try deploy(mac, Mac.newApp).lines.last?.result == "installed"); #expect(try mac.settled() == Mac.newName)
    }
    @Test func aProgramThatHangsEndsAnUpdate() throws {
        let mac = try Mac(); #expect(try deploy(mac, Mac.oldApp()).code == 0)
        let other = try Hanging(mac), starts = try mac.events().count { $0 == "bootstrap" }; defer { other.stop() }
        let (code, lines) = try deploy(mac, Mac.newApp, env: ["HANG": "/\(Mac.newName).app/", "ASK_SECONDS": "10"])      // the earlier version answers
        #expect(code == 5 && lines.last?.result == "restored" && lines.contains { $0.stage == "start" && $0.reason == "no_answer" && $0.error?.contains("within 10 seconds") == true }, "\(lines)")
        #expect(try mac.settled() == Mac.oldName && mac.info(mac.app(Mac.oldName), "CFBundleVersion") == "202602010000")
        #expect(try mac.events().count { $0 == "bootstrap" } == starts + 2 && mac.events().last == ask)       // the new one, then the earlier one, and that answered
        #expect(!files.fileExists(atPath: mac.data.appending(path: ".restart-needed").path) && !files.fileExists(atPath: mac.previous.path))
        #expect(try other.isAlone())
    }
    /// Opening the menu is the last step, and the app works without it.
    @Test func openingTheMenuCannotHoldUpAnInstall() throws {
        let mac = try Mac(), (code, lines) = try deploy(mac, Mac.newApp, env: ["HANG_OPEN": "1", "ASK_SECONDS": "10"])
        #expect(code == 5 && lines.last?.result == "installed" && lines.contains { $0.stage == "open" && $0.state == "failed" }, "\(lines)"); #expect(try mac.settled() == Mac.newName)
    }

    /// launchctl does its work and never comes back, or never starts to. The install ends by itself, and one of the two versions runs.
    @Test(arguments: [("bootout", "updated"), ("bootstrap", "restored")]) func macOSThatNeverComesBackEndsNoWhereInBetween(_ word: String, _ result: String) throws {
        let mac = try Mac(); #expect(try deploy(mac, Mac.oldApp()).code == 0)
        let began = Date(), (code, lines) = try deploy(mac, Mac.newApp, env: ["HANG_JOB": word, "JOB_SECONDS": "2"])
        #expect(code == (result == "updated" ? 0 : 5) && lines.last?.result == result, "\(lines)"); #expect(Date().timeIntervalSince(began) < 300)
        #expect(files.fileExists(atPath: mac.home.appending(path: "hung-job").path)); #expect(try mac.settled() == (result == "updated" ? Mac.newName : Mac.oldName))
    }
    @Test func aQuestionToMacOSThatIsNeverAnsweredChangesNothing() throws {
        let mac = try Mac(); #expect(try deploy(mac, Mac.oldApp()).code == 0)
        let before = try mac.events(), (code, _) = try deploy(mac, Mac.newApp, env: ["HANG_JOB": "print", "TOOL_SECONDS": "2"])
        #expect(code == 4); #expect(try mac.events() == before && mac.settled() == Mac.oldName)
    }

    /// No answer is not a no: a helper that is copying and was slow once is left alone. One that never answers can still be replaced.
    @Test func aSilentHelperIsAskedAgain() throws {
        let mac = try Mac(); #expect(try deploy(mac, Mac.oldApp()).code == 0)
        let (code, lines) = try deploy(mac, Mac.newApp, env: ["SILENT_FIRST": "1", "SYNCING": "1"])
        #expect(code == 4 && lines.contains { $0.state == "failed" && $0.reason == "busy" } && lines.last?.result == "unchanged", "\(lines)"); #expect(try mac.settled() == Mac.oldName)
        #expect(try deploy(mac, Mac.newApp, env: ["NO_REPLY": "/\(Mac.oldName).app/"]).lines.last?.result == "updated"); #expect(try mac.settled() == Mac.newName)
    }

    /// An agent asked this Mac to stay awake after the update was asked for. An update by itself waits for that, and a person who installs by hand does not.
    @Test func aHoldThatBeganMeanwhileIsWaitedFor() throws {
        let mac = try Mac(); #expect(try deploy(mac, Mac.oldApp()).code == 0)
        let held = ["SNAPSHOT": #"{"schema":"agentbar/1","outcome":"complete","data":{"id":"test","state":"live","update":{"build":"\#(try mac.info(Mac.newApp, "CFBundleVersion"))","busy":[{"reason":"hold"}]}}}"#]
        let (code, lines) = try deploy(mac, Mac.newApp, env: held, more: ["--after-holds"])
        #expect(code == 4 && lines.contains { $0.reason == "busy" } && lines.last?.result == "unchanged", "\(lines)"); #expect(try mac.settled() == Mac.oldName)
        #expect(try deploy(mac, Mac.newApp, env: held).lines.last?.result == "updated")
    }
    /// A helper that answers before it has read anything is not running yet. One that misses only a part, as when a drive does not answer, is.
    @Test func aHelperThatHasReadNothingIsNotTakenForLive() throws {
        let mac = try Mac(), (code, lines) = try deploy(mac, Mac.newApp, env: ["FRESHNESS": "unknown"])
        #expect(code == 5 && lines.last?.result == "restored" && lines.contains { $0.stage == "start" && $0.reason == "no_answer" }, "\(lines)"); #expect(!mac.isRunning)
        #expect(try deploy(mac, Mac.newApp, env: ["FRESHNESS": "last_known"]).lines.last?.result == "installed")
    }

    /// Another team, no team, or one program in it from somebody else: nothing is stopped and nothing changes.
    @Test(arguments: [["team": "TEAMTWO"], [:], ["team": "TEAMONE", "team-of-agentbar": "TEAMTWO"], ["team": "TEAMONE", "team-of-agent-helperd": "TEAMTWO"]]) func anUpdateFromSomebodyElseIsRefused(_ notes: [String: String]) throws {
        let mac = try Mac(), pretend = ["SIGNERS": "pretend"]
        #expect(try deploy(mac, made(mac, "a", build: "202601010000", ["team": "TEAMONE"]), env: pretend).code == 0)
        let before = try mac.events(), (code, lines) = try deploy(mac, made(mac, "b", build: "209901010000", notes), env: pretend)
        #expect(code == 4 && lines.first?.reason == "signature" && lines.last?.result == "unchanged", "\(lines)")
        #expect(lines.first?.error?.contains("not signed by the people who signed the installed one") == true && lines.first?.fix?.contains("remove the installed one first") == true)
        #expect(try mac.events() == before && mac.info(mac.app(), "CFBundleVersion") == "202601010000" && mac.settled() == Mac.newName)
    }

    /// With the real codesign. A copy without a certificate can be installed, looked after and removed, but not replaced: nothing shows where the next one comes from.
    @Test func withoutACertificateThereIsNoUpdate() throws {
        let mac = try Mac(), real = ["SIGNERS": "real", "anySigner": "1"]        // the switch cannot be reached from outside
        #expect(try deploy(mac, Mac.oldApp(), env: real).lines.last?.result == "installed")
        let (code, lines) = try deploy(mac, Mac.newApp, env: real)
        #expect(code == 4 && lines.first?.reason == "signature" && lines.first?.fix?.contains("Remove the installed one first") == true, "\(lines)")
        #expect(try mac.settled() == Mac.oldName)
        #expect(try deploy(mac, mac.app(Mac.oldName), env: real).code == 0)
        try mac.script("tools/uninstall.sh", env: real)
        #expect(try deploy(mac, Mac.newApp, env: real).lines.last?.result == "installed")
    }

    /// Login Items holds the helper back. A first install stays, or there would be nothing to allow. An update goes back.
    @Test func aHelperThatIsHeldBack() throws {
        let mac = try Mac()
        let first = try deploy(mac, Mac.newApp, env: ["NO_START": "1", "LOGIN_ITEM": "held"])
        #expect(first.code == 4 && first.lines.last?.result == "waiting" && first.lines.contains { $0.stage == "start" && $0.reason == "login_items" })
        #expect(files.fileExists(atPath: mac.app().path) && files.fileExists(atPath: mac.job.path))
        #expect(try deploy(mac, Mac.newApp, env: ["LOGIN_ITEM": "held"]).lines.last?.result == "unchanged")
        #expect(try deploy(mac, mac.app()).lines.last?.result == "repaired")       // allowed now
        #expect(try mac.settled() == Mac.newName)
    }

    @Test func aFailedUpdateSaysThatEverythingIsBack() throws {
        let mac = try Mac()
        try mac.deploy(Mac.oldApp())
        let (code, lines) = try deploy(mac, Mac.newApp, env: ["NO_REPLY": Mac.newName])
        #expect(code == 5 && lines.map(\.stage) == here + ["undo", "total"] && lines.last?.result == "restored")
        #expect(lines.first { $0.stage == "start" }?.reason == "no_answer")
        // The helper on this Mac can read which version that was, whoever sent it.
        #expect(try String(contentsOf: mac.data.appending(path: "updates/put-back"), encoding: .utf8) == mac.info(Mac.newApp, "CFBundleVersion") + "\n")
        let twice = try deploy(mac, Mac.newApp, env: ["NO_REPLY": "1"])
        #expect(twice.code == 5 && twice.lines.last?.result == "unfinished")
        let next = try deploy(mac, Mac.newApp)
        #expect(next.code == 0 && next.lines.first?.stage == "undo" && next.lines.last?.result == "updated")
    }

    /// The window was closed or the connection dropped. The install goes on to its end.
    @Test(arguments: [0.0, 0.3, 1.0]) func nobodyIsListeningAnyMore(after wait: Double) throws {
        let mac = try Mac()
        try mac.deploy(Mac.oldApp())
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-f", mac.project.appending(path: "packaging/deploy.sh").path, Mac.newApp.path, "no", "--json"]
        p.environment = ["HOME": mac.home.path, "TEST_ROOT": mac.home.deletingLastPathComponent().path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        p.standardOutput = out; p.standardError = err
        try p.run(); Thread.sleep(forTimeInterval: wait)
        try out.fileHandleForReading.close(); try err.fileHandleForReading.close()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        #expect(try mac.settled() == Mac.newName)
    }

    // MARK: Another Mac

    @Test func anotherMacReportsUnderItsOwnName() throws {
        let mac = try Mac(homePrefix: "mac-Test & user ")
        let (code, lines) = try run(mac, "tools/install.sh", ["--on", "test-mac"])
        #expect(code == 0 && lines.map(\.stage) == ["connect", "send"] + here + ["total"] && lines.allSatisfy { $0.mac == "test-mac" })
        #expect(lines.last?.result == "installed" && lines.dropLast().map(\.ms).reduce(0, +) <= lines.last!.ms + 5)
        #expect(!files.fileExists(atPath: mac.home.appending(path: "incoming").path))
        #expect(try mac.settled() == Mac.newName)
    }

    @Test(arguments: ["build 999901010000": "newer", "os 15.6 arm64": "old_macos", "os 26.0 x86_64": "old_macos", "free 10": "space"])
    func nothingIsSentToAMacThatCannotTakeIt(_ says: String, _ reason: String) throws {
        let mac = try Mac()
        let (code, lines) = try run(mac, "tools/install.sh", ["--on", "test-mac"], env: ["REMOTE_SAYS": says])
        #expect(code == 4 && lines.map(\.stage) == ["connect", "total"] && lines.first?.reason == reason && lines.last?.result == "unchanged")
        #expect(!files.fileExists(atPath: mac.home.appending(path: "incoming").path) && !files.fileExists(atPath: mac.app().path))
    }

    /// The Mac there has a newer commit. Its number is smaller, and still nothing is sent.
    @Test func nothingIsSentOverANewerCommit() throws {
        let mac = try Mac(); defer { mac.clear() }
        let older = try made(mac, "a", build: "202701040000", keys: Self.commit(Self.a, "1798862400"))
        let refused = try run(mac, "packaging/send.sh", [older.path, "test-mac", "no"], env: ["REMOTE_SAYS": "build 202701030000\\ncommit \(Self.b) 1798948800"])
        #expect(refused.code == 4 && refused.lines.first?.reason == "newer" && refused.lines.first?.error?.hasPrefix("The app installed there was built from a later commit than this one") == true && refused.lines.last?.result == "unchanged", "\(refused.lines)")
        #expect(!files.fileExists(atPath: mac.home.appending(path: "incoming").path))
        let without = try run(mac, "packaging/send.sh", [older.path, "test-mac", "no"], env: ["REMOTE_SAYS": "build 202701030000\\ncommit  "])
        #expect(without.code == 0, "\(without.lines)")
    }

    @Test func aMacWithSeveralNamesIsTriedInTurn() throws {
        let mac = try Mac(), send = mac.project.appending(path: "dist/Mac Agent Helper.app").path
        let (code, lines) = try run(mac, "packaging/send.sh", [send, "home", "no", "--mac", "mini", "--also", "away"], env: ["ANSWERS": "away"])
        #expect(code == 0 && lines.allSatisfy { $0.mac == "mini" } && lines.filter { $0.stage == "connect" }.count == 1)
        let none = try run(mac, "packaging/send.sh", [send, "home", "no", "--also", "away"], env: ["ANSWERS": "nobody"])
        #expect(none.code == 5 && none.lines.map(\.stage) == ["connect", "total"] && none.lines.first?.reason == "unreachable")
        #expect(try String(contentsOf: mac.home.appending(path: "called"), encoding: .utf8).hasSuffix("home\naway\n"))
        let stuck = try run(mac, "packaging/send.sh", [send, "home", "no"], env: ["HANG_SSH": "1", "LOOK_SECONDS": "2"])
        #expect(stuck.code == 5 && stuck.lines.map(\.stage) == ["connect", "total"] && stuck.lines.first?.reason == "unreachable")
    }

    /// The first name leads to another Mac by now. That one gets nothing and keeps nothing, and the next name is tried.
    @Test func aNameThatLeadsToAnotherMacIsPassedOver() throws {
        let mac = try Mac(), send = mac.project.appending(path: "dist/Mac Agent Helper.app").path, words = [send, "home", "no", "--mac", "mini", "--also", "away", "--id", "MEANT-MAC"]
        let none = try run(mac, "packaging/send.sh", words, env: ["ANSWERS": "(home|away)", "IDS": "home=OTHER-MAC away=THIRD-MAC"])
        #expect(none.code == 5 && none.lines.map(\.stage) == ["connect", "total"] && none.lines.first?.reason == "unreachable" && none.lines.last?.result == "unchanged", "\(none.lines)")
        #expect(!files.fileExists(atPath: mac.app().path) && !files.fileExists(atPath: mac.home.appending(path: "incoming").path))
        let called = mac.home.appending(path: "called"); try files.removeItem(at: called)
        let (code, lines) = try run(mac, "packaging/send.sh", words, env: ["ANSWERS": "(home|away)", "IDS": "home=OTHER-MAC away=meant-mac"])
        #expect(code == 0 && lines.last?.result == "installed", "\(lines)"); #expect(try mac.settled() == Mac.newName)
        #expect(try String(contentsOf: called, encoding: .utf8) == "home\nhome\naway\naway\n")        // looked at and cleared, then looked at and installed
    }

    @Test func aLostConnectionIsNotCalledAFailedInstall() throws {
        let mac = try Mac()
        let sending = try run(mac, "tools/install.sh", ["--on", "test-mac"], env: ["SEND_FAILS": "1"])
        #expect(sending.code == 5 && sending.lines.last?.result == "unchanged" && !files.fileExists(atPath: mac.home.appending(path: "incoming").path))
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-f", mac.project.appending(path: "tools/install.sh").path, "--on", "test-mac"]
        p.environment = ["HOME": mac.home.path, "TEST_ROOT": mac.home.deletingLastPathComponent().path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "DROPPED": "255"]
        let out = Pipe(); p.standardOutput = out; p.standardError = out; try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
        #expect(p.terminationStatus == 5 && text.contains("goes on by itself"), "\(text)")
        #expect(try mac.settled() == Mac.newName)
    }

    @Test(arguments: [["--on", "-oProxyCommand=x"], ["--on", "a b"], ["--on"], ["--polish"]]) func wrongCommandsDoNothing(_ args: [String]) throws {
        let mac = try Mac(), (status, _) = try mac.run("tools/install.sh", args)
        #expect(status == 2 && !files.fileExists(atPath: mac.app().path) && !files.fileExists(atPath: mac.home.appending(path: "called").path))
    }

    /// The app carries the installer, under its signature.
    @Test func theAppCarriesItsInstaller() throws {
        let mac = try Mac(), copy = mac.home.appending(path: "Mac Agent Helper.app")
        for name in ["deploy.sh", "send.sh", "service.sh"] {
            #expect(files.contentsEqual(atPath: Mac.newApp.appending(path: "Contents/Resources/install/" + name).path, andPath: mac.project.appending(path: "packaging/" + name).path), "\(name)")
        }
        try files.copyItem(at: Mac.newApp, to: copy)
        let handle = try FileHandle(forWritingTo: copy.appending(path: "Contents/Resources/install/service.sh")); try handle.seekToEnd(); try handle.write(contentsOf: Data("\n".utf8)); try handle.close()
        #expect(try deploy(mac, copy).lines.first?.reason == "signature")
    }
}

/// One more program of ours that hangs, not started by the installer. It has to be left alone.
/// After two minutes it ends every one of them, so an installer without a limit fails its test and does not stop the whole run.
final class Hanging: @unchecked Sendable {
    private let list: URL, mine = Process()
    init(_ mac: Mac) throws {
        list = mac.home.appending(path: "hung")
        mine.executableURL = Mac.newApp.appending(path: "Contents/MacOS/agentbar"); mine.arguments = ["show"]
        mine.environment = ["HOME": mac.home.path, "TEST_ROOT": mac.home.deletingLastPathComponent().path, "HANG": "1"]
        try mine.run()
        for _ in 0..<600 where (try? pids()) != [mine.processIdentifier] { usleep(100_000) }
        try #require(try pids() == [mine.processIdentifier])
        let list = list
        Thread.detachNewThread { sleep(120); while let all = try? Self.pids(list) { for p in all { kill(p, SIGKILL) }; sleep(1) } }        // until `stop`
    }
    private func pids() throws -> [Int32] { try Self.pids(list) }
    private static func pids(_ list: URL) throws -> [Int32] { try String(contentsOf: list, encoding: .utf8).split(separator: "\n").compactMap { Int32($0) } }
    /// Others hung as well, all of those are gone, and this one still runs.
    func isAlone() throws -> Bool { let all = try pids(); return all.count > 1 && all.filter { kill($0, 0) == 0 } == [mine.processIdentifier] }
    func stop() { kill(mine.processIdentifier, SIGKILL); mine.waitUntilExit(); try? FileManager.default.removeItem(at: list) }
}
