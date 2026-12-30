import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// The same choices made in the app and by an agent, and the built MacAgentHelper with every pair of flags.
@Suite struct SetupRoutesTests {
    private func run(_ r: SetupRig, _ a: [String], input: String? = nil) async throws -> (code: Int32, text: String) {
        let tool = Bundle(for: World.self).bundleURL.deletingLastPathComponent().appending(path: "agentbar"); try #require(FileManager.default.isExecutableFile(atPath: tool.path))
        let p = Process(), out = Pipe(), i = Pipe(); p.executableURL = tool; p.arguments = a; p.environment = ["AGENTHELPER_HOME": r.folder.path, "CLAUDE_CODE_SESSION_ID": "s1"]; p.standardOutput = out; p.standardError = out; p.standardInput = i
        let (ends, ended) = AsyncStream.makeStream(of: Void.self); p.terminationHandler = { _ in ended.finish() }
        try p.run(); if let input { i.fileHandleForWriting.write(Data(input.utf8)) }; try i.fileHandleForWriting.close()
        let h = out.fileHandleForReading, d = await withCheckedContinuation { c in DispatchQueue.global().async { c.resume(returning: h.readDataToEndOfFile()) } }; for await _ in ends {}
        return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }

    @Test(arguments: ["set", "apply"]) func onlyACallWithoutDryRunSaves(_ verb: String) async throws {
        for (flags, saves) in [([], true), (["--each"], true), (["--dry-run"], false), (["--dry-run", "--each"], false), (["--each", "--dry-run"], false), (["--dry-run", "--each", "--ask"], false)] as [([String], Bool)] {
            let r = try await SetupRig(.manage); defer { r.done() }; try r.server.start(); let was = Wire.value(await r.config), n = try await r.report().changes.count
            let a = try await run(r, (verb == "set" ? ["setup", "set", "drives.watch=none", "prices.auto=off", "awake.mode=on"] : ["setup", "apply", "-"]) + flags, input: verb == "set" ? nil : #"{"drives.watch": "none", "prices.auto": false, "awake.mode": "on"}"#)
            #expect(a.code == 0, "\(flags) \(a.text)"); let now = try await r.report()
            #expect((Wire.value(await r.config) == was) == !saves, "\(flags)"); #expect((now.changes.count == n) == !saves); #expect((now.progress == nil) == !saves); #expect(now.asked == nil)
            #expect(try await r.value("drives.watch") == (saves ? "none" : "all"), "\(flags)")
        }
    }
    @Test func askingFromTheCommandLine() async throws {
        let r = try await SetupRig(.tasks); defer { r.done() }; try r.server.start()
        #expect(try await run(r, ["setup", "set", "prices.auto=off"]).code == 3)
        let a = try await run(r, ["setup", "set", "prices.auto=off", "--ask"]); #expect(a.text.contains("Waiting for the owner. Nothing was changed yet.") && a.text.contains("prices.auto = off, now on"), "\(a.text)"); print("$ MacAgentHelper setup set prices.auto=off --ask (exit \(a.code))\n\(a.text)")
        let s = try await run(r, ["setup", "status"]); #expect(s.text.contains("waits for the owner"), "\(s.text)"); let id = try #require(try await r.report().asked?.id)
        #expect(try await run(r, ["setup", "approve", id]).code == 3); #expect(try await r.auto()); #expect(try await run(r, ["setup", "withdraw"]).code == 0); #expect(try await r.report().asked?.state == .withdrawn)
    }
    /// The answer got lost, so the same request is sent again.
    @Test func aRepeatedRequestChangesNothingTwice() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; try r.server.start(); let n = try await r.report().changes.count
        for flags in [[], ["--each"]] { for _ in 0..<3 { #expect(try await run(r, ["setup", "set", "prices.auto=off", "awake.mode=on", "--id", "again\(flags.count)"] + flags).code == 0) } }
        #expect(try await r.report().changes.count == n + 1)        // with --each it was all chosen already
        #expect(await r.ask("setup-set", ["action": "undo"]).error == nil); #expect(try await run(r, ["setup", "set", "prices.auto=off", "awake.mode=on", "--id", "again0"]).code == 0); #expect(try await r.auto())
    }

    /// Everything a person can choose there, an agent can choose here, with the same result. Nothing is quietly replaced by something else.
    @Test func theAppAndAnAgentGetTheSame() async throws {
        let cases: [(String, [String: JSONValue])] = [
            ("this Mac", ["drives.watch": "none", "history.place": "/x/own/History", "history.on": true, "history.every_h": 0]),
            ("an SSD", ["drives.watch": .array(["d1"]), "drives.names": .object(["d1": "Work SSD"]), "history.place": "/Volumes/SSD/History", "history.on": true, "history.every_h": 12, "history.from": "02:00"]),
            ("a NAS", ["history.place": "/Volumes/UNAS/History", "history.on": true, "history.away": "stage", "history.data": .array(["chats"])]),
            ("history by provider", ["history.on": true, "history.place": "/x/own/History", "history.data": .array(["chats", "subagents"]), "history.data_claude": .array(["chats", "skills"]), "history.data_codex": "none", "history.data_antigravity": "same"]),
            ("no history", ["history.on": false]),
            ("no VPN", ["vpn.kind": "none", "vpn.on": false]),
            ("VPN by provider", ["vpn.kind": "socks5", "vpn.server": "proxy.example:1080", "vpn.vendors": .array(["openai"]), "vpn.on": true]),
            ("VPN by app", ["vpn.apps": .array(["codex"])]),
            ("alerts and keep awake", ["prices.auto": true, "awake.mode": "auto", "menubar.size": "compact", "macs.share_chats": false])
        ]
        for (name, v) in cases {
            var ends: [[String: JSONValue]] = [], configs: [JSONValue] = []
            for app in [true, false] {
                let r = try await SetupRig(.manage); defer { r.done() }; r.w.drives += [World.drive("n1", "UNAS", .network, free: 4000)]; await r.server.hub.refreshDrives()
                let a = await r.set(v, app ? [:] : ["owner_said": "Set it up like this"], as: app ? Rig.app : Rig.agent); #expect(a.error == nil, "\(name) \(app) \(a.error?.message ?? "")")
                let fields = try await r.report().fields; ends.append(Dictionary(uniqueKeysWithValues: fields.compactMap { f in f.id == "macs.others" ? nil : f.value.map { (f.id, $0) } }))
                for (k, x) in v {
                    let f = try #require(fields.first { $0.id == k })
                    // A folder is kept as a place on the list, and that place is where the folder was.
                    let got = k == "history.place" ? await r.config.roots.first { $0.id == f.value?.string }.map { .string($0.path) } : f.value
                    #expect(got == x || k == "vpn.kind" && x == "none", "\(name) \(k) \(got.map { "\($0)" } ?? "nothing")"); #expect(f.by == (app ? .person : .agent), "\(name) \(k)")
                    if !f.inUse { #expect(a.text.contains("not in use yet") && a.text.contains(k), "\(name): \(k) is kept, and that has to be said") }
                }
                let n = try await r.report().changes.count; var c = await r.config; for i in c.roots.indices { c.roots[i].id = "place" }; for k in c.driveLabels.keys { c.driveLabels[k]?.by = ""; c.driveLabels[k]?.at = .distantPast }; configs.append(Wire.value(c))
                #expect(await r.ask("setup-set", ["action": "undo"], as: app ? Rig.app : Rig.agent).error == nil, "\(name)"); let m = try await r.report().changes; #expect(m.count == n + 1, "\(name) \(app) \(n) \(m.map { "\($0.id) \($0.undone) \($0.undoes ?? "-") \($0.fields.map(\.field))" })")
            }
            #expect(ends[0].keys == ends[1].keys, "\(name)"); for (k, x) in ends[0] where k != "history.place" { #expect(ends[1][k] == x, "\(name) \(k)") }; #expect(configs[0] == configs[1], "\(name)")
        }
    }
}
