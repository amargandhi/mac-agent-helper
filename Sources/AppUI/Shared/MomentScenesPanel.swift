import SwiftUI
import HelperCore

/// To the last bit, a fresh week, the morning after: each in the real panel, as it opens. Then the same broken off half way by a click, and as it stands when nothing may move.
extension MomentScenes {
    static func panel(_ s: MotionStage) -> [Scene] {
        func scene(_ name: String, _ kind: Opening.Kind, _ way: Opening.Way = .plays, by: PanelPreview = .byAccount, left: Bool = false) -> Scene {
            (name, AnyView(Opening(s: s, kind: kind, way: way, preview: by, isLeft: left)), way == .cut ? [(1, 0.35), (2, 0.5)] : way == .live ? [(1, 0.6), (2, 1.8)] : way == .still ? [(1, 0.4)] : [(1, 2.1)])
        }
        return [scene("last-bit", .lastBit), scene("last-bit-left", .lastBit, left: true), scene("last-bit-mac", .lastBit, by: .macs), scene("last-bit-live", .lastBit, .live), scene("last-bit-cut", .lastBit, .cut), scene("last-bit-still", .lastBit, .still),
                scene("fresh-week", .freshWeek), scene("fresh-week-left", .freshWeek, left: true), scene("fresh-week-mac", .freshWeek, by: .macs), scene("fresh-week-cut", .freshWeek, .cut), scene("fresh-week-still", .freshWeek, .still),
                scene("night", .nightShift), scene("night-cut", .nightShift, .cut), scene("night-still", .nightShift, .still),
                ("second-wind", AnyView(Again(s: s)), [(1, 2.2)]), ("second-wind-left", AnyView(Again(s: s, isLeft: true)), [(1, 2.2)]), ("second-wind-cut", AnyView(Again(s: s, isCut: true)), [(1, 0.7), (2, 0.6)]), ("second-wind-still", AnyView(Again(s: s).environment(\.isStillPicture, true)), [(1, 0.5)]), ("second-wind-settings", AnyView(InSettings()), [(1, 2.2)])]
    }
    /// The panel opens after a reset with "Celebrate resets" on.
    private struct Again: View { let s: MotionStage; var isLeft = false, isCut = false
        @State private var store = PanelPreview.byAccount.store
        var body: some View {
            PanelRoot(store: store).frame(width: PanelStore.width, height: 480).opacity(s.step > 0 ? 1 : 0).onAppear { store.model.panel.limits = isLeft ? .left : .used; store.settle() }
                .onChange(of: s.step) { _, n in if n == 1 { store.showPreviewOpening(); store.showPreview(reset: .sample(isLeft: isLeft)) } else if n == 0 { store.didClose(); store.settle() } else if isCut { store.stopPreview() } }
        } }
    /// Its switch and its preview.
    private struct InSettings: View { @State private var store = SettingsStore(model: .preview(.calm), preview: .ready)
        var body: some View { MenuCelebrate(shown: true).environment(store).padding(20).frame(width: 420, height: 220, alignment: .top) } }
    /// The panel opens at step 1.
    struct Opening: View {
        enum Kind { case lastBit, freshWeek, nightShift }
        /// `live`: it is open already when the reading comes in.
        enum Way { case plays, cut, live, still }
        let s: MotionStage, kind: Kind, way: Way
        @State private var store: PanelStore
        init(s: MotionStage, kind: Kind, way: Way = .plays, preview: PanelPreview = .byAccount, isLeft: Bool = false) { self.s = s; self.kind = kind; self.way = way; _store = State(initialValue: Self.store(preview, kind, used: way == .live ? 97 : nil, isLeft: isLeft)) }
        var body: some View {
            PanelRoot(store: store).frame(width: PanelStore.width, height: 480).opacity(s.step > 0 ? 1 : 0)      // it is kept laid out while it is closed, as the real one
                .onAppear { store.settle() }
                .onChange(of: s.step) { _, n in if n == 1 { open() } else if n == 0 { store.didClose(); store.settle() } else if way == .cut { store.stopPreview() } else if way == .live { Self.set(store, 100); store.showPreview(since: Self.play(kind, isHeld: false, in: store)) ; Motion.run(Motion.move) { store.showPreview(news: .usedUp("Studio")) } } }
        }
        private func open() {
            store.showPreviewOpening()
            if way != .live { store.showPreview(news: kind == .lastBit ? .usedUp("Studio") : kind == .nightShift ? .keptAwake(seconds: 25_920) : nil, isStill: way == .still) }
            if kind != .nightShift, way == .plays || way == .cut { store.showPreview(since: Self.play(kind, isHeld: true, in: store)) }
        }
        static func play(_ k: Kind, isHeld: Bool, in s: PanelStore) -> SinceYouLooked.Play { .init(row: .init(account: "claude/a", meter: "week", mac: s.isByMac ? "pro" : nil), moment: k == .lastBit ? .lastBit : .freshWeek, used: k == .lastBit ? 82 : 94, isHeld: isHeld) }
        /// The first account has only its week, so that is what its row shows.
        static func store(_ p: PanelPreview, _ k: Kind, used: Double? = nil, isLeft: Bool = false) -> PanelStore { let s = p.store; if isLeft { s.model.panel.limits = .left }; set(s, used ?? (k == .lastBit ? 100 : k == .freshWeek ? 2 : 38), isFresh: k == .freshWeek); return s }
        static func set(_ s: PanelStore, _ used: Double, isFresh: Bool = false) {
            guard var f = s.model.fleet, !f.accounts.isEmpty else { return }
            f.accounts[0].limits.value = [LimitWindow(id: "week", title: "Week", usedPercent: used, resetsAt: Date().addingTimeInterval(isFresh ? 6.6 * 86400 : 2.4 * 86400), durationSeconds: 604800)]; s.model.fleet = f; s.update(animated: false)
        }
    }
}
