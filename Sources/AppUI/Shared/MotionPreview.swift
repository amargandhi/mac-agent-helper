import SwiftUI
import AppKit
import HelperCore
import struct SwiftUI.Text

/// The movements of the app with made-up data, for the drawing mode: `--render DIR --motion` films each of them in a real window. For pictures only.
@MainActor @Observable public final class MotionStage {
    public var step = 0
    public init() {}
}
@MainActor public enum MotionScenes {
    /// What is filmed: its name, its view, and the steps it goes through with the seconds each is watched for.
    public static func all(_ s: MotionStage) -> [(name: String, view: AnyView, steps: [(to: Int, seconds: Double)])] {
        [("awake", AnyView(Awake(s: s)), [(1, 0.5), (0, 0.5), (1, 0.12), (0, 0.5)]),
         ("limits", AnyView(Limits(s: s)), [(1, 0.6), (2, 1.0), (3, 0.9)]),
         ("macs", AnyView(MacsScene(s: s)), [(1, 0.6), (0, 0.8)]),
         ("ring", AnyView(Ring(s: s)), [(1, 0.4), (2, 0.5), (0, 0.4)]),
         ("rows", AnyView(RowsScene(s: s)), [(1, 0.5), (2, 0.5), (3, 0.5)]),
         ("chosen", AnyView(Chosen(s: s)), [(1, 0.4), (2, 0.4)]),
         ("mark", AnyView(Mark(s: s)), [(1, 1.3)]),
         ("line", AnyView(Line(s: s)), [(1, 0.8), (2, 0.6)])] + faceScenes(s) + MomentScenes.all(s)
    }
    /// The live face where it stands, in the real panel: the helper that is started and answers, the one that does not start, and the first run.
    private static func faceScenes(_ s: MotionStage) -> [(name: String, view: AnyView, steps: [(to: Int, seconds: Double)])] {
        [("helper", AnyView(HelperScene(s: s)), [(1, 2.6), (2, 1.2), (3, 1.2), (4, 3.4)]),
         ("helper-fails", AnyView(HelperScene(s: s)), [(1, 0.6), (2, 0.8), (3, 1.4), (5, 2.6)]),
         ("switch", AnyView(SwitchPicture().padding(24)), [(1, 3.6)]),
         ("news", AnyView(News(s: s)), [(1, 2.2), (2, 0.8)]),
         ("empty", AnyView(Empty(s: s)), [(1, 2.8), (2, 2.6), (3, 2.6), (4, 1.2)]),
         ("faces", AnyView(Faces(s: s)), [(1, 3.0), (2, 2.4), (3, 2.0), (4, 2.0)]),
         ("first-run", AnyView(FirstRun(s: s)), [(1, 2.8)])]
    }
    private struct HelperScene: View { let s: MotionStage
        @State private var store = PanelPreview.helperDown.store
        var body: some View {
            PanelRoot(store: store).frame(width: PanelStore.width, height: 560).onAppear { store.settle() }.onChange(of: s.step) { _, n in
                switch n {
                case 2: store.isAtStart = true
                case 3: store.actions.showPreview(stage: PanelWords.helperStarting)
                case 4: store.model.fleet = PanelPreview.macs.store.model.fleet; store.model.connection = .live; store.model.readAt = Date(); store.isAtStart = false; store.update(); store.actions.showPreview(stage: nil)
                case 5: store.actions.showPreview(stage: nil, problem: PanelWords.helperNoStart)
                default: break
                }
            }
        } }
    private struct News: View { let s: MotionStage
        @State private var store = PanelPreview.byAccount.store
        var body: some View { PanelRoot(store: store).frame(width: PanelStore.width, height: 420).onAppear { store.showPreview(news: .finished("Tidy the charts", seconds: 5980)); store.settle() } } }      // there from the first frame, as in the app
    /// The empty pages of the window, one after the other.
    private struct Empty: View { let s: MotionStage
        var body: some View { ZStack { switch s.step {
            case 1: PageNote(title: PanelWords.noAccounts, detail: PanelWords.signInFirst, button: DashWords.openAccounts, face: .noAccounts)
            case 2: PageNote(title: ChatWords.none, face: .noChats)
            case 3: PageNote(title: ChatWords.noneWith, face: .notFound)
            case 4: PageNote(title: PanelWords.helperDown, detail: DashWords.helperDownDetail, button: PanelWords.startHelper, face: .asleep)
            default: EmptyView() } }.frame(width: 520, height: 300) } }
    /// For the lanes that place it: hello, a page, a Mac that joins, ready; waiting for the person; away.
    private struct Faces: View { let s: MotionStage
        private var act: FaceAct { [.away, .greets, .page(1), .joins(0), .ready][s.step] }
        var body: some View { HStack(spacing: 32) { LiveFace(act, side: 96); LiveFace(act, side: 64); LiveFace(act, side: 44); LiveFace(act, side: 28); LiveFace(.waits, side: 64); LiveFace(.away, side: 64) }.padding(28) } }
    private struct FirstRun: View { let s: MotionStage
        @State private var store = PanelPreview.firstRun.store
        var body: some View { ZStack(alignment: .top) { if s.step > 0 { PanelRoot(store: store).frame(width: PanelStore.width, height: 170) } }.frame(width: PanelStore.width, height: 170) } }
    /// The frames of the menu bar face as the springs make them, 60 to a second, with the time of each.
    public static func face(_ name: String) -> [(at: Double, image: NSImage)] {
        let work = FaceMotion.Goal.work, plans: [String: (FaceMotion.Goal, [(Double, FaceMotion.Goal)], Double?)] = [
            "starts": (.rest, [(0, work)], nil), "waits": (work, [(0, .waits(working: true))], nil), "waits-idle": (.rest, [(0, .waits(working: false))], nil), "answered": (.waits(working: true), [(0, work)], nil),
            "lost": (work, [(0, .unknown)], nil), "silent": (work, [(0, .silent)], nil), "back": (.silent, [(0, .rest)], nil), "turned": (.rest, [(0, work), (0.1, .rest)], nil), "panel": (work, [], 0.7)]
        guard let (from, goals, down) = plans[name] else { return [] }
        var f = FaceMotion(from), out: [(Double, NSImage)] = [], n = 0; if down != nil { f.lookDown(true) }
        while n < 240 {
            let t = Double(n) / 60; for g in goals where abs(g.0 - t) < 0.001 { f.go(g.1) }; if let down, abs(down - t) < 0.001 { f.lookDown(false) }
            out.append((t, f.image())); let on = f.step(1.0 / 60); n += 1; if !on, t > (goals.last?.0 ?? 0), t > (down ?? 0) { out.append((Double(n) / 60, f.image())); break }
        }
        return out
    }
    public static let faces = ["starts", "waits", "waits-idle", "answered", "lost", "silent", "back", "turned", "panel"]

