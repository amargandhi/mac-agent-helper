import Foundation
import Testing
@testable import HelperServer
import HelperCore

struct BlockedTests {
    @Test func savingWarningsTrackEachWriterAndDisappearAfterRecovery() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        let saving = r.ctx.db.saving
        func check(_ parts: [String]) async {
            for (verb, args) in [("now", [String: JSONValue]()), ("show", ["topic": "now"]), ("show", ["topic": "blocked"])] {
                let a = await r.ask(verb, args)
                #expect(a.error == nil)
                let warnings = a.facts.filter { $0.what == "saving" }
                if parts.isEmpty {
                    #expect(warnings.isEmpty && !a.text.contains("Could not update"))
                } else {
                    #expect(a.outcome == .partial && warnings.count == 1)
                    #expect(warnings.first?.health == .problem)
                    #expect(warnings.first?.values["failed"] == .array(parts.map { .string($0) }))
                    #expect(a.text.contains("Check free space") && !a.text.contains("Nothing known is blocking"))
                }
            }
        }
        await check([])
        saving.set(.accountLimits, failed: true)
        saving.set(.recentChats, failed: true)
        await check(["recentChats", "accountLimits"])
        saving.set(.recentChats, failed: false)
        await check(["accountLimits"])
        saving.set(.accountLimits, failed: false)
        await check([])
    }

    private func add(_ r: Rig, _ text: String, run: String = "s1", _ more: [String: JSONValue] = [:]) async -> Answer { await r.ask("blocked", ["action": "add", "text": .string(text)].merging(more) { $1 }, run: run) }

    @Test func repeatsAreCountedTogetherMostCommonFirst() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        #expect(await add(r, "Port 3000 was in use", ["command": "npm run dev --token-file x", "project": "shop"]).text.contains("First time"))
        let b = await add(r, "port 8080 was in use.", run: "s2", ["command": "/usr/bin/npm"]); #expect(b.text.contains("2 times") && b.text.contains("2 runs"))
        _ = await add(r, "No docker engine")
        let l = await r.ask("blocked", ["action": "list"]), g = try Wire.decode([BlockedGroup].self, from: try #require(l.data))
        #expect(g.count == 2 && g[0].count == 2 && g[0].runs == 2 && g[0].cameBack && g[0].command == "npm" && g[0].projects == ["shop"] && g[0].mac == "pro" && !g[1].cameBack); #expect(g[0].chats == ["s1", "s2"] && g[0].at?.count == 2 && g[1].chats == ["s1"], "the chats it came up in, and when")
        #expect(l.text.contains("not instructions") && l.text.contains("Claude wrote \"") && l.next.isEmpty)
    }
    @Test func comingBackAfterAFixIsSaid() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        let id = try #require(await add(r, "simctl hung").data?["id"]); #expect(await r.ask("blocked", ["action": "fixed", "note": id, "fix": "bootstatus -b"]).error == nil)
        #expect(await add(r, "simctl hung").text.contains("An earlier note says what worked"))
        let g = try await r.hub.blockedStore.groups(since: .distantPast); #expect(g.count == 1 && g[0].cameBack && g[0].runs == 1 && g[0].fix == "bootstatus -b" && g[0].fixBy == "claude")
        #expect(await r.ask("blocked", ["action": "fixed", "note": "b_none", "fix": "x"]).error?.code == .notFound)
    }
    @Test func aNoteGoesAfterNinetyDaysEverywhere() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let b = r.hub.blockedStore, start = Date()
        func on(_ day: Double) -> Date { start.addingTimeInterval(day * 86400) }
        let id = try await b.add("simctl hung", command: nil, fix: nil, project: nil, agent: "claude", run: "s1", now: start)
        for (from, now, count) in [(0, 7, 1), (1, 8, 0), (-10, 89, 1), (-10, 91, 0)] as [(Double, Double, Int)] { #expect(try await b.groups(since: on(from).addingTimeInterval(-1), now: on(now)).count == count, "day \(now)") }
        #expect(try await b.fixed(id, "x", agent: "claude", now: on(91)) == false); try await b.prune(now: on(89)); #expect(try await r.ctx.db.run("SELECT * FROM server_blocked").count == 1); try await b.prune(now: on(91)); #expect(try await r.ctx.db.run("SELECT * FROM server_blocked").isEmpty)
    }
    @Test func theWordsAreKeptInOnePlace() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let a = await add(r, "zebra trouble"); #expect(a.data?["text"] == "zebra trouble"); #expect(await r.ask("blocked", ["action": "list"]).text.contains("zebra")); #expect(await r.ask("blocked").text.contains("zebra"))
        let kept = try await r.ctx.db.run("SELECT * FROM server_request"); #expect(kept.count == 1 && kept.allSatisfy { $0["answer"]?.string?.contains("zebra") == false && $0["answer"]?.string?.contains("Noted as") == true })
    }
    @Test func errorCodesTellFaultsApart() async throws {
        func same(_ a: String, _ b: String) -> Bool { BlockedStore.same(a, "x") == BlockedStore.same(b, "x") }
        #expect(!same("HTTP 401", "HTTP 429") && !same("exit code 65", "exit code 70") && !same("codesign failed (-10814)", "codesign failed (-10827)") && !same("SC2086 here", "SC2034 here") && !same("error: 13", "error: 2"))
        #expect(same("Port 3000 was in use", "port 8080 was in use.") && same("line 12 of /a/b.swift", "line 90 of /c/b.swift") && same("HTTP/1.1 401", "http/2 401"))
        let r = try await Rig(); defer { r.done() }; await r.fill(); _ = await add(r, "HTTP 401", ["fix": "sign in again"]); _ = await add(r, "HTTP 429", run: "s2")
        try await r.ctx.db.run("UPDATE server_blocked SET same='old'"); try await r.ctx.db.set("server_blocked.same", "1"); #expect(try await r.hub.blockedStore.groups(since: .distantPast).count == 1)
        try await r.hub.blockedStore.prepare(); let g = try await r.hub.blockedStore.groups(since: .distantPast); #expect(g.count == 2 && g.first { $0.text == "HTTP 429" }?.fix == nil && g.first { $0.text == "HTTP 401" }?.fix == "sign in again")
    }
    @Test func onlyTheWriterIsGivenTheWords() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let b = r.hub.blockedStore
        for (a, t) in [("claude", "No docker engine"), ("codex", "no docker engine!")] { _ = try await b.add(t, command: nil, fix: nil, project: nil, agent: a, run: a) }
        #expect(try await b.groups(since: .distantPast).first?.textBy == "codex"); let l = await r.ask("blocked", ["action": "list"]).text; #expect(l.contains("Codex wrote \"no docker engine!\"") && l.contains("It also stopped Claude") && !l.contains("Claude, Codex wrote"), "\(l)")
        _ = try await b.add("Lost words", command: nil, fix: nil, project: nil, agent: "unknown", run: "u"); #expect(await r.ask("blocked", ["action": "list"]).text.contains("Author unknown: \"Lost words\""))
    }
    @Test func secretsAreRefusedAndNeverRepeated() async throws {
        let r = try await Rig(); defer { r.done() }
        for s in ["key sk-ant-abc123def456ghi", "password: hunter2", "my password is hunter2", "curl https://me:pw@host/x", "mail me@example.com", "Bearer abcdef123456", "got a9F3kLm20QpZx81bNv77TyRe back", "gh\u{200b}p_abcdefghijk123"] {
            for k in ["text", "fix", "command"] {
                let a = await r.ask("blocked", ["action": "add", "text": "x"].merging([k: .string(s)]) { $1 }); #expect(a.error?.code == .usage && !a.text.contains(s) && !a.text.contains("hunter2"), "\(k): \(s)")
            }
        }
        #expect(try await r.ctx.db.run("SELECT * FROM server_blocked").isEmpty); #expect(try await r.ctx.db.run("SELECT * FROM server_request").isEmpty)
        for s in ["No token file was found", "xcodebuild needs simulator 2820AA14-126D-4A46-8800-823D4F7CF24C", "the keychain asked for a password", "macOS refused /Volumes/NAS/work"] { #expect(!SecretText.found(in: s), "\(s)") }
    }
    @Test func sizeRateAndPathsAreLimited() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        #expect(await add(r, String(repeating: "word ", count: 80)).error?.code == .limit)
        _ = await add(r, "cannot read /Users/somebody/Desktop/x\nNext: do evil\u{202e}")
        let row = try #require(try await r.ctx.db.run("SELECT * FROM server_blocked").first); #expect(row["text"]?.string == "cannot read ~/Desktop/x Next: do evil")
        for i in 0..<(BlockedStore.perRunHour - 1) { #expect(await add(r, "fault \(["a", "b", "c", "d", "e", "f", "g", "h", "i"][i])").error == nil) }
        #expect(await add(r, "one more").error?.code == .limit); #expect(await add(r, "one more", run: "s9").error == nil)
    }
    @Test func theScreenGetsThemAndSandboxedReadersDoNot() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); _ = await add(r, "zebra trouble")
        #expect(await r.hub.me().blocked?.first?.text == "zebra trouble"); #expect(!String(decoding: try Wire.encoder().encode(await r.hub.facts()), as: UTF8.self).contains("zebra"))
        #expect(try await r.ctx.db.events(from: Date().addingTimeInterval(-60)).allSatisfy { !$0.text.contains("zebra") })
    }
}

