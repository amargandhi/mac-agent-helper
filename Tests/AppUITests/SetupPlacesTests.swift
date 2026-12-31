import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// The page that matters: where the chats go, on one Mac and on three, and what the other Macs are asked.
@Suite(.serialized) @MainActor struct SetupPlacesTests {
    private static let ssd = "/Volumes/Shuttle/AgentHelper", nas = "/Volumes/Archive/AgentHelper", own = "/Users/me/Library/AgentHelper/AgentHistory"
    private let work = PreviewData.drive("d1", "Shuttle", "Work SSD", .external, 2000, 424, .ssd), unas = PreviewData.drive("net:unas/drive", "Archive", "UNAS", .network, 24000, 11200), disk = PreviewData.drive("d0", "Macintosh HD", nil, .internal, 994, 20)
    private var r: SetupReport { SettingsPreview.three.report! }
    private var far: SetupReport { SettingsPreview.far()["mini"]! }
    private func draft(_ s: KeepShape, _ f: (inout SetupDraft) -> Void = { _ in }) -> SetupDraft { var d = SetupDraft(); d.noting(.history, r); d.keeps = true; d.shape = s; f(&d); return d }

    // MARK: What is sent
    @Test func eachWayGivesItsSettings() {
        #expect(draft(.each) { $0.place = Self.ssd }.values(.history, r) == ["history.on": true, "history.place": .string(Self.ssd)])
        #expect(draft(.one) { $0.shared = Self.nas; $0.everyHours = 24 }.values(.history, r) == ["history.on": true, "history.place": .string(Self.nas), "history.every_h": 24])
        #expect(draft(.each) { $0.place = Self.ssd; $0.everyHours = 0 }.values(.history, r)["history.every_h"] == 0)
        #expect(draft(.one) { $0.shared = Self.nas; $0.keeps = false }.values(.history, r) == ["history.on": false])
        #expect(SetupDraft().values(.history, r).isEmpty)      // looked at only: saving stays as it is
        #expect(draft(.one).problem(.history, r) == SettingsWords.chooseCopies && draft(.one) { $0.shared = Self.nas }.problem(.history, r) == nil)
    }
    @Test func goingBackAndForthLosesNothing() throws {
        var d = draft(.each) { $0.place = Self.ssd; $0.far["mini"] = "/Volumes/Archive/AgentHistory" }
        d.shape = .one; #expect(d.place(r) == nil); d.shared = Self.nas; #expect(d.place(r) == Self.nas)
        d.keeps = false; d.shape = .each; d.keeps = true; #expect(d.place(r) == Self.ssd && d.far["mini"] == "/Volumes/Archive/AgentHistory"); d.shape = .one; #expect(d.place(r) == Self.nas)
        #expect(try JSONDecoder().decode(SetupDraft.self, from: JSONEncoder().encode(d)) == d)
    }
    @Test func aReserveDoesNotChangeTheFreeSpaceShown() throws {
        let gb: Int64 = 1_000_000_000, need = 12 * gb
        let facts = PlacesFacts(guide: SetupGuide(memory: nil), store: SettingsStore(model: AppModel.preview(.calm)), r: r)
        for minimum in [15 * gb, 5 * gb] {
            var place = Spot(value: Self.own, kind: .internal, title: nil, drive: nil, medium: nil, free: 9 * gb, floor: minimum)
            #expect(facts.isShut(place, need: need))
            let detail = try #require(facts.detail(place, need: need))
            for amount in [9 * gb, minimum, need] { #expect(detail.contains(Figures.bytes(amount))) }
            #expect(!detail.contains(Figures.bytes(Int64(0))))
            place.free = minimum + need
            #expect(!facts.isShut(place, need: need))
        }
    }

    @Test func thePlacesAreOneForEachDrive() throws {
        let all = Spot.all(r, [disk, work, unas]); #expect(all.map(\.kind) == [.network, .external, .internal] && all.map(\.title) == ["UNAS", "Work SSD", nil])
        #expect(all[1].isSmall(for: 500_000_000_000) && !all[1].isSmall(for: 21_000_000_000) && !all[1].isSmall(for: nil))
        // Named by hand, it comes along, and its drive is not listed twice.
        let mine = Spot.all(r, [disk, work, unas], also: "/Volumes/Shuttle/Mine"); #expect(mine.count == 3 && mine.contains { $0.value == "/Volumes/Shuttle/Mine" && $0.kind == .external })
        #expect(Spot.all(nil, [disk]).isEmpty)
    }
    /// The same folder, found where that Mac has the drive. A drive it does not have is never sent to it.
    @Test func anotherMacIsAskedForWhatItCanReach() throws {
        let spot = try #require(Spot.all(r, [disk, work, unas]).first { $0.kind == .network }), d = draft(.one) { $0.shared = Self.nas }
        var there = unas; there.mountPath = "/Volumes/Archive-1"
        #expect(d.far("mini", r, there: far, spot: spot, drives: [disk, there]) == .ask(["history.on": true, "history.place": "/Volumes/Archive-1/AgentHelper", "history.every_h": 6]))
        #expect(d.far("mini", r, there: far, spot: spot, drives: [disk]) == .unreached); #expect(d.far("mini", r, there: nil, spot: spot, drives: [disk, there]) == .unread)
        // An SSD on this Mac is no place for another one.
        let mine = try #require(Spot.all(r, [disk, work, unas]).first { $0.kind == .external }); #expect(d.far("mini", r, there: far, spot: mine, drives: [disk, unas]) == .unreached)
        // By itself: its own folder, or the drive chosen for it. Nothing is asked for what is so already.
        #expect(draft(.each) { $0.place = Self.ssd }.far("mini", r, there: far, spot: mine, drives: []) == .ask(["history.on": true, "history.place": .string(Self.own), "history.every_h": 6]))
        var same = far; for (id, v) in ["history.on": JSONValue.bool(true), "history.place": .string(Self.own), "history.every_h": 6] { same.fields[try #require(same.fields.firstIndex { $0.id == id })].value = v }
        #expect(draft(.each) { $0.place = Self.ssd }.far("mini", r, there: same, spot: mine, drives: []) == .same); #expect(draft(.each) { $0.keeps = false }.far("mini", r, there: far, spot: mine, drives: []) == .same)
    }
    /// The mini mounted the NAS by its Bonjour name, this Mac by its address: the same share, so it can reach it. 30 December 2026.
    @Test func theSameShareByAnotherNameIsReached() throws {
        let spot = try #require(Spot.all(r, [disk, work, unas]).first { $0.kind == .network }), d = draft(.one) { $0.shared = Self.nas }
        var there = PreviewData.drive("net:nas-1._smb._tcp.local/DRIVE", "Archive", nil, .network, 24000, 11200); there.mountPath = "/Volumes/Archive-1"
        #expect(spot.path(on: [disk, there]) == "/Volumes/Archive-1/AgentHelper")
        #expect(d.far("mini", r, there: far, spot: spot, drives: [disk, there]) == .ask(["history.on": true, "history.place": "/Volumes/Archive-1/AgentHelper", "history.every_h": 6]))
        // Another share on the same NAS is not it. Two shares of that name there, and it cannot be told which.
        let other = PreviewData.drive("net:unas/media", "Media", nil, .network, 24000, 11200)
        #expect(spot.path(on: [disk, other]) == nil && d.far("mini", r, there: far, spot: spot, drives: [disk, other]) == .unreached)
        var twin = PreviewData.drive("net:192.0.2.9/drive", "drive", nil, .network, 24000, 50); twin.mountPath = "/Volumes/drive-2"
        #expect(spot.path(on: [disk, there, twin]) == nil)
        // Found in review: another server with a share of that name and another size is another drive, so nothing is asked of that Mac.
        var elsewhere = PreviewData.drive("net:nas-2.local/drive", "drive", nil, .network, 100, 50); elsewhere.mountPath = "/Volumes/drive"
        #expect(spot.path(on: [disk, elsewhere]) == nil && d.far("mini", r, there: far, spot: spot, drives: [disk, elsewhere]) == .unreached)
        // A drive on that Mac's own disk with the same last word is not a share.
        #expect(spot.path(on: [PreviewData.drive("drive", "drive", nil, .external, 100, 50)]) == nil)
    }
    /// On the storage page that NAS is one drive open on both Macs, not two.
    @Test func theSameShareByAnotherNameIsOneDriveOnTheStoragePage() {
        let bonjour = PreviewData.drive("net:nas-1._smb._tcp.local/DRIVE", "Archive", nil, .network, 24000, 11200), media = PreviewData.drive("net:unas/media", "Media", nil, .network, 24000, 11200)
        let now = Date(), f = FleetSnapshot(me: "pro", macs: [MacSnapshot(id: "pro", title: "Pro", takenAt: now, drives: [disk, unas, media]), MacSnapshot(id: "mini", title: "Mini", takenAt: now, drives: [disk, bonjour])], accounts: [], needs: [], events: [])
        #expect(StoragePicture.shared(PanelFacts(f, now: now), now).map(\.id) == ["net|net:unas/drive", "net|net:unas/media"])
    }

    // MARK: Finish
    /// This Mac's settings, as the helper has them after each change.
    private final class Mine: @unchecked Sendable { private let l = NSLock(); private var r: SetupReport; init(_ r: SetupReport) { self.r = r }
        var now: SetupReport { l.withLock { r } }
        func set(_ v: [String: JSONValue]) { l.withLock { for (id, x) in v { if let i = r.fields.firstIndex(where: { $0.id == id }) { r.fields[i].value = x; r.fields[i].by = .person } } } } }
    /// Which Macs answer now.
    private final class Away: @unchecked Sendable { private let l = NSLock(); private var s: Set<String>; init(_ s: Set<String>) { self.s = s }; var now: Set<String> { get { l.withLock { s } } set { l.withLock { s = newValue } } } }
    private final class Seen: @unchecked Sendable { private let l = NSLock(); private var r: [Request] = []; func add(_ x: Request) { l.withLock { r.append(x) } }; var sets: [[String: JSONValue]] { l.withLock { r.filter { $0.verb == "setup-set" }.map(\.args) } }; var adds: Int { l.withLock { r.count { $0.verb == "peer-add" } } }; func all(_ verb: String) -> [[String: JSONValue]] { l.withLock { r.filter { $0.verb == verb }.map(\.args) } }; var names: [Request] { l.withLock { r.filter { $0.verb == "organise" } } } }
    private func bench(_ peers: [PeerSpec], away: Away = Away([])) async throws -> (TinyHelper, Seen, SettingsStore) {
        let seen = Seen(), path = NSTemporaryDirectory() + "places\(UUID().uuidString.prefix(6)).s", mine = Mine(r), others = SettingsPreview.far(); var c = Config(macID: "pro", macTitle: "Pro"); c.peers = peers; let config = c; var f = PreviewData.fleet(needs: false); if let i = f.macs.firstIndex(where: { $0.id == "mini" }) { f.macs[i].drives.append(unas) }; let fleet = f      // the mini reaches the NAS, the Air does not
        let server = try TinyHelper(path) { q in
            seen.add(q); if q.verb == "setup-set", q.args["action"] == "set", q.args["on"] == nil, case .object(let v)? = q.args["values"] { mine.set(v) }; let on = q.args["on"]?.string
            if let on, away.now.contains(on) { return Answer(req: q.id, outcome: .notDone, error: Failure(.peerDown, "No reply.")) }
            return switch q.verb {
            case "config": Answer(req: q.id, data: Wire.value(config))
            case "setup": Answer(req: q.id, data: Wire.value(on.flatMap { others[$0] } ?? mine.now))
            case "snapshot": Answer(req: q.id, data: Wire.value(fleet))
            default: Answer(req: q.id)
            }
        }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload(); await s.model.refresh(); return (server, seen, s)
    }
    /// This Mac is set by the click. Each other one is asked, once, and answers on its own screen.
    @Test func threeMacsAreAskedOnce() async throws {
        let (server, seen, s) = try await bench([SettingsPreview.mini, SettingsPreview.air]); defer { server.stop() }
        let g = SetupGuide(memory: nil); g.begin(s); #expect(g.steps == [.macs, .history, .access]); await g.loadFar(s); #expect(Set(g.farReports.keys) == ["mini", "air"])
        g.change(.history, s) { $0.keeps = true; $0.shape = .one; $0.shared = Self.nas }
        #expect(g.far("mini", s) != .unreached && g.far("air", s) == .unreached)
        #expect(await !g.finish(s)); #expect(g.asked == ["mini": true, "air": false] && g.page == .done)       // one could not be asked, so that is said
        let sets = seen.sets; #expect(sets.map { $0["action"] } == ["set", "done", "ask"] && sets[0]["on"] == nil && sets[2]["on"] == "mini" && sets[2]["values"]?["history.on"] == true && sets[2]["values"]?["history.place"] == .string(Self.nas))
    }
    /// It answered once and went away: it is not shown awake. One that is not on the list yet goes by its own answer.
    @Test func onlyAMacThatAnswersNowIsAwake() async throws {
        let (server, _, s) = try await bench([SettingsPreview.mini, SettingsPreview.air, PeerSpec(id: "studio", title: "Studio", hosts: ["studio"])]); defer { server.stop() }
        let g = SetupGuide(memory: nil); g.begin(s); await g.loadFar(s); #expect(g.farReports["air"] != nil && g.farReports["studio"] != nil)
        #expect(g.isAwake("pro", s) && g.isAwake("mini", s) && !g.isAwake("air", s) && g.isAwake("studio", s) && !g.isAwake("else", s))
        s.model.connection = .down("The helper is not running."); #expect(!g.isAwake("pro", s) && !g.isAwake("mini", s))
    }
    @Test func aMacThatIsAwayIsNamed() async throws {
        let (server, seen, s) = try await bench([SettingsPreview.mini], away: Away(["mini"])); defer { server.stop() }
        let g = SetupGuide(memory: nil); g.begin(s); g.change(.history, s) { $0.keeps = true; $0.shape = .each; $0.place = Self.ssd }; #expect(await !g.finish(s)); #expect(g.asked == ["mini": false] && seen.sets.count == 2)
    }
    /// The window is closed, and the Mac answers an hour later: the app asks it then, once.
    @Test func aMacThatComesBackIsAskedLater() async throws {
        let away = Away(["mini"]), (server, seen, s) = try await bench([SettingsPreview.mini], away: away), name = "far-\(UUID().uuidString)", m = try #require(UserDefaults(suiteName: name)); defer { server.stop(); m.removePersistentDomain(forName: name) }
        do { let g = SetupGuide(memory: nil, asks: FarAsks(memory: m)); g.begin(s); g.change(.history, s) { $0.keeps = true; $0.shape = .each; $0.place = Self.ssd }; await g.finish(s) }
        let later = FarAsks(memory: m); #expect(later.wish?.waits == ["mini"]); #expect(await later.look(s) == ["mini": false] && seen.sets.count == 2)
        away.now = []; #expect(await later.look(s) == ["mini": true]); #expect(seen.sets.count == 3 && seen.sets[2]["action"] == "ask" && seen.sets[2]["values"]?["history.place"] == .string(Self.own))
        #expect(later.wish == nil && FarAsks(memory: m).wish == nil); #expect(await later.look(s).isEmpty && seen.sets.count == 3)
    }
    /// Chosen otherwise in the meantime, or two weeks old: nobody is asked for it any more.
    @Test func anOldWishIsDropped() async throws {
        let (server, seen, s) = try await bench([SettingsPreview.mini], away: Away(["mini"])); defer { server.stop() }
        func wish() async -> FarAsks { let f = FarAsks(memory: nil), g = SetupGuide(memory: nil, asks: f); g.begin(s); g.change(.history, s) { $0.keeps = true; $0.shape = .each; $0.place = Self.ssd }; await g.finish(s); return f }
        let a = await wish(); #expect(a.wish != nil); #expect(await a.look(s, now: Date().addingTimeInterval(FarWish.lasts + 60)).isEmpty && a.wish == nil)
        let b = await wish(); #expect(b.wish != nil); _ = try await s.ask("setup-set", ["action": "set", "values": .object(["history.on": false])]); await s.loadReport(); #expect(await b.look(s).isEmpty && b.wish == nil)
        #expect(!seen.sets.contains { $0["action"] == "ask" })
    }
    /// Its switch was missing when the window closed. Once its helper runs it is put on the list, and asked.
    @Test func aMacWaitingForItsSwitchIsAddedLater() async throws {
        let (server, seen, s) = try await bench([]), f = FarAsks(memory: nil), held = InstallProgress([.ended(InstallResult(outcome: .waiting, seconds: 1))]); defer { server.stop() }
        var d = draft(.each) { $0.place = Self.ssd }.settled(r); d.far = [:]; #expect(held.isWaiting)
        _ = try await s.ask("setup-set", ["action": "set", "values": .object(["history.on": true, "history.place": .string(Self.ssd), "history.every_h": 6])]); await s.loadReport()
        f.keep(FarWish(draft: d, spot: nil, waits: ["mini"], adding: [SettingsPreview.mini])); f.isInstalling = true; await f.look(s); #expect(f.wish?.adding.count == 1 && seen.adds == 0)      // the window does it itself
        f.isInstalling = false; await f.look(s); #expect(f.wish?.adding.isEmpty == true && f.wish?.waits == ["mini"] && seen.adds == 1)
    }

    // MARK: What is proposed
    @Test func aPlaceEveryMacCanWriteToIsProposed() {
        var small = unas, shut = unas; small.freeBytes = 1_000_000_000; shut.readOnly = true; let need: Int64 = 21_000_000_000, roomy = PreviewData.drive("d0", "Macintosh HD", nil, .internal, 994, 400)
        func p(_ mine: [DriveInfo], _ others: [[DriveInfo]?]) -> Proposal? { SetupDraft.proposal(r, mine, need: need, others: others) }
        #expect(p([roomy, work, unas], [[disk, unas], [unas]]) == Proposal(shape: .one, place: Self.nas)); #expect(p([roomy, work, unas], [[unas], nil])?.shape == .one)      // one that has not answered yet is asked later
        for others in [[[disk, unas], [disk]], [[shut]]] as [[[DriveInfo]?]] { #expect(p([roomy, work, unas], others)?.shape == .each) }                                          // one cannot
        for bad in [small, shut] { #expect(p([roomy, work, bad], [[unas]])?.shape == .each) }
        #expect(p([roomy, work, unas], [])?.shape == .each && Spot.all(r, [roomy, work, unas]).first { $0.value == p([roomy, work, unas], [])?.place }?.kind == .internal)     // one Mac: its own folder
        var d = SetupDraft(); d.take(Proposal(shape: .one, place: Self.nas)); #expect(d.values(.history, r)["history.place"] == .string(Self.nas) && d.keeps == true)
    }
    /// Shown, and nothing more: only the button chooses it.
    @Test func aProposalChangesNothing() async throws {
        let (server, seen, s) = try await bench([]); defer { server.stop() }
        let g = SetupGuide(memory: nil); g.begin(s); #expect(g.proposal(s) != nil && !g.hasChanges); #expect(await g.finish(s)); #expect(seen.sets.map { $0["action"] } == ["done"])
    }
    /// Nothing about the chats was touched, so no other Mac hears of it.
    @Test func nothingChosenAsksNobody() async throws {
        let (server, seen, s) = try await bench([SettingsPreview.mini]); defer { server.stop() }
        let g = SetupGuide(memory: nil); g.begin(s); #expect(await g.finish(s)); #expect(seen.sets.map { $0["action"] } == ["done"] && g.asked.isEmpty)
    }

    // MARK: Names
    @Test func aNameIsKeptUntilTheMacAnswers() async throws {
        let (server, seen, s) = try await bench([SettingsPreview.mini]); defer { server.stop() }
        let g = SetupGuide(memory: nil); g.begin(s); g.add("studio", s); #expect(await g.rename("studio", to: "Edit Room", s)); #expect(g.title(g.known[0]) == "Edit Room" && seen.names.isEmpty)
        #expect(await !g.rename("studio", to: "MINI", s)); #expect(g.taken == "studio" && g.title(g.known[0]) == "Edit Room")      // another Mac has it
        #expect(await g.rename("studio", to: "", s)); #expect(g.taken == nil && g.title(g.known[0]) == "studio")                    // empty: as it was found
        #expect(await g.rename("mini", to: "Desk", s)); #expect(await g.rename("pro", to: "Lap", s)); #expect(seen.names.count == 2)
    }
    @Test func aNameGivenDuringTheInstallGoesAlong() async throws {
        let (server, seen, s) = try await bench([]); defer { server.stop() }
        let g = SetupGuide(memory: nil, others: InstallGuide(start: { _ in InstallRun.made(up: [.ended(InstallResult(outcome: .installed, seconds: 1))]) })); g.begin(s); g.add("studio", s)
        #expect(await g.rename("studio", to: "Edit Room", s)); await g.install(s); #expect(g.others.isDone("studio")); #expect(seen.all("peer-add").last?["title"] == "Edit Room")
    }
    /// Installed there, and macOS holds the helper back: no failure, not installed a second time, and on the list once it answers.
    @Test func aMacWaitingForItsSwitchJoinsLater() async throws {
        let (server, seen, s) = try await bench([]); defer { server.stop() }
        var starts = 0; let held = InstallFailure(reason: .loginItems, message: "x", fix: "y")
        let g = SetupGuide(memory: nil, others: InstallGuide(start: { _ in starts += 1; return InstallRun.made(up: [.ended(InstallResult(outcome: .waiting, seconds: 1, failure: held))]) })); g.begin(s); g.add("studio", s); await g.install(s)
        #expect(g.isComing("studio") && !g.others.isDone("studio") && g.toInstall(s).isEmpty && g.wanted(s).map(\.id) == ["studio"] && seen.all("peer-add").isEmpty)
        await g.lookAgain(s); #expect(g.others.isDone("studio") && starts == 1 && seen.all("peer-add").count == 1); await g.lookAgain(s); #expect(seen.all("peer-add").count == 1)
    }

    // MARK: Words and pictures
    @Test func theLastLineSaysWhereAndWhen() throws {
        let c = Calendar.current, noon = try #require(c.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 12, minute: 5)))
        #expect(SetupGuide.nextSave(6, noon) == c.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 18)) && SetupGuide.nextSave(24, noon) == c.date(from: DateComponents(year: 2026, month: 12, day: 28)) && SetupGuide.nextSave(0, noon) == nil)
        var plan = HistoryPlan(); plan.hours = 6; #expect(SetupGuide.nextSave(6, noon) == plan.slot(after: noon))
        let s = SettingsStore(model: .preview(.calm), preview: .three); func words(_ d: SetupDraft) -> String? { SetupGuide(page: .ask(.access), draft: d).promise(s, noon) }
        #expect(words(draft(.one) { $0.shared = Self.nas })?.contains("UNAS") == true); #expect(words(draft(.one) { $0.shared = Self.nas; $0.everyHours = 0 }) == SetupWord.finishAsked(SetupWord.inFolder("UNAS", "AgentHelper"))); #expect(words(SetupDraft()) == SetupWord.finishNone)
    }
    @Test func aNewMacStartsAtRunTasks() { #expect(SettingsPreview.first.report?.access.level == "tasks" && SettingsPreview.upgraded.report?.access.level == "today") }
    @Test func onlyWhatMacOSLeavesIsLeft() {
        func left(_ f: (inout SettingsPreview) -> Void) -> SettingsStore { var p = SettingsPreview.agent; f(&p); return SettingsStore(model: .preview(.calm), preview: p) }
        #expect(LeftToPerson.isNeeded(left { $0.helperBlocked = true })); #expect(LeftToPerson.isNeeded(left { $0.alerts = .notAsked })); #expect(!LeftToPerson.isNeeded(left { $0.alerts = .on }))
        let s = SettingsStore(model: .preview(.calm), preview: .first); #expect(!LeftToPerson.wantsAlerts(s) && !LeftToPerson.isNeeded(s))      // not wanted, so not asked for
    }
    /// The picture says for whoever cannot see it that every Mac copies its own chats and the originals stay.
    @Test func thePictureIsSpoken() { for t in [SetupWord.spokenEach("Pro and mini"), SetupWord.spokenOne("Pro and mini", "UNAS"), SetupWord.spokenSingle("Pro", "UNAS")] { #expect(t.contains("original") && t.contains("Pro")) } }
}
