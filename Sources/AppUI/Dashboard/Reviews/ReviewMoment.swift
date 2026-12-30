import SwiftUI
import AppKit
import HelperCore

/// Moments 2 and 3 of the project’s own notes: he reads a new review with the person, and he is glad when its last finding is answered. Each once for each review.
/// One for each review that is shown, and gone with it.
@MainActor @Observable final class ReviewMoment {
    enum Phase { case rest, waits, comes }
    /// What he does, and nil while he is not there. `plays` is false for his last picture.
    private(set) var act: FaceAct?
    private(set) var plays = true
    /// He was there from the first frame, so his place is kept beside the title.
    private(set) var hasPlace = false
    /// The findings that come in, by their place in the order of reading. All others are simply there.
    private(set) var phase = Phase.rest
    private(set) var order: [String: Int] = [:]
    /// The line whose tick draws itself, and whether it has begun.
    private(set) var tick: String?
    private(set) var isDrawn = false
    /// None in pictures and previews, so they are always of the page at rest.
    @ObservationIgnored var stage: MomentStage?
    @ObservationIgnored private let watch = AnyInput()
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var answered: Set<String> = []
    @ObservationIgnored private var wasDone = false
    @ObservationIgnored private var hasBegun = false
    static let most = 6, days = 7.0
    /// Nothing that runs, waits or watches.
    var isStill: Bool { run == nil && !watch.isWatching && phase == .rest }
    init(stage: MomentStage? = nil) { self.stage = stage }