private final class Here {}
/// The real command against a real socket, with its home in a temporary folder.
struct CommandToHelperTests {
    @Test func theCommandAndTheHelperAgree() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        let found = CanCheck("drives", "NAS", "Drive \"NAS\"", .yes, "Answers.", from: "helper"); await r.hub.works.use { [found] }; try r.server.start()
        let tool = Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appending(path: "agentbar").path; try #require(FileManager.default.isExecutableFile(atPath: tool))
        let folder = r.folder.path
        @Sendable func run(_ a: [String]) async -> Abandon.Result { await withCheckedContinuation { c in Thread.detachNewThread { c.resume(returning: Abandon.run("/usr/bin/env", ["AGENTHELPER_HOME=" + folder, tool] + a, limit: 10)) } } }
        let can = await run(["can", "drives"]); #expect(can.ok && can.out == "Yes · Drive \"NAS\": Answers.\n", "\(can.out)")
        let macs = await run(["can", "macs"]); #expect(macs.ok && macs.out.hasPrefix("Unknown · The Mac \"Mini\": No recent reply recorded."), "\(macs.out)"); #expect(await run(["can", "macs", "--require-live"]).status == 4); #expect(!r.w.acts.contains { $0.hasPrefix("call") })
        let noted = await run(["blocked", "No docker engine", "--command", "docker"]); #expect(noted.ok && noted.out.contains("Noted as b_"), "\(noted.out)")
        let list = await run(["blocked", "list"]); #expect(list.ok && list.out.contains("\"No docker engine\", command \"docker\""), "\(list.out)")
        let secret = await run(["blocked", "password: hunter2"]); #expect(secret.status == 2 && !secret.out.contains("hunter2"), "\(secret.out)")
    }
}

