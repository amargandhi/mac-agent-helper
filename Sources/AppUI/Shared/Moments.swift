import SwiftUI

// The small moments of the story, ready to put on a view. Each one tells of a fact that has just been confirmed, plays once, can turn round half way, and is a fade or nothing with Reduce Motion.
// The first reading is always simply there. Nothing here runs at rest.

/// A row that comes or goes: 4 pt and a fade. `ForEach { … }.transition(.row)`, with the change made in `Motion.run(Motion.move)` or under `.moves(Motion.move, value: ids)`.
struct RowComes: Transition {
    @Environment(\.accessibilityReduceMotion) private var isStill
    /// It fades in once its place is nearly open, and out before its place shuts, so it is never seen over its neighbour.
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.offset(y: phase.isIdentity || isStill ? 0 : -4).animation(isStill ? Motion.fade : phase.isIdentity ? .smooth(duration: 0.2).delay(0.1) : .easeOut(duration: 0.07)) { $0.opacity(phase.isIdentity ? 1 : 0) }
    }
}
extension Transition where Self == RowComes { static var row: RowComes { RowComes() } }

extension AnyTransition {
    /// A second line under a name: the row grows first and the words come into the room it made, so they never stand on the row below. They are gone before it closes.
    @MainActor static var second: AnyTransition { Motion.isStill ? .opacity : .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.15).delay(0.14)), removal: .opacity.animation(.easeOut(duration: 0.08))) }
}
extension View {
    /// A Mac that is not reached now: its picture and level at 55%, in the place where they were. It comes back to full strength the same way.
    func away(_ isAway: Bool, to strength: Double = 0.55) -> some View { modifier(Away(isAway: isAway, strength: strength)) }
    /// Words that change in their place: when a Mac was last seen, until when it is free, when a limit starts again. The old ones fade into the new.
    func changesWords(_ words: String) -> some View { contentTransition(.opacity).moves(Motion.move, value: words) }
    /// One swell, 0.85 to 1, for a mark that says something has just come in. `trigger` changes when it does; the first value plays nothing.
    func swells<V: Equatable>(on trigger: V) -> some View { modifier(Swells(trigger: trigger)) }
}
private struct Away: ViewModifier {
    let isAway: Bool, strength: Double
    @Environment(\.accessibilityReduceMotion) private var isStill
    @Environment(\.faceLooks) private var faceLooks
    /// While the face looks over the list, the list comes back under its eyes. Only the strength waits: a row that moves in the same moment moves with its name.
    func body(content: Content) -> some View { content.animation(isStill ? Motion.fade : faceLooks ? Motion.refill.delay(0.7) : .smooth(duration: 0.4)) { $0.opacity(isAway ? strength : 1) } }
}
extension EnvironmentValues { @Entry var faceLooks = false }
private struct Swells<V: Equatable>: ViewModifier {
    let trigger: V
    @State private var size = 1.0
    @Environment(\.accessibilityReduceMotion) private var isStill
    func body(content: Content) -> some View {
        content.scaleEffect(size).onChange(of: trigger) {
            guard !isStill else { return }
            var t = Transaction(animation: nil); t.disablesAnimations = true; withTransaction(t) { size = 0.85 }
            withAnimation(Motion.flip) { size = 1 }
        }
    }
}
/// The VPN on one app: a small shield at the corner of its icon once a connection through the VPN is proven. Until then, and when off, the icon alone.
struct VPNMark<Content: View>: View {
    enum State { case off, waiting, through }
    let state: State; var size: CGFloat = 26
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var isStill
    var body: some View {
        // The icon keeps its size and place whatever the state is. While it waits, the words beside it say so.
        content.frame(width: size, height: size).overlay(alignment: .bottomTrailing) {
            Image(systemName: "checkmark.shield.fill").font(.system(size: 10 * size / 22, weight: .semibold)).symbolRenderingMode(.palette).foregroundStyle(.white, .tint)
                .background { Image(systemName: "shield.fill").font(.system(size: 13 * size / 22)).foregroundStyle(.background) }
                .scaleEffect(state == .through || isStill ? 1 : 0.4).opacity(state == .through ? 1 : 0).offset(x: 3 * size / 22, y: 3 * size / 22).accessibilityHidden(true)
        }
        .animation(isStill ? Motion.fade : Motion.flip, value: state)
    }
}
/// A chat that is not saved yet is a thin open circle; once the copy is checked a tick is drawn in its place.
struct SavedTick: View {
    let isSaved: Bool; var size: CGFloat = 12
    @Environment(\.accessibilityReduceMotion) private var isStill
    var body: some View {
        ZStack {
            Circle().strokeBorder(PanelLook.quiet, lineWidth: 1).opacity(isSaved ? 0 : 0.6)
            Tick().trim(from: 0, to: isSaved ? 1 : 0).stroke(PanelLook.quiet, style: .init(lineWidth: 1.5, lineCap: .round, lineJoin: .round)).opacity(isSaved ? 1 : 0).padding(1.5)
        }
        .frame(width: size, height: size).animation(isStill ? Motion.fade : .smooth(duration: 0.25), value: isSaved).accessibilityHidden(true)
    }
    private struct Tick: Shape { func path(in r: CGRect) -> Path { Path { p in p.move(to: .init(x: r.minX, y: r.minY + 0.55 * r.height)); p.addLine(to: .init(x: r.minX + 0.36 * r.width, y: r.minY + 0.9 * r.height)); p.addLine(to: .init(x: r.maxX, y: r.minY + 0.12 * r.height)) } } }
}
/// Every line of a page comes in once for each opening of its window, never again when the page is only visited again.
@MainActor enum Arrivals {
    private static var seen: Set<String> = []
    static func isFirst(_ id: String) -> Bool { seen.insert(id).inserted }
    static func windowOpens() { seen = [] }
}
