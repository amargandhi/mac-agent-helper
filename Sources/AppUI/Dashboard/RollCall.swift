import QuartzCore
import SwiftUI

/// Which Macs answer, as the page on screen says it.
struct Roll: Equatable {
    /// `unsure`: never heard, or it answers and one part of it does not. That is neither here nor missing.
    enum Answer { case here, away, unsure }
    struct One: Equatable { var id: String, answer: Answer }
    var macs: [One] = [], isSeen = true, isSilent = false, isCalm = true
    func all(_ a: Answer) -> [String] { macs.filter { $0.answer == a }.map(\.id) }
}
extension Roll {
    @MainActor init(_ s: DashStore) {
        let isHome = s.part == .now, all = isHome ? s.overview.macs : s.macs.macs
        macs = all.map { m in One(id: m.id, answer: m.isLive ? .here : m.way == PanelWords.neverReplied || s.model.liveWork[m.id] != nil ? .unsure : .away) }
        isSeen = s.isSeen; isSilent = s.isDown; isCalm = !isHome || s.overview.needs.isEmpty
    }
}
/// Moment 8 of the project’s own notes. Decides from the picture before and the picture now what moves. Knows no clock and no view, so it can be tested.
struct RollCall {
    /// `back` come up and land. `nods` answer them, in the order they stand, and only when nobody is missing any more.
    struct Moves: Equatable { var back: [String], nods: [String] = [], isWhole = false }
    /// Ten minutes between two calls, and between two hops of one Mac. After the helper was silent all Macs come back at once, and that is news about the helper.
    static let rest = 600.0, settles = 60.0, most = 5
    private var heard: Roll?, missing: Set<String> = [], silent: Double?, called: Double?, hopped: [String: Double] = [:]
    private func rested(_ at: Double?, _ t: Double, _ s: Double = rest) -> Bool { at.map { t - $0 >= s } ?? true }

    mutating func hear(_ was: Roll, _ now: Roll, at t: Double) -> Moves? {
        // Its live readings may come a moment before the rest of it, so a missing Mac stays missing until all of it is here. A page that was away in between starts anew.
        if heard != was { missing = [] }; heard = now
        let here = now.all(.here), back = here.filter(missing.union(was.all(.away)).contains); missing.formUnion(was.all(.away)); missing.subtract(here)
        if was.isSilent || now.isSilent { silent = t }
        guard was.isSeen, now.isSeen, now.isCalm, rested(silent, t, Self.settles), now.macs.count > 1, !back.isEmpty, !was.all(.here).isEmpty else { return nil }
        if here.count == now.macs.count { return rested(called, t) ? Moves(back: back, nods: Array(here.filter { !back.contains($0) }.prefix(Self.most)), isWhole: true) : nil }
        let fresh = back.filter { rested(hopped[$0], t) }; return fresh.isEmpty ? nil : Moves(back: fresh)
    }
    /// Only what was really shown starts the ten minutes.
    mutating func shown(_ m: Moves, at t: Double) { if m.isWhole { called = t }; for id in m.back { hopped[id] = t } }
}
/// What one picture does, in points under its place, from the moment the Mac answered.
enum RollTurn: Equatable {
    case hop, nod(Int)
    private static let land = Spring(duration: 0.35, bounce: 0.2), up = 0.2, dip = 0.25
    var begins: Double { switch self { case .hop: 0; case .nod(let i): 0.5 + 0.07 * Double(i) } }
    var seconds: Double { self == .hop ? 0.6 : begins + Self.dip }
    func height(at t: Double) -> Double {
        guard t > begins, t < seconds else { return 0 }
        switch self {
        case .hop: return t < Self.up ? -3 * sin(.pi / 2 * t / Self.up) : -3 * (1 - Self.land.value(target: 1.0, time: t - Self.up))
        case .nod: let s = sin(.pi * (t - begins) / Self.dip); return 2 * s * s
        }
    }
}
/// Every picture of the page asks for its own part, and all of them get the same answer.
@MainActor final class RollCaller {
    static let shared = RollCaller()
    private let stage: MomentStage, clock: () -> Double, quiet: @MainActor () -> Bool
    private var call = RollCall(), last: (was: Roll, now: Roll, at: Double, moves: RollCall.Moves?)?, plays: Bool?, until = 0.0
    init(stage: MomentStage = .shared, clock: @escaping () -> Double = CACurrentMediaTime, quiet: @escaping @MainActor () -> Bool = { Motion.isQuiet }) { self.stage = stage; self.clock = clock; self.quiet = quiet }

    func turn(of id: String, _ was: Roll, _ now: Roll, inSight: Bool) -> RollTurn? {
        let t = clock()
        if let l = last, l.was == was, l.now == now, t - l.at < 0.5 {} else { last = (was, now, t, call.hear(was, now, at: t)); plays = nil }
        guard inSight, let m = last?.moves else { return nil }
        if plays == nil {
            plays = m.isWhole ? stage.begin(.rollCall, seen: true) : !quiet()
            if plays == true { call.shown(m, at: t); if m.isWhole { until = t + Moment.rollCall.seconds } }
        }
        guard plays == true else { return nil }
        return m.back.contains(id) ? .hop : m.nods.firstIndex(of: id).map { .nod($0) }
    }
    /// The page was left in the middle: the stage is free for others.
    func left() { if clock() < until { until = 0; stage.end() } }
}
extension EnvironmentValues { @Entry var rollCaller: RollCaller? = nil }
extension View {
    /// On the picture of a Mac: it hops when it is back, and nods when the last one is. Only the picture moves, never what stands around it.
    func answers(_ store: DashStore, _ id: String) -> some View { modifier(Answers(store: store, id: id)) }
}
private struct Answers: ViewModifier {
    let store: DashStore, id: String
    @Environment(\.rollCaller) private var own
    /// `at` only ever goes up: taking it back to 0 first would be lost in the same update.
    @State private var turn: RollTurn?
    @State private var from = 0.0
    @State private var at = 0.0
    @State private var inSight = false
    @State private var called = 0.0
    func body(content: Content) -> some View {
        let caller = own ?? .shared
        content.modifier(Rise(turn: turn, from: from, at: at))
            .onScrollVisibilityChange(threshold: 0.5) { inSight = $0 }
            .onChange(of: Roll(store)) { was, now in
                guard let t = caller.turn(of: id, was, now, inSight: inSight) else {
                    // It is gone again before this one has nodded, so there is nothing to nod at.
                    if let u = turn, u != .hop, !now.all(.away).isEmpty, CACurrentMediaTime() - called < u.begins { turn = nil }; return
                }
                turn = t; from = at; called = CACurrentMediaTime(); withAnimation(.linear(duration: t.seconds)) { at += t.seconds }
            }
            .onDisappear { caller.left() }
    }
}
private struct Rise: GeometryEffect {
    let turn: RollTurn?, from: Double
    var at: Double
    var animatableData: Double { get { at } set { at = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform { .init(CGAffineTransform(translationX: 0, y: turn?.height(at: at - from) ?? 0)) }
}
