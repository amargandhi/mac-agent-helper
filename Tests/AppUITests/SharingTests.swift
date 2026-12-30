import Foundation
import Testing
import HelperCore
@testable import AppUI

/// Sharing chats: what the page says of each Mac, and what a press sends. All of it made up; nothing here reaches a helper, a home or a network.
@MainActor struct SharingTests {
    private static let now = Date(), mini = SettingsPreview.mini, air = SettingsPreview.air
    private func row(_ id: String = "mini", reachable: Bool = true, last: Date? = nil, files: Int = 0, error: String? = nil) -> SyncStatus.PeerSync { .init(id: id, reachable: reachable, route: nil, lastSynced: last, filesMoved: files, bytesMoved: 9, conflicts: 0, error: error) }
    private func round(_ rows: [SyncStatus.PeerSync], at: Date = now, running: Bool = false) -> SyncStatus { .init(running: running, lastStarted: at, lastFinished: at, lastForced: nil, perPeer: rows, message: "") }
    private func mac(_ state: Freshness = .live, seen: Date = now, build: String? = "200") -> MacSnapshot {
        var m = MacSnapshot(id: "mini", title: "mini", takenAt: seen, state: state); m.update = build.map { UpdateGlance(build: $0, version: "1", hasSource: false) }; return m
    }
    private func see(_ s: SyncStatus?, _ m: MacSnapshot? = nil, chosen: Bool = true, folder: Bool = true, at: Date? = nil) -> ChatSharing { ChatSharing(Self.mini, isChosen: chosen, sync: s, mac: m ?? mac(), hasFolder: folder, chosenAt: at, build: "200") }
    private let no = "mini has not said that its chats may be copied, so none were copied. Check sharing there."