    /// One face for the measuring run: none, asleep, or one eye open.
    public static func costs(_ s: MotionStage) -> some View { Costs(s: s) }
    private struct Costs: View { let s: MotionStage
        var body: some View { ZStack { if s.step > 0 { LiveFace(s.step == 1 ? .asleep : .peeks, side: 64, toward: .init(dx: -1, dy: 0.5)) } }.frame(width: 120, height: 90) } }
    /// A state of the menu bar for the measuring run.
    public static var still: NSImage { FaceMotion(.rest).image() }
    public static func icon(working: Bool) -> MenuBarState { var s = MenuBarState(); s.link = .live; s.here = working ? .work : .idle; s.elsewhere = .idle; return s }

    private struct Awake: View { let s: MotionStage
        var body: some View { HStack(alignment: .center, spacing: 28) { ForEach([96.0, 44, 28, 18], id: \.self) { AwakeEye(isOpen: s.step == 1, inks: (PanelLook.on, PanelLook.quiet)).frame(width: $0, height: $0) } }.padding(24) } }
    private struct Limits: View { let s: MotionStage
        var body: some View {
            let used = [0.42, 0.86, 1.0, 0.0][s.step], also = [0.18, 0.27, 0.27, 0.3][s.step]
            VStack(spacing: 18) { row(used, .orange, .claude, "Personal"); row(also, .teal, .codex, "Work") }.padding(20).frame(width: 340)
        }
        private func row(_ v: Double, _ c: Color, _ p: Provider, _ n: String) -> some View {
            VStack(spacing: 6) { HStack { ProviderIcon(provider: p, size: 22); Text(n).font(PanelLook.rowName); Spacer(); CountingText(PanelWords.percent(v * 100), value: v).font(.system(size: 13)) }; LimitBar(used: v, colour: c, even: 0.55, height: 6).padding(.leading, 30) }
        } }
    private struct MacsScene: View { let s: MotionStage
        var body: some View { VStack(alignment: .leading, spacing: 14) { row("Studio", Symbols.macStudio, false); row("Air", Symbols.laptop, s.step == 1) }.padding(20).frame(width: 340) }
        private func row(_ n: String, _ m: String, _ away: Bool) -> some View { HStack(spacing: 10) { Image(systemName: m).font(.system(size: 20)).frame(width: 30).away(away); Text(n).font(PanelLook.rowName); Spacer(); CalmLevel(steps: away ? 0 : 3).away(away) } } }
    private struct Ring: View { let s: MotionStage
        var body: some View { HStack(spacing: 28) { VPNMark(state: [.off, .waiting, .through][s.step], size: 60) { ProviderIcon(provider: .claude, size: 34) }; VPNMark(state: [.off, .waiting, .through][s.step]) { ProviderIcon(provider: .claude, size: 14) }; SavedTick(isSaved: s.step == 2, size: 40); SavedTick(isSaved: s.step == 2) }.padding(24) } }
    private struct RowsScene: View { let s: MotionStage
        private var names: [String] { [["Tidy the charts"], ["Tidy the charts", "Read the old logs"], ["Tidy the charts", "Read the old logs", "Name the drives"], ["Tidy the charts", "Name the drives"]][s.step] }
        var body: some View { VStack(alignment: .leading, spacing: 0) { ForEach(names, id: \.self) { n in HStack { Circle().fill(.tint).frame(width: 14, height: 14); Text(n).font(PanelLook.innerName); Spacer() }.frame(height: 30).transition(.row) }; Divider() }.moves(Motion.move, value: names).padding(20).frame(width: 340, height: 160, alignment: .top) } }
    private struct Chosen: View { let s: MotionStage
        var body: some View { ChosenRows(chosen: "\(s.step)") { ForEach(0..<3, id: \.self) { i in ListRow(isChosen: i == s.step, spoken: "", press: {}) { Circle().fill([Color.orange, .teal, .indigo][i]).frame(width: 18, height: 18) } name: { Text(["Personal", "Work", "Studio"][i]).font(PanelLook.rowName) } under: {} end: { Text("\(20 * i + 12)%") } } }.padding(16).frame(width: 300) } }
    /// A chart uncovers once, then a new reading makes the same line longer.
    private struct Line: View { let s: MotionStage
        var body: some View {
            let all = [0, 0.02, 0.09, 0.11, 0.24, 0.27, 0.41, 0.46, 0.58, 0.64], p = all.prefix(s.step == 2 ? 10 : 7).enumerated().map { UnitPoint2(x: Double($0.offset) * 0.075, y: $0.element) }, now = PanelWords.percent((p.last?.y ?? 0) * 100)
            ZStack { if s.step > 0 { LimitLine(id: "film.line", title: now, caption: "Personal", colour: .orange, points: p, forecast: .init(x: 1, y: 0.93), value: now, start: "Mon", reset: "Mon", spoken: "", percent: { PanelWords.percent($0 * 100) }, time: { "\(Int($0 * 7))" }, cursor: .init()) } }
                .padding(20).frame(width: 420, height: 210)
        } }
    private struct Mark: View { let s: MotionStage
        var body: some View { ZStack { if s.step == 1 { AppMark().frame(width: 128, height: 128) } }.frame(width: 160, height: 160) } }
}
