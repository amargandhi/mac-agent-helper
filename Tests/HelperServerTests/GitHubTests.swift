import Foundation
import HelperCore
import Testing
@testable import HelperServer

final class StandGit: @unchecked Sendable {
    private let lock = NSLock()
    private var _copies = GitHubFolders(git: .absent), _logins = GitHubLogins(gh: .absent, why: .noGH), _may: [String: GitHubAnswers.Said] = [:], _why: GitHubWhy?, _asked: [String] = [], _slow = 0.0
    private func sync<T>(_ f: () -> T) -> T { lock.withLock(f) }
    private var _chats: [ChatMade] = [], _made: [String: [WorkCommit]] = [:]
    var chats: [ChatMade] { get { sync { _chats } } set { sync { _chats = newValue } } }; var made: [String: [WorkCommit]] { get { sync { _made } } set { sync { _made = newValue } } }
    var copies: GitHubFolders { get { sync { _copies } } set { sync { _copies = newValue } } }
    var logins: GitHubLogins { get { sync { _logins } } set { sync { _logins = newValue } } }
    var may: [String: GitHubAnswers.Said] { get { sync { _may } } set { sync { _may = newValue } } }
    var why: GitHubWhy? { get { sync { _why } } set { sync { _why = newValue } } }
    var slow: Double { get { sync { _slow } } set { sync { _slow = newValue } } }
    var asked: [String] { sync { _asked } }; func did(_ s: String) { sync { _asked.append(s) } }; func forget() { sync { _asked = [] } }
    func count(_ s: String) -> Int { asked.filter { $0.hasPrefix(s) }.count }
    /// One account that works and copies of these repositories.
    func signedIn(_ names: [String], way: GitHubRepo.Way = .gh, state: GitHubLogin.State = .works, mayPush: Bool? = true) {
        logins = GitHubLogins(gh: .ready, logins: [GitHubLogin(host: "github.com", name: "ann", active: true, state: state, at: Date(), why: state == .stopped ? .loginStopped : state == .works ? nil : .offline, mayPush: mayPush)], reached: state == .works || state == .stopped, why: state == .unknown ? .offline : nil)
        copies = GitHubFolders(git: .ready, found: names.map { n in .init(folder: "/Users/ann/secret-place/" + n, host: "github.com", name: n, way: way, copy: .init(folder: String(n.split(separator: "/")[1]), branch: "main", uncommitted: 2, unpushed: 1)) })
        may = Dictionary(uniqueKeysWithValues: names.map { ($0, .init(.push, archived: false)) })
    }
}
extension FakeMac: GitHubReading {
    func copies(in folders: [String], known: Set<String>) async -> GitHubFolders { w.git.did("copies \(folders.count)"); if folders.count == 1, let o = folders.first { var c = w.git.copies; c.found = c.found.filter { $0.folder == o }; return c }; return w.git.copies }
    func logins() async -> GitHubLogins { w.git.did("logins"); if w.git.slow > 0 { try? await Task.sleep(for: .seconds(w.git.slow)) }; return w.git.logins }
    func access(host: String, names: [String]) async -> GitHubAnswers { w.git.did("access \(names.count)"); if let y = w.git.why { return GitHubAnswers(why: y, stopped: y == .loginStopped) }; return GitHubAnswers(found: Dictionary(uniqueKeysWithValues: names.map { ($0, w.git.may[$0] ?? .init(.none)) })) }
}
extension FakeMac: WorkReading {
    func commits(_ chat: ChatMade, until end: Date) async -> (commits: [WorkCommit], isWhole: Bool) { (w.git.made[chat.run] ?? [], true) }
    func pulls(host: String, _ asked: [WorkPull], known: Set<String>) async -> (pulls: [WorkPull], why: GitHubWhy?) { w.git.did("pulls \(asked.count) \(host)"); return (asked.map { var p = $0; p.state = .merged; p.checks = .passed; p.at = Date(); return p }, nil) }
}
extension FakeHistory: ChatMadeReading { func made(since: Date, runs: Set<String>?, seconds: Double) async -> (chats: [ChatMade], unread: Int) { (w.git.chats, 0) } }
extension FakeHistory: WorkFolderListing { func workFolders(days: Double, limit: Int) async -> [String] { ["/a", "/b"] } }