    // MARK: What is said
    @Test func eachStateIsItsOwn() {
        let t = Self.now.addingTimeInterval(-60)
        #expect(see(round([row(last: t)]), chosen: false).state == .off)
        #expect(see(nil).state == .unchecked && see(round([])).state == .unchecked)
        #expect(see(round([row(last: t)], running: true)).state == .checking)
        #expect(see(round([row(last: t)])).state == .copied && see(round([row(files: 3)])).state == .partial)
        let bad = see(round([row(last: t, error: "No room.")])); #expect(bad.state == .trouble && bad.level == .fast && bad.words.hasPrefix("No room."))
        #expect(see(round([row(error: "x")]), folder: false).state == .unchecked)      // the line of the folder says what is missing
    }
    /// No yes from the other Mac is never called an error or a success, and what to do depends on the version there.
    @Test func aMacThatHasNotAgreedIsWaitedFor() {
        let waits = see(round([row(error: no)])); #expect(waits.state == .waits && waits.words.contains("mini") && !waits.words.contains("may be copied"))
        #expect(see(round([row(error: no)]), mac(build: "100")).state == .older && see(round([row(error: no)]), mac(build: nil)).state == .older)
        #expect(see(round([row(error: "mini does not share chats with this Mac, so none were copied. Check sharing on both Macs.")])).state == .waits)
        #expect(see(round([row(last: Self.now)]), mac(build: "100")).state == .copied)      // an older app that did agree is no problem
    }
    /// When a Mac was last there and when its chats were last all copied are two facts with two dates.
    @Test func lastOnlineIsNotLastSynced() {
        let seen = Self.now.addingTimeInterval(-7200), copied = Self.now.addingTimeInterval(-3 * 86400)
        let s = see(round([row(reachable: false, last: copied, error: "mini could not be reached.")]), mac(.lastKnown, seen: seen))
        #expect(s.state == .away && s.level == .old && s.words == SettingsWords.join(ConnectWords.away(mac(.lastKnown, seen: seen)), SettingsWords.lastFull(When.at(copied))))
        let never = see(round([row(reachable: false)]), mac(.lastKnown, seen: seen)); #expect(never.words.contains(SettingsWords.neverCopied) && never.words.contains(When.at(seen)))
        let back = see(round([row(reachable: false, last: copied)])); #expect(back.state == .away && back.words.contains(SettingsWords.lastFull(When.at(copied))))
    }
    /// A round from before the choice says nothing about it. It must not look agreed, copied or refused.
    @Test func anEarlierRoundIsNoAnswer() {
        let before = Self.now.addingTimeInterval(-600)
        for r in [row(last: before), row(error: no)] { #expect(see(round([r], at: before), at: Self.now).state == .unchecked) }
        #expect(see(round([row(last: Self.now)], at: Self.now), at: before).state == .copied)
    }
    /// The app knows the engine's words for "no yes". A new wording there would show as an error in English.
    @Test func theEngineStillSaysIt() throws {
        let engine = try String(contentsOf: LanguageTests.root.appending(path: "Sources/SyncKit/SyncEngine.swift"), encoding: .utf8)
        for s in ChatSharing.noYes + [ChatSharing.nobody] { #expect(engine.contains(s), "\(s)") }
    }

    // MARK: What counts as on
    private func store(_ change: (inout SettingsPreview) -> Void = { _ in }, from made: SettingsPreview? = nil) -> SettingsStore { var p = made ?? .ready; change(&p); return SettingsStore(model: .preview(.calm), preview: p) }
    @Test func aSavedRequestFromBeforeIsNotAYes() {
        let old = store { $0.config?.syncEnabled = true; $0.config?.peers[0].syncChats = true }
        #expect(!old.sharesChats && old.sharedWith.isEmpty && old.chatSharing(Self.mini).state == .off)
        let on = store(from: .shares(["mini"])); #expect(on.sharesChats && on.sharedWith == ["mini"] && on.chatSharing(Self.air).state == .off)
        var f = SettingsPreview.ready.report!.fields.first { $0.id == SettingsStore.others }!; f.value = .array([.object(["id": "mini"]), .object(["id": "air", "shareChats": "yes"])])
        #expect(SettingsStore.chosen(f).isEmpty)      // what says nothing clear is a no
    }

    /// A yes to an agent's request means the same as one in Settings, so the same warning stands beside it. Less sharing needs none.
    @Test func anAgentsRequestToShareCarriesTheWarning() {
        func ask(_ f: String, _ a: JSONValue?, _ b: JSONValue?) -> Bool { SetupRequest(by: "codex", run: nil, fields: [.init(f, before: a, after: b)], each: false).sharesMore }
        func list(_ on: Bool?) -> JSONValue { .array([SettingsStore.entry(Self.mini, copies: on)]) }
        #expect(ask(SettingsStore.sharing, false, true) && ask(SettingsStore.sharing, nil, true) && !ask(SettingsStore.sharing, true, false))
        #expect(ask(SettingsStore.others, list(false), list(true)) && ask(SettingsStore.others, nil, list(true)) && !ask(SettingsStore.others, list(true), list(true)) && !ask(SettingsStore.others, list(true), list(false)) && !ask(SettingsStore.others, nil, list(nil)))
        #expect(!ask("history.on", false, true))
    }
    /// Before a yes the owner reads that passwords go too and that copies stay, in every language. Nothing still says that this cannot be done.
    @Test func whatGoesAndWhatStaysIsSaidInEveryLanguage() throws {
        for (code, password, stay) in [("en-GB", "passwords", "stay"), ("zh-Hans", "密码", "保留"), ("ja", "パスワード", "残ります")] {
            let t = try LanguageTests.texts(LanguageTests.folder.appending(path: code + ".xcstrings"))
            #expect(t["Sharing.whole"]?[""]?.contains(password) == true && t["Sharing.stays"]?[""]?.contains(stay) == true, "\(code)")
            let what = try #require(t["Field.macs.share_chats.what"]?[""]); for old in ["Not available", "暂不可用", "利用できません"] { #expect(!what.contains(old), "\(code): \(what)") }
        }
    }

    // MARK: What is sent
    @Test func onlyTheTickedMacsAreSentAndOffNeedsNothingElse() async throws {
        let h = try Helper([SettingsPreview.mini, SettingsPreview.air]); defer { h.stop() }
        h.share(["mini", "air"]); let s = h.store(); await s.reload()      // both chosen once before
        #expect(await s.startSharing([Self.mini])); var sent = try #require(h.sent.last)
        #expect(sent["values"]?[SettingsStore.sharing] == true && sent["if_revision"] != nil && Self.ticks(sent) == ["mini": true, "air": false])
        #expect(s.sharesChats && s.sharedWith == ["mini"])
        #expect(await s.stopSharing()); sent = try #require(h.sent.last); #expect(sent["values"] == .object([SettingsStore.sharing: false]) && sent["if_revision"] == nil)
        #expect(!s.sharesChats && s.chatSharing(Self.mini).state == .off)
    }
    @Test func nobodyTickedOrAnotherMacUnderThatNameSendsNothing() async throws {
        let h = try Helper([SettingsPreview.mini]); defer { h.stop() }; let s = h.store(); await s.reload(); let key = SettingsStore.key(SettingsStore.sharing)
        #expect(await !s.startSharing([]))
        var other = Self.mini; other.uuid = "11111111-1111-1111-1111-111111111111"; #expect(await !s.startSharing([other])); #expect(s.problems[key]?.message == SettingsWords.macListChanged)
        #expect(await !s.startSharing([Self.mini, Self.air]) && h.sent.isEmpty)
    }
    /// The switch of one Mac says nothing about the others, and with the last one off sharing is off too.
    @Test func oneMacLessLeavesTheOthersAsTheyAre() async throws {
        let h = try Helper([SettingsPreview.mini, SettingsPreview.air]); defer { h.stop() }; h.on = true; h.share(["mini", "air"]); let s = h.store(); await s.reload()
        await s.copyChats(Self.air, false); var sent = try #require(h.sent.last); #expect(Self.ticks(sent) == ["mini": true, "air": false] && sent["values"]?[SettingsStore.sharing] == nil)
        await s.copyChats(Self.mini, false); sent = try #require(h.sent.last); #expect(Self.ticks(sent) == ["mini": false, "air": false] && sent["values"]?[SettingsStore.sharing] == false)
        // An older list says nothing about sharing, so nothing is said for the others.
        h.silent = true; await s.copyChats(Self.mini, false); sent = try #require(h.sent.last); #expect(Self.ticks(sent) == ["mini": false])
    }
    private static func ticks(_ sent: [String: JSONValue]) -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: (sent["values"]?[SettingsStore.others]?.items ?? []).compactMap { m in m["id"]?.string.flatMap { i in m["shareChats"]?.bool.map { (i, $0) } } })
    }
}
/// A made-up helper that keeps the two choices as the real one does: what it was sent is what it says next.
private final class Helper: @unchecked Sendable {
    private let lock = NSLock(), peers: [PeerSpec], path = NSTemporaryDirectory() + "share\(UInt32.random(in: 0 ... .max)).s", report: SetupReport
    private var server: TinyHelper?, isOn = false, with: Set<String> = [], isSilent = false, all: [[String: JSONValue]] = []
    var on: Bool { get { lock.withLock { isOn } } set { lock.withLock { isOn = newValue } } }
    var silent: Bool { get { lock.withLock { isSilent } } set { lock.withLock { isSilent = newValue } } }
    var sent: [[String: JSONValue]] { lock.withLock { all } }
    func share(_ ids: Set<String>) { lock.withLock { with = ids } }
    @MainActor init(_ peers: [PeerSpec]) throws { self.peers = peers; report = SettingsPreview.first.report!; server = try TinyHelper(path) { [weak self] r in self?.answer(r) ?? Answer(req: r.id) } }
    func stop() { server?.stop() }
    @MainActor func store() -> SettingsStore { SettingsStore(model: AppModel(socket: path)) }
    private func answer(_ r: Request) -> Answer {
        lock.withLock {
            switch r.verb {
            case "config": var c = Config(macID: "pro", macTitle: "Pro"); c.peers = peers; return Answer(req: r.id, data: Wire.value(c))
            case "setup":
                var p = report; p.revision = "r\(all.count)"
                for i in p.fields.indices {
                    if p.fields[i].id == SettingsStore.sharing { p.fields[i].value = .bool(isOn) }
                    if p.fields[i].id == SettingsStore.others { p.fields[i].value = .array(peers.map { SettingsStore.entry($0, copies: isSilent ? nil : with.contains($0.id)) }) }
                }
                return Answer(req: r.id, data: Wire.value(p))
            case "setup-set":
                all.append(r.args)
                if let v = r.args["values"]?[SettingsStore.sharing]?.bool { isOn = v }
                for m in r.args["values"]?[SettingsStore.others]?.items ?? [] { if let id = m["id"]?.string, let v = m["shareChats"]?.bool { if v { with.insert(id) } else { with.remove(id) } } }
                return Answer(req: r.id)
            case "snapshot": return Answer(req: r.id, data: Wire.value(FleetSnapshot(me: "pro", macs: [MacSnapshot(id: "pro", title: "Pro")], accounts: [], needs: [], events: [])))
            default: return Answer(req: r.id)
            }
        }
    }
}