    /// A review comes on the page. `lines`: how many findings stand in the window, about. Those further down are simply there.
    func opened(_ r: ReviewsPicture.Review, seen: Bool, lines: Int, now: Date = Date()) {
        guard !hasBegun else { return }; hasBegun = true
        let open = r.findings.filter { $0.answer == nil }, age = now.timeIntervalSince(r.at); wasDone = open.isEmpty
        guard !open.isEmpty, age < Self.days * 86400, age > -3600 else { return }
        let (began, isStill) = begin(.reviewRead, r.id, seen); guard began || isStill else { return }
        hasPlace = true; act = .reads(min(open.count, lines, Self.most)); plays = began; guard began else { return }
        order = Dictionary(open.prefix(min(lines, Self.most)).enumerated().map { ($1.id, $0) }) { a, _ in a }; phase = .waits
        go { m in
            m.phase = .comes; try await Task.sleep(for: .seconds(Moment.reviewRead.seconds))
        }
    }
    /// An answer that was given here is on its way to the helper.
    func asked(_ rows: [String]) { answered.formUnion(rows) }
    /// The helper has kept it, and the picture has changed.
    func changed(_ r: ReviewsPicture.Review, from old: [String], to open: [String], seen: Bool) {
        if !open.isEmpty { if old.isEmpty { wasDone = true; stop() }; return }       // taken back: the card opens again and he opens his eyes
        guard !wasDone, old.count == 1, let last = old.first, r.findings.count > 1, r.findings.contains(where: { $0.id == last }), answered.contains(Self.row(r.id, last)) else { return }
        wasDone = true; let (began, isStill) = begin(.reviewAnswered, r.id, seen)
        if isStill { plays = false; act = .wellDone }; guard began else { return }
        stop(); tick = last; isDrawn = false
        go { m in
            try await Task.sleep(for: .seconds(0.1)); m.plays = true; m.act = .wellDone
            try await Task.sleep(for: .seconds(0.18)); m.isDrawn = true
            try await Task.sleep(for: .seconds(1))
        }
    }
    static func row(_ review: String, _ finding: String) -> String { "answer/\(review)/\(finding)" }
    /// Played, or shown as its end with Reduce Motion. Neither when it was told before, when nobody looks, or when something else has the stage.
    private func begin(_ m: Moment, _ fact: String, _ seen: Bool) -> (Bool, Bool) {
        guard let stage else { return (false, false) }; let old = stage.wasTold(m, fact), yes = stage.begin(m, seen: seen, once: fact); return (yes, !yes && !old && stage.wasTold(m, fact))
    }
    private func go(_ steps: @escaping @MainActor (ReviewMoment) async throws -> Void) {
        run?.cancel(); watch.start { [weak self] in self?.stage?.end(); self?.stop() }
        run = Task { [weak self] in guard let self, (try? await steps(self)) != nil, !Task.isCancelled else { return }; finish() }
    }
    private func finish() { run = nil; watch.end(); if phase != .rest { phase = .rest }; if tick != nil { tick = nil; isDrawn = false } }
    /// A click, a key, a scroll or another page: all is there in the same frame, and he is in his last picture.
    func stop() { run?.cancel(); finish(); if act != nil, plays { plays = false } }
}
/// Films and tests bring a stage of their own that writes nothing down.
extension EnvironmentValues { @Entry var filmStage: MomentStage? = nil }
extension View {
    /// On the whole of a review.
    func looksBack(_ m: ReviewMoment, _ store: DashStore, _ r: ReviewsPicture.Review, isExample: Bool, lines: Int) -> some View { modifier(LooksBack(moment: m, store: store, review: r, isExample: isExample, lines: lines)) }
    /// A finding that comes in when its review is opened for the first time. It has its place and can be clicked from the first frame.
    func comes(_ id: String, _ m: ReviewMoment) -> some View { modifier(ComesToRead(id: id, moment: m)) }
    /// The mark of the line under "Answered".
    func drawn(_ id: String, isTick: Bool) -> some View { modifier(DrawnTick(id: id, isTick: isTick)) }
}
private struct LooksBack: ViewModifier {
    let moment: ReviewMoment, store: DashStore, review: ReviewsPicture.Review, isExample: Bool, lines: Int
    @Environment(\.filmStage) private var film
    func body(content: Content) -> some View {
        if isExample { content } else {
            let open = review.findings.filter { $0.answer == nil }.map(\.id), before = "answer/\(review.id)/", busy = store.actions.busy.filter { $0.hasPrefix(before) }
            content.environment(moment)
                .onAppear { moment.stage = film ?? (store.model.isPreview ? nil : MomentStage.shared); if film != nil { moment.asked(open.map { before + $0 }) }; moment.opened(review, seen: store.isSeen, lines: lines) }.onDisappear { moment.stop() }
                .onChange(of: busy) { _, b in moment.asked(Array(b)) }
                .onChange(of: open) { old, new in moment.changed(review, from: old, to: new, seen: store.isSeen) }
                .onChange(of: store.isSeen) { _, yes in if !yes { moment.stop() } }
        }
    }
}
/// Each takes a fifth of a second, one after the other, so only those on their way are drawn anew.
struct ComesToRead: ViewModifier {
    let id: String, moment: ReviewMoment
    static let seconds = 0.2
    /// The fifth and the sixth come together.
    static func wait(_ at: Int) -> Double { 0.1 * Double(min(at, 4)) }
    func body(content: Content) -> some View {
        // Asked here and not by the page, so when the moment begins and ends the page is not made anew.
        let at = moment.order[id], phase = at == nil ? .rest : moment.phase
        content.modifier(Coming(p: phase == .comes ? 1 : 0, isWhole: phase == .rest)).animation(phase == .comes ? at.map { .easeOut(duration: Self.seconds).delay(Self.wait($0)) } : nil, value: phase)
    }
}
/// It is whole in the frame that says so, wherever its movement stands. SwiftUI's own effects alone would finish what they had begun.
struct Coming: ViewModifier, Animatable {
    var p: Double; let isWhole: Bool
    nonisolated var animatableData: Double { get { p } set { p = newValue } }
    /// Never quite 0: what cannot be seen at all could not be clicked. The card rises as one piece: without the group each of its texts is placed anew in every picture, which costs twice as much.
    var ink: Double { isWhole ? 1 : max(p, 0.002) }
    func body(content: Content) -> some View { content.geometryGroup().opacity(ink).offset(y: 4 * (1 - ink)) }
}
/// The symbol itself, uncovered along its own stroke, so its last picture is the one that always stands there. Its ring comes with the line.
private struct DrawnTick: ViewModifier {
    let id: String, isTick: Bool
    @Environment(ReviewMoment.self) private var moment: ReviewMoment?
    func body(content: Content) -> some View {
        if let m = moment, m.tick == id {
            content.mask { ZStack { Ring().fill(style: .init(eoFill: true)); Stroke(isTick: isTick).trim(from: 0, to: m.isDrawn ? 1 : 0).stroke(style: .init(lineWidth: 4, lineCap: .butt, lineJoin: .round)) }.animation(.easeOut(duration: 0.26), value: m.isDrawn) }.transition(.identity)
        } else { content.transition(.identity) }
    }
    private struct Ring: Shape { func path(in r: CGRect) -> Path { Path { p in p.addRect(r.insetBy(dx: -1, dy: -1)); let s = 0.72 * min(r.width, r.height); p.addEllipse(in: .init(x: r.midX - s / 2, y: r.midY - s / 2, width: s, height: s)) } } }
    private struct Stroke: Shape { let isTick: Bool; func path(in r: CGRect) -> Path { Path { p in p.addLines((isTick ? [(0.28, 0.5), (0.45, 0.7), (0.72, 0.29)] : [(0.25, 0.5), (0.75, 0.5)]).map { CGPoint(x: r.minX + $0.0 * r.width, y: r.minY + $0.1 * r.height) }) } } }
}
/// The room between the title and the three dots. He stands at its right end. When he comes only at the end, he comes where there is room: no title breaks in two for him.
struct ReviewFace: View {
    let moment: ReviewMoment
    static let side: CGFloat = 44
    @State private var room: CGFloat = 0
    var body: some View {
        // As a Spacer, which is one only when nothing is put on it: the title takes what it needs first.
        Color.clear.frame(minWidth: moment.hasPlace ? Self.side : 8, maxWidth: .infinity).frame(height: 1).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
            .overlay(alignment: .topTrailing) {
                if let a = moment.act, moment.hasPlace || room >= Self.side {
                    LiveFace(a, side: Self.side, plays: moment.plays).fixedSize().offset(y: -3).transition(.opacity)
                }
            }
            .animation(moment.hasPlace ? nil : .easeOut(duration: 0.2), value: moment.act).layoutPriority(-1)
    }
}