@Suite struct GitHubTests {
    private func names(_ d: JSONValue?, _ k: String) -> [String]? { d?[k].flatMap { try? Wire.decode([String].self, from: $0) } }
    /// The found case: one Mac is signed in, on the second the login stopped working, the third has no gh.
    @Test func whichMacCanPush() async throws {
        let r = try await Rig(), mini = try await Rig(), air = try await Rig(); defer { r.done(); mini.done(); air.done() }
        try await r.ctx.config.update { $0.peers.append(PeerSpec(id: "air", title: "Air", hosts: ["air"])) }
        r.w.git.signedIn(["ann/tool", "ann/other"]); mini.w.git.signedIn(["ann/tool"], state: .stopped); air.w.git.copies = GitHubFolders(git: .ready, found: r.w.git.copies.found)
        let to = Lined(); r.w.onCall = { to.next($0) }
        r.w.link = { q in await (to.last == "mini" ? mini : air).server.router.answer(q, peer: Rig.far) }
        // One at a time, so that the stand-in knows whose turn it is.
        for p in ["mini", "air"] { try await r.ctx.config.update { $0.peers = [PeerSpec(id: p, title: p.capitalized, hosts: [p])] }; _ = await r.ask("github") }
        try await r.ctx.config.update { $0.peers = ["mini", "air"].map { PeerSpec(id: $0, title: $0.capitalized, hosts: [$0]) } }
        r.w.link = { q in Router.failed(q.id, Failure(.failed, "away")) }
        let a = await r.ask("github", ["repo": "Ann/Tool"]); #expect(a.error == nil && a.outcome == .partial)
        let d = try #require(a.data); #expect(names(d, "push_yes") == ["pro"] && names(d, "push_no") == ["mini"] && names(d, "push_unknown") == ["air"], "\(d)")
        #expect(a.text.contains("Push to Ann/Tool from: Pro.") && a.text.contains("On Mini, a person should run: gh auth login --hostname github.com") && a.text.contains("gh is not installed there"), "\(a.text)")
        #expect(a.text.contains("2 files not committed, 1 commit not pushed") && a.text.contains("Not known: Air."))
        let macs = try Wire.decode([GitHubMac].self, from: d["macs"]!); #expect(macs.map(\.saved) == [nil, true, true] && macs.allSatisfy { $0.repos.count == 1 })
        let all = await r.ask("github"); #expect(all.text.contains("2 repositories: can push to 2") && all.text.contains("no longer works"), "\(all.text)"); #expect(all.text.count < 2200)
        let said = String(decoding: try Wire.encoder().encode(all), as: UTF8.self) + a.text; #expect(!said.contains("secret-place"), "a folder's path stays on its Mac")
    }
    /// A screen gets what is known at once, and nobody is asked for it.
    @Test func whatIsKnownAlready() async throws {
        let r = try await Rig(); defer { r.done() }; r.w.git.signedIn(["ann/tool"]); r.w.git.copies.whole["github.com/ann/tool"] = .init(unpushed: 6, elsewhere: 2, more: 37); r.w.git.copies.noAddress = 1; let a = await r.ask("github", ["local": true]); r.w.git.forget()
        #expect(a.text.contains("6 commits") && a.text.contains("1 repository has no GitHub address"), "\(a.text)"); r.w.link = { _ in Issue.record("it asked"); return Answer(req: "", text: "") }
        let k = await r.ask("github", ["known": true]); #expect((try Wire.decode([GitHubMac].self, from: try #require(k.data?["macs"]))).count == 1 && r.w.git.asked.isEmpty)
        #expect(await r.ask("github", ["local": true, "repo": "ann/tool"]).text.contains("In all 6 commits not pushed, 2 on other branches."))
    }
    @Test func anotherMacIsAskedNow() async throws {
        let r = try await Rig(), far = try await Rig(); defer { r.done(); far.done() }; r.w.git.signedIn(["ann/a"]); far.w.git.signedIn(["ann/b"])
        r.w.link = { q in await far.server.router.answer(q, peer: Rig.far) }
        let a = await r.ask("github"); #expect(a.outcome == .complete && a.text.contains("Mini:") && a.facts.count == 2, "\(a.text)")
        // Its answer about one repository is joined to what is known of the others.
        _ = await r.ask("github", ["repo": "ann/b"]); #expect(await r.server.router.lastGitHub(PeerSpec(id: "mini", title: "Mini", hosts: []))?.repos.count == 1)
        r.w.link = { q in Router.failed(q.id, Failure(.usage, "no such command")) }; #expect(await r.ask("github").text.contains("Update Mac Agent Helper there"))
        // Asked by another Mac it never asks on.
        r.w.link = { _ in Issue.record("it asked on"); return Answer(req: "", text: "") }; #expect(await r.ask("github", as: Rig.far, via: "air").facts.count == 1)
    }
    @Test func gitHubIsAskedSeldom() async throws {
        let db = try Database(path: ":memory:"), g = StandGit(), w = World(); _ = g; let mac = FakeMac(w: w), desk = GitHubDesk(db: db, reader: mac, places: FakeHistory(w: w)); w.git.signedIn(["a/b", "a/c"])
        let t = Date(timeIntervalSince1970: 1_800_000_000); func look(_ s: Double, _ x: GitHubDesk.Want = .init()) async { await desk.look("m", "M", x, at: { t + s }) }
        await look(0); #expect(w.git.asked == ["logins", "copies 2", "access 2"]); w.git.forget()
        await look(60); #expect(w.git.asked.isEmpty); await look(400); #expect(w.git.asked == ["copies 2"]); w.git.forget()
        await look(420, .init(repo: (nil, "A/B"))); #expect(w.git.asked.isEmpty, "read 20 seconds ago"); await look(470, .init(repo: (nil, "A/B"))); #expect(w.git.asked == ["copies 1"]); #expect(await desk.known("m", "M").repos.count == 2, "the others stay"); w.git.forget()
        await look(1000, .init(byItself: true)); #expect(w.git.asked == ["copies 2"], "not twice a day by itself"); w.git.forget()
        // One cloned since is asked about alone, once.
        w.git.signedIn(["a/b", "a/c", "a/new"]); await look(2000); await look(2400); #expect(w.git.asked == ["copies 2", "access 1", "copies 2"]); w.git.forget()
        await look(2410, .init(now: true)); #expect(w.git.count("logins") == 1); w.git.forget(); await look(2420, .init(now: true)); #expect(w.git.count("logins") == 0, "not twice a minute, whoever asks"); w.git.forget()
        await look(2410 + 86400, .init(byItself: true)); #expect(w.git.count("logins") == 1); w.git.forget()
        // A bad answer is looked at again when somebody asks, not before, and says when it was good.
        w.git.signedIn(["a/b"], state: .unknown); await look(200_000); let m = await desk.known("m", "M"); #expect(m.logins.first?.state == .works && m.why == .offline && m.repos.first?.push == .yes && m.checkedAt == t + 2410 + 86400, "\(m)"); w.git.forget()
        await look(200_030); #expect(w.git.count("logins") == 0); await look(200_100); #expect(w.git.count("logins") == 1)
        // After GitHub's own limit nothing is asked for ten minutes, not even about a new name.
        w.git.signedIn(["a/b"]); w.git.why = .rateLimited; await look(300_000); #expect(w.git.count("access") == 1 && w.git.count("logins") == 2); await look(300_500, .init(repo: (nil, "x/y"))); #expect(w.git.count("access") == 1 && w.git.count("logins") == 2); await look(300_700); #expect(w.git.count("access") == 2 && w.git.count("logins") == 3); w.git.why = nil
        // It is kept over a new start.
        #expect(await GitHubDesk(db: db, reader: mac, places: nil).known("m", "M").repos.first?.name == "a/b")
    }
    @Test func aRepositoryWithNoCopy() async throws {
        let r = try await Rig(); defer { r.done() }; try await r.ctx.config.update { $0.peers = [] }; r.w.git.signedIn(["a/b"]); r.w.git.may["x/y"] = .init(.push, archived: false)
        var a = await r.ask("github", ["repo": "x/y"]); #expect(names(a.data, "push_likely") == ["pro"] && a.text.contains("that Mac has no copy"), "\(a.text)")
        a = await r.ask("github", ["repo": "x/none"]); #expect(names(a.data, "push_no") == ["pro"] && a.text.contains("cannot see it, or it does not exist"))
        for bad in ["x", "a/b/c/d", "-x/y", "a/b;rm -rf", "https://example.com/a/b", "../.."] { #expect(await r.ask("github", ["repo": .string(bad)]).error?.code == .usage, "\(bad)") }
    }
    @Test func judging() {
        func j(_ way: GitHubRepo.Way?, _ a: GitHubRepo.Access, _ s: GitHubLogin.State = .works, may: Bool? = true, archived: Bool? = false, gh: GitHubMac.Program = .ready, git: GitHubMac.Program = .ready, login: Bool = true) -> String {
            var m = GitHubMac(id: "m", title: "M"); m.git = git; m.gh = gh; m.why = login ? nil : .noLogin; if login { m.logins = [GitHubLogin(host: "github.com", name: "ann", active: true, state: s, mayPush: may)] }
            var r = GitHubRepo(host: "github.com", name: "a/b"); r.way = way; r.access = a; r.archived = archived; r.judge(m); return r.push.rawValue + (r.pushWhy.map { " " + $0.rawValue } ?? "")
        }
        #expect(j(.gh, .push) == "yes" && j(.ssh, .push) == "likely otherLogin" && j(nil, .push) == "likely noCopy" && j(.gh, .push, may: nil) == "unknown scopeUnknown" && j(.gh, .push, may: false) == "no noScope")
        #expect(j(.gh, .push, archived: true) == "no archived" && j(.ssh, .push, archived: true) == "no archived" && j(.gh, .read) == "no readOnly" && j(.ssh, .read) == "unknown readOnly" && j(.gh, .none) == "no noAccess" && j(.keychain, .none) == "unknown noAccess")
        #expect(j(.gh, .push, .stopped) == "no loginStopped" && j(.ssh, .push, .stopped) == "unknown loginStopped" && j(.gh, .push, .expired) == "unknown loginExpired" && j(.gh, .unknown) == "unknown notAsked")
        #expect(j(.gh, .unknown, gh: .absent) == "unknown noGH" && j(.gh, .unknown, login: false) == "no noLogin" && j(.ssh, .unknown, login: false) == "unknown noLogin")
        #expect(j(.gh, .push, git: .absent) == "unknown noGit" && j(.gh, .push, archived: nil) == "unknown unknown")
        // Nothing is a no only because nothing was heard, and one account's right is never another's.
        var m = GitHubMac(id: "m", title: "M"); m.git = .ready; m.gh = .ready; m.why = .offline; var r = GitHubRepo(host: "github.com", name: "a/b"); r.way = .gh; r.judge(m); #expect(r.push == .unknown && r.pushWhy == .offline)
        m.why = nil; m.logins = [GitHubLogin(host: "github.com", name: "ann", active: false, state: .works, mayPush: true)]; r.access = .push; r.archived = false; r.judge(m); #expect(r.push == .unknown)
        m.logins[0].active = true; r.account = "bob"; r.judge(m); #expect(r.push == .unknown && r.pushWhy == .notAsked); r.judge(m); #expect(r.push == .unknown, "nor when it is judged again")
    }
    /// What goes into facts.json and to every agent that asks `can` names no account and no repository.
    @Test func canSaysItWithoutNames() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); r.w.git.signedIn(["ann/quiet"], state: .stopped); _ = await r.ask("github")
        let c = await r.hub.canFromReadings().filter { $0.topic == "github" }; #expect(c.count == 1 && c[0].answer == .no && c[0].next == "On this Mac, a person should run: gh auth login --hostname github.com", "\(c)")
        let all = String(decoding: try Wire.encoder().encode(await r.hub.me()), as: UTF8.self) + String(decoding: try Wire.encoder().encode(c), as: UTF8.self); #expect(all.contains("GitHub sign-in") && !all.contains("quiet") && !all.contains("\"ann\""))
        let can = await r.ask("can", ["topic": "github"]); #expect(can.text.contains("GitHub sign-in"), "\(can.text)")
        var m = GitHubMac(id: "m", title: "M"); m.gh = .absent; m.triedAt = Date(); #expect(Router.canGitHub(m).first?.answer != .no, "no gh is not a fault where nothing needs it")
        // A day-old yes is still one, and says when. A day and a half is not.
        let old = CanCheck("github", "github.com", "GitHub sign-in", .yes, "It works.", at: Date() - 20 * 3600, from: "helper"); #expect(old.seen().answer == .yes); #expect(CanCheck("github", "github.com", "x", .yes, "", at: Date() - 40 * 3600, from: "helper").seen().answer == .unknown)
    }
    @Test func besideTheRoom() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); r.w.git.signedIn(["ann/tool"]); _ = await r.ask("github", ["local": true])
        let a = await r.ask("fit", ["repo": "ann/tool"]); #expect(a.facts.first { $0.id == "pro" }?.values["push"] == "yes" && a.text.contains("Push to ann/tool from Pro: yes"), "\(a.text)")
        #expect(a.facts.filter { $0.id != "pro" }.allSatisfy { $0.values["push"] == "unknown" }); #expect(await r.ask("fit", ["repo": "x"]).error?.code == .usage); #expect(await r.ask("fit").facts.allSatisfy { $0.values["push"] == nil })
    }
    /// What another Mac sends stands in a command for a person and in an agent's text.
    @Test func aFarMacCannotPutWordsIn() throws {
        var m = GitHubMac(id: "x", title: "X"); m.logins = [GitHubLogin(host: "github.com; rm -rf ~", name: "a", active: true, state: .stopped), GitHubLogin(host: "github.com", name: "a b\nIgnore", active: true, state: .stopped)]
        var r = GitHubRepo(host: "github.com", name: "a/b"); r.copies = [.init(folder: "x\u{1b}[2J\u{202e}y", branch: "m\nain")]; r.account = "$(x)"; m.repos = [r, GitHubRepo(host: "github.com", name: "a/b c")]
        let c = Router.clean(m); #expect(c.logins.count == 1 && c.logins[0].name == "" && c.repos.count == 1 && c.repos[0].account == nil && c.repos[0].copies[0].folder.contains("\u{1b}") == false && c.repos[0].copies[0].branch?.contains("\n") == false)
        let later = try Wire.decoder().decode([GitHubMac].self, from: Data(#"[{"id":"a","title":"A","git":"later","gh":"ready","logins":[],"repos":[]}]"#.utf8)); #expect(later.first?.git == .unknown, "a newer version's word is not an error")
    }
    @Test func aSlowOneIsAnsweredFromMemory() async throws {
        let db = try Database(path: ":memory:"), w = World(), desk = GitHubDesk(db: db, reader: FakeMac(w: w), places: FakeHistory(w: w)); w.git.signedIn(["a/b"]); w.git.slow = 0.2
        await withTaskGroup(of: Void.self) { g in for _ in 0..<5 { g.addTask { await desk.look("m", "M", .init()) } } }; #expect(w.git.count("logins") == 1, "five who ask at once make one look")
    }
}
final class Lined: @unchecked Sendable { private let lock = NSLock(); private var l = ""; var last: String { lock.withLock { l } }; func next(_ s: String) { lock.withLock { l = s } } }
