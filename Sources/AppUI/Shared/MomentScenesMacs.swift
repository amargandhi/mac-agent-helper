import QuartzCore
import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Roll call, the needle.
extension MomentScenes {
    static func macs(_ s: MotionStage) -> [Scene] {
        [("rollcall", AnyView(Later(width: 760, height: 330) { Calls(s: s, gone: ["air"]) }), [(1, 1.4)]),
         ("rollcall-home", AnyView(Later(width: 900, height: 780) { Calls(s: s, part: .now, gone: ["air"]) }), [(1, 1.4)]),
         ("rollcall-five", AnyView(Later(width: 1240, height: 330) { Calls(s: s, from: .five, gone: ["mini", "air"]) }), [(1, 1.4)]),
         ("rollcall-rows", AnyView(Later(width: 760, height: 420) { Calls(s: s, from: .five, gone: ["mini"]) }), [(1, 1.4)]),
         ("rollcall-part", AnyView(Later(width: 1240, height: 330) { Calls(s: s, from: .five, gone: ["mini", "air"], comes: ["mini"]) }), [(1, 1.0)]),
         ("rollcall-cut", AnyView(Later(width: 760, height: 330) { Calls(s: s, gone: ["air"]) }), [(1, 0.2), (2, 0.9)]),
         ("rollcall-still", AnyView(Later(width: 760, height: 330) { Calls(s: s, gone: ["air"], isQuiet: true) }), [(1, 0.6)]),
         ("needle", AnyView(Later(width: 520, height: 300) { Needles(s: s) }), [(1, 0.6), (2, 1.2), (3, 0.6), (4, 0.6)]),
         ("needle-first", AnyView(Later(width: 520, height: 300) { Needles(s: s, isFirst: true) }), [(1, 0.6), (2, 1.2)]),
         ("needle-cut", AnyView(Later(width: 520, height: 300) { Needles(s: s) }), [(1, 0.4), (2, 0.15), (3, 0.6), (4, 0.5)]),
         ("needle-still", AnyView(Later(width: 520, height: 300) { Needles(s: s, isQuiet: true) }), [(1, 0.4), (2, 0.6)]),
         ("needle-rest", AnyView(Later(width: 474, height: 228) { Dials() }), [(1, 0.1)])]
    }
    /// For a measuring run, played again and again by going up one step at a time: with the moment, and the same change of the page without it.
    static func macCosts(_ s: MotionStage) -> [Scene] {
        [("rollcall", AnyView(Later(width: 760, height: 330) { Calls(s: s, gone: ["air"], again: 700) }), []), ("rollcall-without", AnyView(Later(width: 760, height: 330) { Calls(s: s, gone: ["air"], isQuiet: true, again: 700) }), []),
         ("needle", AnyView(Later(width: 520, height: 300) { Needles(s: s, isLong: true) }), []), ("needle-without", AnyView(Later(width: 520, height: 300) { Needles(s: s, isQuiet: true, isLong: true) }), [])]
    }
    /// The list of scenes is made many times over, and each of these has a whole store behind it. So it is made when it is on screen.
    private struct Later<V: View>: View {
        let width: CGFloat, height: CGFloat; @ViewBuilder let make: () -> V
        @State private var isHere = false
        var body: some View { ZStack { if isHere { make() } }.frame(width: width, height: height).onAppear { isHere = true } }
    }
    /// The real page over made-up Macs. Its model is no preview, because a preview page never moves; it has no helper and writes nothing.
    private struct Calls: View {
        let s: MotionStage, gone: Set<String>, comes: Set<String>?
        private let all: FleetSnapshot
        @State private var store: DashStore
        @State private var caller: RollCaller
        init(s: MotionStage, from p: DashPreview = .well, part: DashPart = .compare, gone: Set<String>, comes: Set<String>? = nil, isQuiet: Bool = false, again: Double = 0) {
            self.s = s; self.gone = gone; self.comes = comes
            var f = p.store.model.fleet!; for i in f.macs.indices { f.macs[i].state = .live; f.macs[i].takenAt = Date(); f.macs[i].needs = []; f.macs[i].mail = nil }; f.needs = []; all = f
            let m = AppModel(socket: "/nowhere/agenthelper.sock"); m.fleet = Self.without(gone, f); m.connection = .live; m.readAt = Date()
            let d = DashStore(model: m, part: part, defaults: nil); _store = State(initialValue: d)
            _caller = State(initialValue: RollCaller(stage: MomentStage(defaults: nil, quiet: { isQuiet }), clock: { CACurrentMediaTime() + again * Double(s.step) }, quiet: { isQuiet }))
        }
        private static func without(_ ids: Set<String>, _ f: FleetSnapshot) -> FleetSnapshot {
            var f = f; for i in f.macs.indices where ids.contains(f.macs[i].id) { f.macs[i].state = .lastKnown; f.macs[i].takenAt = Date().addingTimeInterval(-7200) }; return f
        }
        var body: some View {
            Group { if store.part == .now { OverviewPage(store: store) } else { MacsPage(store: store) } }.environment(\.rollCaller, caller)
                .onAppear { store.visible(true) }.onDisappear { store.visible(false) }
                .onChange(of: s.step) { _, n in store.model.fleet = n % 2 == 1 ? Self.without(comes.map(gone.subtracting) ?? [], all) : Self.without(gone, all); store.draw() }
        }
    }
    /// The lines of the page of tests: one is measured, the others stand still.
    private struct Needles: View {
        let s: MotionStage; var isFirst = false, isQuiet = false, isLong = false
        @State private var store = SettingsStore(model: .preview(.calm), preview: .ready)
        @State private var stage: MomentStage
        init(s: MotionStage, isFirst: Bool = false, isQuiet: Bool = false, isLong: Bool = false) { self.s = s; self.isLong = isLong; self.isFirst = isFirst; self.isQuiet = isQuiet; _stage = State(initialValue: MomentStage(defaults: nil, quiet: { isQuiet })) }
        private func test(_ id: String, _ kind: SpeedResult.Kind, _ down: Double, _ up: Double, _ trip: Double? = nil) -> ConnectionPicture.Test? {
            let r = SpeedResult(id: id, kind: kind, at: Date(), from: "pro", to: kind == .internet ? nil : "x", toTitle: kind == .drive ? "Work SSD" : "mini", figures: .init(down: down, up: up, roundTripMs: trip))
            var m = MacSnapshot(id: "pro", title: "Pro", takenAt: Date()); m.network = NetworkInfo(online: true, interface: "Wi-Fi", vpnActive: false, unasReachable: nil); m.network!.connection = Connection(.wifi); m.speeds = [r]
            return ConnectionPicture(m, others: [], now: Date())?.tests.first
        }
        var body: some View {
            let isTesting = isLong ? s.step % 2 == 1 : s.step == 1 || s.step == 3, done = isLong ? s.step % 4 > 1 : s.step > 1, old = isFirst ? nil : test("a", .internet, 11.6e6, 2.4e6, 18), new = test("b", .internet, 117.6e6, 22.4e6, 12)
            ScrollView {
                SettingsCard(ConnectionWords.test) {
                    SpeedHead(ConnectionWords.internet, done ? new : old, isTesting: isTesting, icon: { LineSymbol("globe") }) { Button(ConnectionWords.testOne) {}.disabled(isTesting) }
                    SpeedHead(ConnectionWords.to("mini"), test("c", .mac, 88e6, 81e6, 4.2), isTesting: false, icon: { LineSymbol("desktopcomputer") }) { Button(ConnectionWords.testOne) {}.disabled(isTesting) }
                    SpeedHead("Work SSD", test("d", .drive, 940e6, 710e6), isTesting: false, icon: { LineSymbol("externaldrive") }) { Button(ConnectionWords.testOne) {}.disabled(isTesting) }
                    SpeedHead(ConnectionWords.to("Air"), nil, isTesting: false, icon: { LineSymbol("laptopcomputer") }) { Button(ConnectionWords.testOne) {}.disabled(isTesting) }
                }.padding(20)
            }.environment(store).environment(\.needleStage, stage).environment(\.needleIsQuiet, isQuiet)
        }
    }
    /// The dial at rest at every place, as it is and four times as large.
    private struct Dials: View {
        @State private var store = SettingsStore(model: .preview(.calm), preview: .ready)
        private let all: [Double?] = [nil, 0, 0.12, 0.25, 0.5, 0.68, 0.75, 0.9, 1]
        var body: some View {
            VStack(spacing: 24) {
                HStack(spacing: 18) { ForEach(all.indices, id: \.self) { SpeedDial(facts: .init(id: "a", share: all[$0])) } }
                HStack(spacing: 18) { ForEach([1, 5, 7], id: \.self) { SpeedDial(facts: .init(id: "a", share: all[$0])).scaleEffect(5).frame(width: 130, height: 130) } }
            }.padding(24).environment(store)
        }
    }
}
