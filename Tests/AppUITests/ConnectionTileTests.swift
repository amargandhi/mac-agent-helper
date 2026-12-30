import AppKit
import Testing
import HelperCore
@testable import AppUI

@MainActor struct ConnectionTileTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private func mac(_ id: String, _ c: Connection?) -> MacSnapshot { var m = MacSnapshot(id: id, title: id, takenAt: now); m.network = NetworkInfo(online: true, interface: "Wi-Fi", vpnActive: false, unasReachable: nil); m.network!.connection = c; return m }

    @Test func livePicturesUseOnlyTheirOwnReadingsAndRememberEachTab() throws {
        let all = DashPreview.macsLive.store(at: now), one = DashPreview.macLive.store(at: now)
        #expect(all.model.isPreview && all.macs.tabs.count == 3 && all.macs.look == nil)
        #expect(all.model.busyPeriods[""] == 0 && all.model.liveWindows.count == 2)
        #expect(all.model.liveWindows["air"] == nil)
        #expect(one.macs.look?.id == "pro" && one.macs.tabs.count == 1 && one.model.liveWindows.count == 1)
        #expect(one.model.busyPeriods["pro"] == 0)
        all.model.rememberBusy(24, for: "pro")
        #expect(all.model.busyPeriods[""] == 0 && all.model.busyPeriods["pro"] == 24)
        let mini = try #require(all.macs.macs.first { $0.id == "mini" })
        let window = try #require(all.model.liveWindows[mini.id])
        let trace = LiveTrace(1, mini, window, .cpu)
        #expect(trace.runs.count == 2)
        #expect(trace.runs.joined().map(\.at) == window.points.map(\.at))
        #expect(trace.runs.joined().map(\.value) == window.points.compactMap { $0.cpu.map(Double.init) })
        #expect(window.cursor == now.timeIntervalSince1970)
    }

    @Test func overviewMatchesTheRunAndKeepsTheOtherRows() throws {
        let s = DashPreview.overviewLive.store(at: now)
        let pro = try #require(s.model.fleet?.macs.first { $0.id == "pro" })
        var runs = pro.agents
        runs[0].load?.mostly = "compiler"
        runs[1].busy = false
        var w = LiveWindow(mac: pro.id)
        w.add(LivePoint(at: now, cpu: nil, memory: nil, gpu: nil, working: runs.count(where: \.isWorking)),
              detail: LiveDetail(runs, connection: nil))
        s.model.liveWindows[pro.id] = w
        let roster = LiveRoster(s.overview, s.model.liveWork, selected: nil)
        #expect(roster.active.first { $0.id == "pro/a" }?.doing.contains("compiler") == true)
        #expect(!roster.active.contains { $0.id == "pro/b" })
        #expect(roster.active.contains { $0.macID == "mini" })
        #expect(roster.new.isEmpty)
    }

    @Test func aMissingDriveDoesNotStopLiveWorkButSleepDoes() throws {
        var peer = mac("mini", nil)
        peer.state = .lastKnown; peer.why = "Drives did not answer."
        let fleet = FleetSnapshot(me: "pro", macs: [mac("pro", nil), peer], accounts: [], needs: [], events: [])
        let model = AppModel(previewFleet: fleet, series: [:])
        let f = try #require(DashFacts(model, now: now))
        let row = MacNow(peer, f)
        #expect(!row.isLive && row.canAskLive)
        for state in [MacLife.State.asleep, .off, .signedOut] {
            peer.life = MacLife(state: state, at: now)
            #expect(!MacNow(peer, f).canAskLive)
        }
    }
    @Test func aMacSaysHowItIsConnectedAndWhatWasMeasured() throws {
        var m = mac("Pro", Connection(.wifi, linkMbps: 1200, signal: .strong, since: now - 7200)); var cd = DriveInfo(id: "cd", name: "CD", kind: .external, mountPath: "/Volumes/CD", totalBytes: 1, freeBytes: 0, keepFreeBytes: 0); cd.readOnly = true
        m.drives = [DriveInfo(id: "d", name: "Shuttle", kind: .external, mountPath: "/Volumes/Shuttle", totalBytes: 9, freeBytes: 5, keepFreeBytes: 1), cd]
        m.speeds = [SpeedResult(id: "t", kind: .mac, at: now - 60, from: "Pro", to: "mini", toTitle: "mini", figures: .init(down: 50_000_000, up: 40_000_000, limit: "ssh"), here: m.network!.connection)]
        let p = try #require(ConnectionPicture(m, others: [m, mac("mini", nil)], now: now)); #expect(p.title == "Wi-Fi" && p.detail?.contains("1.2 Gbps") == true, "\(p.detail ?? "")"); #expect(p.choices.map(\.id) == ["internet", "mac/mini", "drive/d"])
        #expect(p.tests.last(about: "mac/mini")?.id == "t" && p.tests.last(about: "internet") == nil, "each line has its own last test"); #expect(p.tests.first?.title == "To mini" && p.tests.first?.value == "Receive 400 Mbps, send 320 Mbps" && p.tests.first?.detail.contains("Limited by SSH encryption") == true, "\(p.tests.first?.detail ?? "")")
        #expect(ConnectionPicture(mac("old", nil), others: [], now: now) == nil, "an older version said nothing, which is not the same as no connection"); #expect(ConnectionPicture(mac("x", Connection(.none)), others: [], now: now)?.detail == nil)
    }
    @Test func everySymbolIsApples() { for k in [Connection.Kind.wifi, .ethernet, .thunderbolt, .hotspot, .none, .unknown] { #expect(NSImage(systemSymbolName: ConnectionPicture.symbol(k), accessibilityDescription: nil) != nil, "\(k)") } }
    @Test func aTestIsAskedOfTheMacOnShow() {
        let c = ConnectionPicture.Choice(id: "mac/mini", title: "To mini", kind: "mac", to: "mini"); #expect(SpeedAsked(mac: "air", choice: c).args(me: "pro") == ["kind": "mac", "to": "mini", "on": "air"]); #expect(SpeedAsked(mac: "pro", choice: c).args(me: "pro")["on"] == nil)
        #expect(AppModel.patience("speed-test") > 60)
    }
    @Test func theProHasThreeWaysToTheMiniAndCanAskToTestAnother() async throws {
        let s = SettingsStore(model: DashPreview.macsLive.store(at: now).model)
        await s.readSpeedRoutes("pro")
        let ways = try #require(s.speedRoutes["pro"]?.first { $0.to == "mini" }?.routes)
        #expect(ways.map(\.kind) == [.thunderbolt, .ethernet, .wifi])
        #expect(ways.filter(\.inUse).map(\.kind) == [.thunderbolt])
        let c = ConnectionPicture.Choice(id: "mac/mini", title: "To mini", kind: "mac", to: "mini")
        await s.askSpeed("pro", c, over: .ethernet)
        #expect(s.speedAsked?.args(me: "pro") == ["kind": "mac", "to": "mini", "route": "ethernet"])
    }
    @Test func whatIsInTheWayIsAFactAndTheRestIsQuiet() {
        var c = MacCondition(); #expect(MacsPicture.condition(c, now).isEmpty, "unknown is not shown as fine or as wrong"); c.screenLocked = false; #expect(MacsPicture.condition(c, now).isEmpty)
        c.screenLocked = true; c.weakCharge = .init(since: now, from: 62, to: 58); c.macUpdate = "macOS 27.3.1"; c.restartedAt = now - 7200; let f = MacsPicture.condition(c, now); #expect(f.map(\.id) == ["Screen", "Charger", "Last restart", "Update ready"]); #expect(f[1].detail == "Battery fell from 62% to 58% while plugged in" && f[1].level == .fast)
    }
    /// Nothing is measured until the person has read what it uses and presses the second button.
    @Test func aTestIsAskedAboutBeforeItStarts() async throws {
        #expect(DashPage.extras.contains(.speed)); let s = SettingsStore(model: AppModel(previewFleet: FleetSnapshot(me: "pro", macs: [mac("pro", nil)], accounts: [], needs: [], events: []), series: [:])); let c = ConnectionPicture.Choice(id: "internet", title: "Internet", kind: "internet", to: nil)
        await s.startSpeed(); #expect(s.speedAsked == nil && s.notes[SettingsStore.speedKey] == nil); await s.askSpeed("pro", c); #expect(s.speedAsked?.plan?.text.contains("Uses") == true && s.notes[SettingsStore.speedKey] == nil); await s.startSpeed(); #expect(s.speedAsked == nil)
    }
    /// The pictures of past tests: only this thing's, oldest first, no more than fit.
    @Test func pastTestsAreOfOneThingOldestFirst() {
        let all = (0..<20).flatMap { i in [SpeedResult(id: "i\(i)", kind: .internet, at: now - Double(i) * 60, from: "pro", figures: .init(down: 1)), SpeedResult(id: "m\(i)", kind: .mac, at: now - Double(i) * 60, from: "pro", to: "mini", figures: .init(down: 1))] }
        let i = all.about("internet"); #expect(i.count == PastSpeeds.most && i.allSatisfy { $0.kind == .internet } && i.last?.id == "i0" && i.first?.id == "i11"); #expect(all.about("mac/mini").last?.id == "m0" && all.about("mac/air").isEmpty)
    }
    /// What a test uses is said from the codes only when this app has words for all of them. Otherwise the helper's own text stays whole.
    @Test func thePlanIsNeverHalfSaid() {
        var p = SpeedPlan(kind: .drive, seconds: 10, maxBytes: 2, text: "Writes up to 1 GB."); #expect(p.words == "Writes up to 1 GB."); p.said = [Said("room.yes"), Said("speed.plan.not-a-code")]; #expect(p.words == "Writes up to 1 GB.")
        p.said = [Said("room.left", .percent(5))]; #expect(p.words.contains("5%") && !p.words.contains("Writes"))
    }
    /// The tile beside Details says it, so Details does not say it again, except for a Mac that tells no more than the word.
    @Test func theConnectionIsSaidOnce() {
        func shown(_ c: Connection?) -> MacsPicture { var m = mac("pro", c); m.state = .live; let f = FleetSnapshot(me: "pro", macs: [m], accounts: [], needs: [], events: []); let a = AppModel(previewFleet: f, series: [:]); return MacsPicture(DashFacts(a, now: now), chosen: "pro", measure: nil, span: .day, reads: DashReads(model: a), now: now) }
        let new = shown(Connection(.wifi)), old = shown(nil); #expect(new.connection != nil && !new.facts.contains { $0.id == MacsWords.connection }); #expect(old.connection == nil && old.facts.contains { $0.id == MacsWords.connection })
    }
}
