import Foundation
import HelperCore
import Testing
@testable import HelperServer

struct OpenAccountTests {
    private func account(_ id: String, _ name: String, on: [String]) -> AccountUsage { AccountUsage(id: id, provider: Provider(rawValue: String(id.prefix { $0 != "/" }))!, email: name.lowercased() + "@example.com", displayName: name, signedInOn: on, limits: .unknown("x", source: "x")) }
    private func rig(_ folders: [(String, String)]) async throws -> Rig {
        let r = try await Rig(); try await r.ctx.db.run("CREATE TABLE IF NOT EXISTS usage_signin(folder TEXT NOT NULL, account TEXT NOT NULL, since REAL NOT NULL, until REAL)")
        for (f, a) in folders { try await r.ctx.db.run("INSERT INTO usage_signin VALUES(?,?,1,NULL)", [.text(f), .text(a)]) }
        return r
    }
    private func place(_ a: Answer) -> OpenPlace? { a.data.flatMap { try? Wire.decode(OpenPlace.self, from: $0) } }

    @Test func givesTheFolderOfTheAccountOnThisMac() async throws {
        let r = try await rig([("claude:default", "claude/aa")]); defer { r.done() }
        let two = r.folder.appending(path: "it's $(work)").path; try FileManager.default.createDirectory(atPath: two, withIntermediateDirectories: true)
        try await r.ctx.db.run("INSERT INTO usage_signin VALUES(?,?,1,NULL)", [.text("claude:" + two), .text("claude/bb")])
        r.w.accounts = [account("claude/aa", "Home", on: ["pro"]), account("claude/bb", "Work", on: ["pro"])]; await r.fill()
        let home = place(await r.ask("open-account", ["account": "Home"])), work = place(await r.ask("open-account", ["account": "work@example.com"], as: Rig.app))
        #expect(home?.folder == nil && home?.account == "claude/aa" && home?.asker == "claude" && home?.host == nil)
        #expect(work?.folder == two && work?.normal == "Home" && work?.asker == "owner" && work?.macs.map(\.id) == ["pro"])
        #expect(await r.ask("open-account", ["account": "claude"]).error?.code == .ambiguous)
        #expect(await r.ask("open-account", ["account": "nobody"]).error?.code == .notFound)
        try FileManager.default.removeItem(atPath: two); #expect(await r.ask("open-account", ["account": "Work"]).error?.code == .notFound)
    }
    @Test func asksTheOtherMacAndAddsItsSavedSSHName() async throws {
        let far = try await rig([("claude:default", "claude/cc")]), r = try await rig([]); defer { r.done(); far.done() }
        r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]; r.w.accounts = [account("claude/cc", "Far", on: ["mini"])]
        r.w.link = { q in await far.server.router.answer(q, peer: Rig.far) }; await r.fill()
        let p = place(await r.ask("open-account", ["account": "Far"]))
        #expect(p?.host == "mini" && p?.mac == OpenMac(id: "mini", title: "Mini") && p?.name == "Far" && p?.folder == nil)
        #expect(await r.ask("open-account", ["account": "Far", "mac": "pro"]).error?.code == .notFound)
        // That Mac knows the account by an id of its own.
        var here = account("claude/dd", "Far", on: ["pro"]), there = account("claude/cc", "Far", on: ["mini"]); here.native = "n"; there.native = "n"; r.w.accounts = [here]; r.w.peers = [MacSnapshot(id: "mini", title: "Mini")]; r.w.peers[0].accounts = [there]; await r.fill()
        let q = place(await r.ask("open-account", ["account": "Far", "mac": "mini"])); #expect(q?.account == "claude/dd" && q?.mac.id == "mini" && q?.host == "mini")
        r.w.accounts = []; r.w.peers[0].accounts = [account("claude/cc", "Far", on: ["mini"])]; await r.fill()
        r.w.link = { q in Answer(req: q.id, outcome: .notDone, error: Failure(.usage, "There is no command called that.")) }
        #expect(await r.ask("open-account", ["account": "Far"]).error?.message.contains("older") == true)
    }
    @Test func projectsComeFromTheStartOfRecentChats() async throws {
        let r = try await rig([]); defer { r.done() }
        let home = r.folder.path.replacingOccurrences(of: "/tmp/", with: "/private/tmp/")
        #expect(!OpenProjects.worth(home + "/x", home: "/Users/me") && !OpenProjects.worth("/Users/me/.t3/worktrees/x", home: "/Users/me") && !OpenProjects.worth("/a\nb", home: "/Users/me") && !OpenProjects.worth("/Volumes/Not There/x", home: "/Users/me"))
        #expect(OpenProjects.worth("/Users/me/Documents/x", home: "/Users/me") && OpenProjects.worth("/usr/bin", home: "/Users/me"))
        let f = r.folder.appending(path: "c.jsonl").path
        try Data(#"{"message":"say \"cwd\":\"/evil\" please","cwd":"/usr/it's \"x\" \u00e9","n":1}"#.utf8).write(to: URL(fileURLWithPath: f)); #expect(OpenProjects.cwd(f) == "/usr/it's \"x\" é")
        try Data(#"{"cwd":"/usr/unfinished"#.utf8).write(to: URL(fileURLWithPath: f)); #expect(OpenProjects.cwd(f) == nil)
    }
    @Test func theTerminalIsASetUpFieldThatAnAgentCanChangeAndUndo() async throws {
        let r = try await Rig(); defer { r.done() }
        func set(_ v: String) async -> Answer { await r.ask("setup-set", ["values": .object(["accounts.terminal": .string(v)])]) }
        #expect(await set("terminal").error == nil); #expect(await r.ctx.config.value.terminal == "terminal")
        for bad in ["rm -rf", "/tmp/x"] { #expect(await set(bad).error?.code == .usage) }; #expect(await r.ctx.config.value.terminal == "terminal")
        #expect(await set("auto").error == nil); #expect(await r.ctx.config.value.terminal == nil)
        #expect(await r.ask("setup-set", ["action": "undo"]).error == nil); #expect(await r.ctx.config.value.terminal == "terminal")
    }
    /// This Mac is called Mini, and another one has the id mini.
    @Test func anIDIsTakenBeforeATitle() async throws {
        let far = try await rig([("claude:default", "claude/cc")]), r = try await rig([("claude:default", "claude/cc")]); defer { r.done(); far.done() }
        try await r.ctx.config.update { $0.macTitle = "Mini" }; await r.hub.refreshConfig()
        r.w.peers = [MacSnapshot(id: "mini", title: "Studio")]; r.w.accounts = [account("claude/cc", "Both", on: ["pro", "mini"])]
        r.w.link = { q in await far.server.router.answer(q, peer: Rig.far) }; await r.fill()
        #expect(place(await r.ask("open-account", ["account": "Both", "mac": "mini"]))?.mac.id == "mini"); #expect(place(await r.ask("open-account", ["account": "Both", "mac": "pro"]))?.mac.id == "pro")
    }
}
