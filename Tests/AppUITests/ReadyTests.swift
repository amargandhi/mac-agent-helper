import Foundation
import Testing
@testable import AppUI
import HelperCore
import HelperFacts

/// "Ready for agents": the same four words and the same reason in the menu and in the main window.
@MainActor struct ReadyTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func mac(_ a: Room.Answer, _ why: [Room.Reason] = [], free: Int64 = 90, online: Bool = true, _ change: (inout MacSnapshot) -> Void = { _ in }) -> (panel: PanelPicture.Mac, window: MacNow) {
        var h = HostStats(cpuPercent: 10, load1: 1, cores: 10, memoryUsedPercent: 40, memoryPressure: "normal", onBattery: false, batteryPercent: nil, ownerIdleSeconds: nil); h.readings = MacReadings(at: Self.now, room: Room(answer: a, reasons: why, since: Self.now))
        var m = MacSnapshot(id: "pro", title: "Pro", takenAt: Self.now, host: h, drives: [DriveInfo(id: "d", name: "Macintosh HD", kind: .internal, mountPath: "/", totalBytes: 500_000_000_000, freeBytes: free * 1_000_000_000, keepFreeBytes: 15_000_000_000)], network: NetworkInfo(online: online, interface: "Wi-Fi", vpnActive: false, unasReachable: nil))
        change(&m); let f = FleetSnapshot(me: "me", macs: [MacSnapshot(id: "me", title: "Me", takenAt: Self.now), m], accounts: [], needs: [], events: []), p = PanelFacts(f, now: Self.now)
        return (p.mac(m), MacNow(m, DashFacts(p)))
    }
    @Test func theFourWordsAreTheSame() {
        #expect([Room.Answer.yes, .tight, .no, .unknown].map(\.title) == ["Ready", "Limited", "Unavailable", "Unknown"] && PanelWords.roomForAnother == "Ready for agents")
        for a in [Room.Answer.yes, .tight, .no, .unknown] { let x = mac(a, a == .yes ? [] : [.init(what: "heat", text: "hot", said: Said("room.heat.hot"))]); #expect(x.panel.word == a.title && x.window.word == a.title && x.window.answer == a && x.panel.why == (a == .yes ? nil : "Running hot") && x.window.why == x.panel.why) }
        let want = [("zh-Hans", ["就绪", "受限", "不可用", "未知"]), ("ja", ["実行可能", "制限あり", "利用不可", "不明"])]
        for (l, words) in want { #expect(["yes", "tight", "no", "unknown"].map { Language(l).text("Helper.room.\($0)", []) ?? "" } == words) }
    }
    @Test func theDiskMinimumStopsItInBoth() { let x = mac(.yes, free: 3); #expect(x.panel.word == "Unavailable" && x.panel.why == "Disk below minimum" && x.panel.reason?.hasPrefix("3") == true && x.panel.reason?.contains("15 GB") == true, "\(x.panel.reason ?? "")"); #expect(x.window.answer == .no && x.window.why == "Disk below minimum" && x.window.steps == 3) }
    @Test func aSlowDiskIsShownInTheMainWindow() { let x = mac(.tight, [.init(what: "disk", text: "disk slow to answer, 22 ms each time", said: Said("room.disk.slow", .count(22)))]); #expect(x.window.word == "Limited" && x.window.why == "Slow disk" && x.window.reason?.contains("22") == true && x.panel.why == "Slow disk"); #expect(mac(.tight, [.init(what: "disk", text: "x", said: Said("room.disk.filling", .seconds(4000)))]).window.why == "Disk nearing minimum") }
    @Test func withoutANetworkItIsUnavailable() { let x = mac(.yes, online: false); #expect(x.panel.space == .noNetwork && x.panel.word == "Unavailable" && x.panel.why == "Offline" && x.window.answer == .no && x.window.why == "Offline") }
    @Test func oneThatIsAwayIsUnknownWithItsDate() {
        let x = mac(.yes) { $0.state = .lastKnown; $0.takenAt = Self.now.addingTimeInterval(-7200); var n = MailNote(at: Self.now.addingTimeInterval(-600)); n.room = .yes; $0.mail = MailSeen(note: n, arrived: Self.now) }
        #expect(x.panel.word == "Unknown" && x.panel.why == x.panel.seen && x.panel.why != nil && x.window.answer == .unknown && x.window.steps == nil && x.window.word == "Unknown" && !x.window.way.isEmpty)
    }
    @Test func everyReasonHasShortWords() {
        for r in ReadyReason.allCases { for l in ["en-GB", "zh-Hans", "ja"] { let t = Language(l).text("Ready.\(r.rawValue)", []); #expect(t?.isEmpty == false && t!.count <= 26, "\(l) \(r)") } }
        for (what, code, short) in [("memory", "room.memory.critical", ReadyReason.memory), ("memory", "room.memory.easing", .easing), ("memory", "room.memory.was", .noReading), ("swap", "room.swap", .swap), ("swap", "room.better.swap", .easing), ("processor", "room.queue", .queue), ("processor", "room.processor", .busy), ("processor", "room.load.unread", .noReading), ("battery", "room.battery", .battery), ("power", "room.power", .lowPower), ("simulator", "room.simulator.starting", .simulator), ("limits", "room.files", .limits), ("disk_space", "room.disk.unread", .noReading), ("heat", "room.noReading.heat", .noReading)] { #expect(ReadyReason(.init(what: what, text: "x", said: Said(code))) == short, "\(code)") }
        #expect(ReadyReason(.init(what: "moon", text: "x")) == nil && Room.Reason(what: "moon", text: "the moon is full").short == "the moon is full")
    }
}