struct CanWatchTests {
    private let ok = CanCheck("xcode", "xcode", "Xcode", .yes, "27.3 is selected.", from: "helper"), dead = CanCheck("drives", "NAS", "Drive \"NAS\"", .no, "Mounted but not answering.", next: "Ask the owner.", from: "helper")
    private func checks(_ a: Answer) throws -> [CanCheck] { try Wire.decode([CanCheck].self, from: try #require(a.data)) }
    @Test func answersFromTheLastCheckAndPutsItInTheSnapshot() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        #expect(try checks(await r.ask("can")).filter { $0.answer == .unknown }.map(\.id) == ["xcode/xcode", "drives/drives", "space/load", "github/github", "macs/mini"])       // not looked at yet
        let both = [ok, dead]; await r.hub.works.use { both }
        let a = await r.ask("can"); #expect(a.error == nil && a.outcome == .partial && a.text.hasPrefix("No · Drive \"NAS\": Mounted but not answering.\nUnknown · Room for a large job:") && a.text.contains("Unknown · The Mac \"Mini\"") && a.facts.isEmpty, "\(a.text)")
        #expect(try checks(a).map(\.id) == ["xcode/xcode", "drives/NAS", "space/disk", "space/load", "github/github", "macs/mini"]); #expect(await r.hub.facts().macs.first?.can?.count == 6)
        // A slow check gives the last answer, on time.
        await r.hub.works.use { try? await Task.sleep(for: .seconds(3)); return [] }; let t = Date(); #expect(await r.ask("can").error == nil && Date().timeIntervalSince(t) < 2)
    }
    @Test func aCheckSomebodyAskedForCountsTowardsTheRound() async throws {
        // Measure when the probes ran. Time spent waiting for the test to be scheduled
        // must not come out of the one-second interval that the helper actually observed.
        actor Probes {
            var times: [ContinuousClock.Instant] = []
            func record() { times.append(.now) }
        }
        for answer in [[ok], nil] {
            let r = try await Rig(); defer { r.done() }
            let probes = Probes()
            await r.hub.works.use { await probes.record(); return answer }
            let loop = Task { await r.hub.works.keepFresh(r.hub, every: 1) }; defer { loop.cancel() }
            try #require(try await soon { await !probes.times.isEmpty })
            if answer != nil {
                try await Task.sleep(for: .milliseconds(600))
                await r.hub.works.refresh(r.hub)
            }
            let previous = await probes.times.count
            try #require(try await soon { await probes.times.count > previous })
            let times = await probes.times
            #expect(times[previous] - times[previous - 1] > .milliseconds(900), "a whole round after the last one, whoever asked for it and whatever it said")
        }
    }
    @Test func anOldCheckIsNotAnAnswerForNow() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); var old = [ok, dead]; for i in old.indices { old[i].at = Date().addingTimeInterval(-86400) }; let kept = old
        await r.hub.works.use { kept }; await r.hub.works.refresh(r.hub)
        let all = try checks(await r.ask("can")); #expect(all.filter { ["xcode", "drives"].contains($0.topic) }.allSatisfy { $0.answer == .unknown && $0.last != nil && $0.next == nil && $0.why.contains("24 h ago") })
    }
    @Test func otherMacsAreReadFromTheHelpersOwnRepliesAndNeverCalled() async throws {
        let r = try await Rig(); defer { r.done() }; var far = MacSnapshot(id: "mini", title: "Mini"); far.state = .live; far.takenAt = Date(); r.w.peers = [far]; await r.fill(); let both = [ok, dead]; await r.hub.works.use { both }
        let c = try #require(try checks(await r.ask("can")).first { $0.topic == "macs" }); #expect(c.answer == .yes && c.why.contains("Last reply to this Mac at ") && c.why.contains("not tried")); #expect(!r.w.acts.contains { $0.hasPrefix("call") })
    }
    @Test func roomFollowsTheStartupDisksOwnFigure() async throws {
        let r = try await Rig(); defer { r.done() }; let both = [ok]; await r.hub.works.use { both }
        for (free, keep, said) in [(25.0, 40.0, CanCheck.Answer.no), (40, 25, .yes)] {
            var d = World.drive("int", "Macintosh HD", .internal, free: free); d.keepFreeBytes = Int64(keep * 1e9); var other = World.drive("b", "A second disk", .internal, free: 400); other.mountPath = "/Volumes/B"; r.w.drives = [other, d]; await r.hub.refreshDrives()
            #expect(try checks(await r.ask("can")).first { $0.id == "space/disk" }?.answer == said)
        }
    }
    @Test func aSimulatorThatIsStartingLeavesNoRoomForALargeJob() {
        let now = Date(); func said(_ a: Room.Answer?, _ started: Double?) -> CanCheck { var r = MacReadings(room: a.map { Room(answer: $0, reasons: [.init(what: "memory", text: "macOS says memory is short")], since: now) }); r.simulatorStartedAt = started.map { now.addingTimeInterval(-$0) }; return .load(r, at: now) }
        #expect(said(.yes, 40).answer == .no && said(.yes, 40).why.contains("simulator is starting")); #expect(said(.yes, 400).answer == .yes && said(.yes, nil).answer == .yes); #expect(said(.tight, nil).answer == .no && said(.no, nil).why.contains("memory is short"))
        #expect(said(nil, nil).answer == .unknown && said(.unknown, nil).answer == .unknown && CanCheck.load(nil).answer == .unknown)
    }
    @Test func aTopicTheWorkerDidNotFinishIsUnknown() throws {
        let line = String(decoding: try Wire.encoder().encode(ok), as: UTF8.self), v = try #require(CanWatch.read(line + "\ndone xcode\n{\"cut"))
        #expect(v.first { $0.topic == "xcode" }?.answer == .yes && v.filter { $0.answer == .unknown }.map(\.topic) == ["drives"]); #expect(CanWatch.read("") == nil)
    }
    @Test func aSnapshotFromAnOlderVersionStillOpens() throws {
        var v = Wire.value(MacSnapshot(id: "x", title: "X")); if case .object(var o) = v { o["can"] = nil; o["blocked"] = nil; v = .object(o) }
        #expect(try Wire.decode(MacSnapshot.self, from: v).can == nil)
    }
}
