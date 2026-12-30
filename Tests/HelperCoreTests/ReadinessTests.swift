import Foundation
import Testing
@testable import HelperCore

/// One answer to "can agents work on this Mac now", for the menu, the main window, `show`, `show fleet` and `fit`.
struct ReadinessTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static func mac(_ a: Room.Answer?, _ why: [Room.Reason] = [], more: [Room.Reason]? = nil, free: Int64? = 40, online: Bool? = true, load: Double = 1, pressure: String = "normal", _ change: (inout MacSnapshot) -> Void = { _ in }) -> MacSnapshot {
        var h = HostStats(cpuPercent: 10, load1: load, cores: 10, memoryUsedPercent: 40, memoryPressure: pressure, onBattery: false, batteryPercent: nil, ownerIdleSeconds: nil)
        if let a { var room = Room(answer: a, reasons: why, since: now); room.more = more; h.readings = MacReadings(at: now, room: room) }
        var m = MacSnapshot(id: "pro", title: "Pro", takenAt: now, host: h)
        if let free { m.drives = [DriveInfo(id: "d", name: "Macintosh HD", kind: .internal, mountPath: "/", totalBytes: 500_000_000_000, freeBytes: free * 1_000_000_000, keepFreeBytes: 15_000_000_000)] }
        if let online { m.network = NetworkInfo(online: online, interface: "Wi-Fi", vpnActive: false, unasReachable: nil) }
        change(&m); return m
    }
    static func why(_ what: String, _ text: String = "x", severe: Bool? = nil) -> Room.Reason { .init(what: what, text: text, severe: severe) }

    @Test func whatStopsItComesFirstThenWhatIsNotKnownThenWhatLimitsIt() {
        let heat = Self.why("heat", severe: true), swap = Self.why("swap"), unread = Self.why("memory", "memory pressure could not be read")
        func said(_ m: MacSnapshot) -> [String] { [m.readiness.answer.rawValue] + m.readiness.reasons.map(\.what) }
        #expect(said(Self.mac(.yes)) == ["yes"]); #expect(said(Self.mac(.tight, [swap])) == ["tight", "swap"]); #expect(said(Self.mac(.unknown, [unread])) == ["unknown", "memory"])
        #expect(said(Self.mac(.no, [heat, swap], free: 3, online: false)) == ["no", "offline", "disk_space", "heat", "swap"])
        #expect(said(Self.mac(.unknown, [unread], free: 3)) == ["no", "disk_space"], "what is known to stop it needs nothing else"); #expect(said(Self.mac(.no, [heat], free: nil)) == ["no", "heat"])
        #expect(said(Self.mac(.tight, [swap], free: nil)) == ["unknown", "disk_space"], "limited is a promise too"); #expect(Self.mac(.tight, [swap], free: nil).readiness.more == [swap])
        #expect(said(Self.mac(.yes, online: nil)) == ["yes"], "a connection that was not read stops nothing")
        #expect(Self.mac(.tight, [swap], more: [heat]).readiness.more == [heat] && Self.mac(.tight, [swap]).readiness.since == Self.now && Self.mac(.yes, free: 3).readiness.since == nil)
        #expect(Self.mac(.yes, free: 15).readiness.answer == .yes, "exactly the minimum is not below it")
    }
    @Test func aMacThatIsAwayIsUnknownWhateverItSaidBefore() {
        for a in [Room.Answer.yes, .tight, .no] { let r = Self.mac(a, free: 3) { $0.state = .lastKnown; var n = MailNote(at: Self.now); n.room = .yes; $0.mail = MailSeen(note: n, arrived: Self.now) }.readiness; #expect(r.answer == .unknown && r.why == ["no current reading"]) }
    }
    @Test func anEarlierVersionIsJudgedByItsLoadAsBefore() {
        #expect(Self.mac(nil).readiness.answer == .yes); #expect(Self.mac(nil, load: 8).readiness.why == ["it is busy"]); #expect(Self.mac(nil, load: 21).readiness.why == ["it is overloaded"]); #expect(Self.mac(nil, pressure: "critical").readiness.answer == .no)
        #expect(Self.mac(nil, pressure: "warning").readiness.why == ["macOS says memory is short"]); #expect(Self.mac(nil, pressure: "unknown").readiness.answer == .unknown); #expect(Self.mac(nil) { $0.host!.unread = ["load"] }.readiness.answer == .unknown)
    }
    @Test func overloadedHasOneMeaning() {
        func word(_ m: MacSnapshot) -> String { m.host!.busyWord }
        #expect(word(Self.mac(.tight, [Self.why("processor")], load: 24.6)) == "busy", "30 December: 24.6 on ten cores, 72% busy"); #expect(word(Self.mac(.yes, load: 60)) == "busy" && word(Self.mac(.yes)) == "quiet")
        for what in ["processor", "memory", "swap"] { #expect(word(Self.mac(.no, [Self.why(what, severe: true)])) == "overloaded") }
        for what in ["battery", "heat", "limits"] { #expect(word(Self.mac(.no, [Self.why(what, severe: true), Self.why("processor")])) == "quiet") }
        #expect(word(Self.mac(.no, [Self.why("heat", severe: true), Self.why("swap", severe: true)])) == "overloaded"); #expect(word(Self.mac(.yes, free: 3)) == "quiet", "a full disk is not a load")
        // From an earlier version nothing is marked. The first reason decided, and how little memory was left was one of them.
        #expect(word(Self.mac(.no, [Self.why("processor")])) == "overloaded" && word(Self.mac(.no, [Self.why("battery"), Self.why("memory")])) == "quiet")
        #expect(word(Self.mac(.no, [.init(what: "memory", text: "only 5% of memory left", said: Said("room.left", .percent(5)))])) == "quiet"); #expect(word(Self.mac(nil, load: 21)) == "overloaded")
        #expect(Self.mac(.yes, load: 60).host!.loadIsHeavy && !Self.mac(.yes).host!.loadIsHeavy, "the app's own background work still waits by the load alone")
    }
    @Test func dataGoesBothWaysBetweenVersions() throws {
        // As build 202612301509 and earlier send it: nothing new in it.
        let old = #"{"at":0,"memoryFreePercent":67,"unread":[],"room":{"answer":"no","reasons":[{"what":"processor","text":"about 3.0 jobs for every core","said":{"code":"room.queue","values":[{"decimal":3}]}}],"since":0}}"#
        let r = try JSONDecoder().decode(MacReadings.self, from: Data(old.utf8))
        #expect(r.memoryAvailableBytes == nil && r.performanceCores == nil && r.everySeconds == nil && r.warming == nil && r.diskWatched == nil && r.room?.more == nil && r.room?.reasons[0].severe == nil && r.room?.isOverloaded == true)
        // What an earlier version knows is still there under the same names and with the same raw values.
        struct OldReason: Codable { var what: String, text: String, said: Said? }
        struct OldRoom: Codable { var answer: String, reasons: [OldReason], since: Date }
        struct OldReadings: Codable { var at: Date, performanceCorePercent: Double?, memoryFreePercent: Double?, unread: [String], room: OldRoom? }
        for (a, raw) in [(Room.Answer.yes, "yes"), (.tight, "tight"), (.no, "no"), (.unknown, "unknown")] {
            var new = Self.mac(a, [Self.why("swap", "swapping", severe: true)], more: [Self.why("power")]).host!.readings!; new.memoryFreePercent = 41; new.memoryAvailableBytes = 4_200_000_000; new.performanceCores = 8; new.efficiencyCores = 2; new.everySeconds = 15; new.warming = true; new.diskWatched = true
            let d = try Wire.encoder().encode(new), back = try Wire.decoder().decode(OldReadings.self, from: d)
            #expect(back.room?.answer == raw && back.room?.reasons.map(\.what) == ["swap"] && back.memoryFreePercent == 41 && back.performanceCorePercent == nil); #expect(try Wire.decoder().decode(MacReadings.self, from: d) == new)
        }
        // Nothing is written for what is not there, so an earlier reader never meets a null it does not expect.
        let plain = String(decoding: try Wire.encoder().encode(Self.mac(.yes).host!.readings!), as: UTF8.self); #expect(!plain.contains("severe") && !plain.contains("more") && !plain.contains("warming"))
    }
}
