import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// The small moments of the project’s own notes with made-up data, for `--render DIR --motion --scene NAME`. Each maker has a file of their own. For pictures only.
@MainActor enum MomentScenes {
    typealias Scene = (name: String, view: AnyView, steps: [(to: Int, seconds: Double)])
    static func all(_ s: MotionStage) -> [Scene] { shared(s) + back(s) + panel(s) + macs(s) }
    private static func shared(_ s: MotionStage) -> [Scene] {
        [("copied", AnyView(Copied(s: s, tenths: [nil, 0, 1, 3, 5, 8, 10])), [(1, 1.5), (2, 0.7), (3, 0.7), (4, 1.4), (5, 0.7), (6, 0.7), (7, 2.0)]),
         ("copied-held", AnyView(Copied(s: s, tenths: [nil, 0, 4], end: "paused")), [(1, 0.3), (2, 0.25), (3, 1.0)]),
         ("copied-still", AnyView(Copied(s: s, tenths: [nil, 0, 5]).environment(\.isStillPicture, true)), [(1, 0.5), (2, 0.5), (3, 0.8)]),
         ("act-reads", AnyView(Act(s: s, act: .reads(6))), [(1, 2.0)]), ("act-night", AnyView(Act(s: s, act: .nightShift)), [(1, 2.2)]), ("act-landed", AnyView(Act(s: s, act: .landed)), [(1, 1.8)]),
         ("acts", AnyView(Acts(s: s)), Acts.all.enumerated().map { ($0.offset + 1, $0.element.seconds) })]
    }
    /// Settings, History, as it stands in the window: nothing going on, a large copy in tenths, and its end.
    private struct Copied: View { let s: MotionStage, tenths: [Int?]; var end = "checked"
        @State private var store = SettingsStore(model: .preview(.calm), preview: .ready)
        private func report(_ n: Int) -> JSONValue {
            guard case .object(var h) = SettingsPreview.history else { return .null }
            let t = n < tenths.count ? tenths[n] : nil, now = Date()
            h["counts"] = ["items": 6630, "waiting": 0, "uncopied": 0]; h["leftOut"] = .array([])
            if let t { h["state"] = "running"; h["progress"] = ["step": "Checking", "done": .number(Double(t * 663)), "of": 6630, "startedAt": Wire.value(now.addingTimeInterval(-60))] }
            else if n > 0 { h["state"] = .string(end); h["paused"] = .bool(end == "paused"); h["lastChecked"] = Wire.value(now) }
            return .object(h)
        }
        var body: some View { HistoryTab().environment(store).frame(width: 640, height: 250).clipped().onAppear { store.live["history"] = report(0) }.onChange(of: s.step) { _, n in store.live["history"] = report(n) } } }
    /// All his acts, one after the other, as they follow each other in the app, at the sizes he is used in.
    private struct Acts: View { let s: MotionStage
        static let all: [(act: FaceAct, seconds: Double)] = [(.asleep, 0.5), (.peeks, 0.9), (.starts, 1.1), (.wakes(working: true), 1.9), (.noAccounts, 2.3), (.greets, 2.0), (.page(1), 1.7), (.joins(1), 1.8), (.ready, 2.3), (.noChats, 2.1), (.notFound, 2.3), (.noMacs, 2.4), (.reads(5), 2.2), (.nightShift, 2.2), (.carries(0), 1.1), (.carries(3), 0.6), (.carries(6), 0.6), (.carries(10), 0.7), (.landed, 2.3), (.waits, 1.6), (.starts, 1.1), (.fails, 1.4)]
        var body: some View { HStack(alignment: .bottom, spacing: 34) { ForEach([96.0, 64, 44, 28], id: \.self) { LiveFace(s.step == 0 ? .asleep : Self.all[min(s.step, Self.all.count) - 1].act, side: $0, toward: .init(dx: -0.9, dy: 0.7)) } }.padding(.horizontal, 30).padding(.bottom, 14).frame(width: 440, height: 190, alignment: .bottom) } }
    /// One act at the sizes it is used in.
    private struct Act: View { let s: MotionStage, act: FaceAct
        var body: some View { HStack(alignment: .bottom, spacing: 28) { if s.step > 0 { ForEach([96.0, 64, 44, 28], id: \.self) { LiveFace(act, side: $0) } } }.padding(.bottom, 14).frame(width: 360, height: 180, alignment: .bottom) } }
}
