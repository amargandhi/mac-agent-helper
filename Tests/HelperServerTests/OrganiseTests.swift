import Foundation
import HelperCore
@testable import HelperServer
@testable import HistoryKit
import Testing

/// Projects and names asked for as the app and an agent ask, on two Macs joined by a link. All made up.
@Suite struct OrganiseTests {
    private func router(_ r: Rig, _ h: HistoryEngine) -> Router { let w = r.w; return Router(hub: r.hub, ctx: r.ctx, services: Services(usage: FakeUsage(w: w), mac: FakeMac(w: w), power: FakePower(w: w), storage: FakeStorage(w: w), sync: FakeSync(w: w), backup: FakeBackup(w: w), history: h, proxy: FakeProxy(w: w))) }
    private func line(_ id: String, _ session: String, _ cwd: String) -> String {
        #"{"parentUuid":null,"isSidechain":false,"cwd":"\#(cwd)","sessionId":"\#(session)","message":{"model":"amber","id":"m\#(id)","type":"message","role":"assistant","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":100,"output_tokens":0,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}},"requestId":"r\#(id)","type":"assistant","timestamp":"\#(Date().addingTimeInterval(-7200).ISO8601Format())"}"#
    }
    private func pair() async throws -> (a: Rig, b: Rig, here: Router, there: Router) {
        let a = try await Rig(uuid: "00000000-0000-4000-8000-00000000000B"), b = try await Rig()
        try await b.ctx.config.update { $0.macID = "mini"; $0.macTitle = "Mini"; $0.peers = [PeerSpec(id: "pro", title: "Pro", hosts: ["pro"], uuid: "00000000-0000-4000-8000-00000000000A")] }
        func engine(_ r: Rig, _ n: String) throws -> HistoryEngine {
            let chats = r.folder.appending(path: "chats"); try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true); try Data((line("\(n)1", "chat-\(n)-aaaa", "/w/Park") + "\n" + line("\(n)2", "chat-\(n)-bbbb", "/w/Lake") + "\n").utf8).write(to: chats.appending(path: "a.jsonl"))
            return HistoryEngine(r.ctx, roots: [chats], usage: [UsageRoot(url: chats, folder: "claude:default")], home: "/w", rest: 0)
        }
        let here = router(a, try engine(a, "one")), there = router(b, try engine(b, "two")); await b.hub.refreshConfig()
        a.w.peers = [MacSnapshot(id: "mini", title: "Mini")]; b.w.peers = [MacSnapshot(id: "pro", title: "Pro")]; await a.hub.refreshPeers(); await b.hub.refreshPeers()
        a.w.link = { r in await Hardware.$given.withValue(.some("00000000-0000-4000-8000-00000000000B")) { await there.answer(r, peer: Rig.far) } }; b.w.link = { r in await Hardware.$given.withValue(.some("00000000-0000-4000-8000-00000000000A")) { await here.answer(r, peer: Rig.far) } }
        await here.countUsage(); await there.countUsage(); return (a, b, here, there)
    }
    private func ask(_ r: Router, _ verb: String, _ args: Args, app: Bool = false) async -> Answer { await Hardware.$given.withValue(.some(nil)) { await r.answer(Request(verb: verb, args: args, caller: Caller(agent: app ? "owner" : "claude", run: "s", pid: 1)), peer: app ? Rig.app : Rig.agent) } }
    private func list(_ r: Router) async throws -> ProjectList { let a = await ask(r, "projects", ["range": "7d"]); return try Wire.decode(ProjectList.self, from: #require(a.data, "\(a.error?.message ?? "")")) }

    @Test func anAgentSortsChatsAndBothMacsShowIt() async throws {
        let (a, b, here, there) = try await pair(); defer { a.done(); b.done() }; await here.fetchUsage(); await there.fetchUsage()
        let made = await ask(here, "organise", ["action": "make", "name": "Garden", "folders": .array(["Park"]), "why": "one repository"]); #expect(made.error == nil && made.text.hasPrefix("Made \"Garden\".") && made.text.contains("undo"), "\(made.text)"); var l = try await list(here); #expect(l.projects.map(\.name) == ["Garden"] && l.projects[0].figures.tokens.total == 200 && l.folders.map(\.name) == ["Lake"] && l.total.tokens.total == 400 && l.projects[0].chosen?.by == .agent && l.projects[0].chosen?.why == "one repository")
        #expect(try await soon { try await list(there).projects.first?.figures.tokens.total == 200 }, "told at once")
        let dry = await ask(there, "projects", ["what": "preview", "action": "put", "folders": .array(["Lake"]), "into": "Garden"]); #expect(dry.text.contains("Nothing was changed") && dry.text.contains("2 chats")); #expect(try await list(there).projects[0].figures.tokens.total == 200)
        #expect(await ask(there, "organise", ["action": "put", "chats": .array(["chat-one-bbbb"]), "into": "Garden"], app: true).error == nil); #expect(try await soon { try await list(here).projects.first?.figures.tokens.total == 300 })
        // A person put it there, so an agent leaves it.
        #expect(await ask(here, "organise", ["action": "put", "chats": .array(["chat-one-bbbb"]), "into": ""]).text.contains("stays")); l = try await list(here); #expect(l.projects[0].figures.tokens.total == 300)
        let u = await ask(here, "usage", ["range": "7d", "by": "project"]); #expect(u.text.contains("Garden"))
        let unsorted = await ask(here, "projects", ["what": "unsorted"])
        #expect(unsorted.text.contains("chat-two-bbbb"), "\(unsorted.text)")
        let page = try Wire.decode(UnsortedPage.self, from: #require(unsorted.data))
        #expect(page.chats.map(\.id) == ["chat-two-bbbb"])
        #expect(page.chats.first?.figures.tokens.total == 100)
        #expect(page.chats.first?.figures.requests == 1)
        #expect(page.folders.map(\.name) == ["Lake"])
        #expect(await ask(here, "organise", ["action": "make", "name": "x", "why": "sk-ant-api03-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"]).error?.code == .usage)
    }
    /// `on` names a Mac in every request, so the choice has a word of its own.
    @Test func aProjectIsArchivedAndRestored() async throws {
        let (a, b, here, _) = try await pair(); defer { a.done(); b.done() }
        #expect(await ask(here, "organise", ["action": "make", "name": "Garden", "folders": .array(["Park"])]).error == nil)
        let dry = await ask(here, "projects", ["what": "preview", "action": "archive", "project": "Garden", "archived": true]); #expect(dry.error == nil && dry.text.contains("Nothing was changed"), "\(dry)")
        for on in [true, false] {
            let r = await ask(here, "organise", ["action": "archive", "project": "Garden", "archived": .bool(on)]); #expect(r.error == nil, "\(r)")
            #expect(try await list(here).projects.first?.archived == on)
        }
    }
    @Test func aWrongProjectIsNotAnEmptyOne() async throws {
        let (a, b, here, _) = try await pair(); defer { a.done(); b.done() }
        let early = await ask(here, "projects", ["what": "chats", "project": "Nowhere"]); #expect(early.outcome == .partial && early.text.hasPrefix("There is no project called \"Nowhere\".\nMini has sent no figures yet") && early.next == ["MacAgentHelper projects"], "\(early)")
        await here.fetchUsage()
        let wrong = await ask(here, "projects", ["what": "chats", "project": "Nowhere"]); #expect(wrong.error?.code == .notFound && wrong.error?.fix == "MacAgentHelper projects", "\(wrong)")
        #expect(await ask(here, "projects", ["what": "chats", "project": "Park"]).error == nil)
        for (verb, args) in [("usage", [:]), ("runs", ["all": true]), ("review", [:])] as [(String, Args)] {
            let no = await ask(here, verb, args.merging(["project": "Nowhere"]) { $1 }), yes = await ask(here, verb, args.merging(["project": "Park"]) { $1 })
            #expect(no.text.contains("There is no project called \"Nowhere\"."), "\(verb): \(no)"); #expect(yes.error == nil && !yes.text.contains("no project called"), "\(verb): \(yes)")
        }
        #expect(await ask(here, "organise", ["action": "make", "name": "Two words", "folders": .array(["Park", "Lake"])]).error == nil)
        let first = await ask(here, "projects", ["what": "chats", "project": "Two words", "limit": 1]); #expect(first.text.contains("MacAgentHelper projects chats \"Two words\" --after 1"), "\(first.text)")
    }
    @Test func aSharedLocalIDNeverCarriesEitherName() async throws {
        let r = try await Rig(); defer { r.done() }
        let engine = HistoryEngine(r.ctx, roots: []), here = router(r, engine)
        var a = AccountUsage(id: "codex/shared", provider: .codex, displayName: "One", signedInOn: ["pro"], limits: .unknown("x", source: "test"))
        a.native = "one"; var b = a; b.displayName = "Two"; b.native = "two"; b.signedInOn = ["mini"]
        r.w.accounts = [a]; r.w.peers = [MacSnapshot(id: "mini", title: "Mini", accounts: [b])]; await r.fill()
        for (id, name) in [("codex/two", "Builds"), ("codex/shared", "Checks")] {
            let result = await ask(here, "organise", ["action": "name", "kind": "account", "id": .string(id), "name": .string(name)], app: true)
            #expect(result.error == nil && result.text.contains("when they next sync") && !result.text.contains("on every Mac"))
        }
        await here.tellNames(quietly: true)
        let names = await r.ctx.config.value.accountNames
        #expect(names["codex/shared"] == nil && names["codex/one"] == "Checks" && names["codex/two"] == "Builds")
        #expect(try await engine.labels()["account/codex/shared"] == nil)
        let reversed = Accounts.merge([("mini", true, [b]), ("pro", true, [a])], names: names)
        #expect(reversed.map(\.displayName) == ["Builds", "Checks"])
        let picture = try await here.setupPicture(), spec = try #require(SetupFields.byID["accounts.names"])
        #expect(Set(picture.choices(spec).compactMap(\.value.string)) == ["codex/one", "codex/two"])
        func change(_ key: String) async -> Answer {
            await ask(here, "setup-set", ["values": .object(["accounts.names": .object([key: "Tools"])])], app: true)
        }
        #expect(await change("codex/shared").error?.code == .ambiguous)
        #expect(await change("codex/one").error == nil)
        let after = await r.ctx.config.value.accountNames
        #expect(after["codex/shared"] == nil && after["codex/one"] == "Tools" && after["codex/two"] == "Builds")
    }

    @Test func setupNamesCountAccountsOnceAndClearEveryAlias() async throws {
        let r = try await Rig(); defer { r.done() }
        let here = router(r, HistoryEngine(r.ctx, roots: []))
        r.w.accounts = [ReviewTests.account("claude/a", "One"), ReviewTests.account("claude/b", "Two")]; await r.fill()
        let first = await ask(here, "organise", ["action": "name", "kind": "account", "id": "claude/a", "name": "Builds"], app: true)
        #expect(first.error == nil)
        #expect(await r.ctx.config.value.accountNames.values.filter { $0 == "Builds" }.count > 1)
        func name(_ key: String, _ value: JSONValue) async -> Answer {
            await ask(here, "setup-set", ["values": .object(["accounts.names": .object([key: value])])], app: true)
        }
        #expect(await name("claude/b", "builds").error?.code == .ambiguous)
        #expect(await name("claude/b", "Checks").error == nil)
        #expect(await name("claude/a", .null).error == nil)
        let names = await r.ctx.config.value.accountNames
        #expect(names["claude/b"] == "Checks" && !names.values.contains("Builds"))
    }

    @Test func noRenameConfirmationWhenLocalSettingsCannotBeWritten() async throws {
        let r = try await Rig(); defer { r.done() }
        let here = router(r, HistoryEngine(r.ctx, roots: []))
        r.w.accounts = [ReviewTests.account("claude/a", "One")]; await r.fill()
        // A different writer changed this fixture's file. ConfigStore must refuse to overwrite it.
        try Data("{}".utf8).write(to: r.folder.appending(path: "config.json"))
        let a = await ask(here, "rename-account", ["id": "claude/a", "name": "Builds"], app: true)
        #expect(a.error?.code == .failed && a.error?.message.contains("settings") == true)
        #expect(await r.ctx.config.value.accountNames["claude/a"] == nil)
    }
    @Test func aNameIsTheSameOnEveryMacWhereverItWasGiven() async throws {
        let (a, b, here, there) = try await pair(); defer { a.done(); b.done() }
        let codex = AccountUsage(id: "codex/1", provider: .codex, email: "a@x.com", displayName: "a@x.com", signedInOn: ["pro"], limits: .unknown("x", source: "t")); a.w.accounts = [codex]; b.w.accounts = [codex]; await a.hub.refreshAccounts(); await b.hub.refreshAccounts()
        for r in [here, there] { #expect(await ask(r, "setup-set", ["action": "set", "values": .object(["access.level": "manage"])], app: true).error == nil) }
        #expect(await ask(here, "organise", ["action": "name", "kind": "account", "id": "a@x.com", "name": "Studio"]).error == nil)
        #expect(await here.hub.mergedAccounts().map(\.displayName) == ["Studio"]); #expect(try await soon { await there.hub.mergedAccounts().map(\.displayName) == ["Studio"] })
        // In the settings of the other Mac, the way it was always done.
        #expect(await ask(there, "rename-account", ["id": "codex/1", "name": "Work"], app: true).error == nil); #expect(try await soon { await here.hub.mergedAccounts().map(\.displayName) == ["Work"] })
        // The other Mac, named from here, calls itself so.
        #expect(await ask(here, "organise", ["action": "name", "kind": "mac", "id": "Mini", "name": "Shelf"], app: true).error == nil); #expect(await here.ctx.config.value.peers[0].title == "Shelf"); #expect(try await soon { await there.ctx.config.value.macTitle == "Shelf" })
        #expect(await ask(here, "organise", ["action": "name", "kind": "mac", "id": "Shelf", "name": "Pro"], app: true).error?.code == .ambiguous)
        #expect(await ask(here, "organise", ["action": "undo"], app: true).error == nil); #expect(await here.ctx.config.value.peers[0].title == "Mini"); #expect(try await soon { await there.ctx.config.value.macTitle == "Mini" })
    }
    @Test func aChatIsNamedByAnAgentAndByItsPerson() async throws {
        let (a, b, here, there) = try await pair(); defer { a.done(); b.done() }
        let long = String(repeating: "word ", count: 20) + "end"
        #expect(await ask(here, "organise", ["action": "name", "kind": "chat", "id": "chat-one-aaaa", "name": .string(long)]).error == nil, "a whole sentence, at the level that sorts chats")
        func title(_ r: Router) async -> String? { await ask(r, "run-facts", ["titles": true, "runs": .array(["chat-one-aaaa"])], app: true).data.flatMap { try? Wire.decode(RunFactPage.self, from: $0) }?.titles?["chat-one-aaaa"] }
        #expect(await title(here) == long); #expect(await ask(here, "organise", ["action": "name", "kind": "chat", "id": "chat-one-aaaa", "name": "Roof"], app: true).error == nil); #expect(await title(here) == "Roof")
        #expect(await ask(here, "organise", ["action": "name", "kind": "chat", "id": "chat-one-aaaa", "name": "No"]).text.contains("stays")); #expect(await ask(here, "projects", ["what": "log"]).text.contains("Roof") == false)
        #expect(await ask(here, "organise", ["action": "name", "kind": "chat", "id": "chat-one-aaaa", "name": .string(long + long)], app: true).error?.code == .usage); _ = there
    }
    @Test func anOlderMacIsLeftAloneForAnHour() async throws {
        let (a, b, here, _) = try await pair(); defer { a.done(); b.done() }; let n = Counter()
        a.w.link = { r in if r.verb == "organise-page" { n.add(); return Answer(req: r.id, error: Failure(.usage, "There is no command called that.")) }; return Answer(req: r.id, error: Failure(.failed, "x")) }
        _ = try await here.fetchOrganised(from: "mini"); _ = try await here.fetchOrganised(from: "mini"); #expect(n.count == 1)
    }
}
