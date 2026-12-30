import SwiftUI
import AppKit

/// Every movement in the app by what it is for. Nothing else names a length.
public enum Motion {
    public static let quick = Animation.smooth(duration: 0.2)                 // letting go, hover out, turning off, the chosen row
    public static let flip = Animation.snappy(duration: 0.3)                  // the person turned something on
    public static let move = Animation.smooth(duration: 0.3)                  // rows, the panel's edge, disclosure
    /// The same length for a window's own frame, which SwiftUI does not move.
    static let moveSeconds = 0.3
    static let wordsGo = Animation.easeOut(duration: 0.15), wordsCome = Animation.easeOut(duration: 0.26).delay(0.12)      // the words of one page of the set-up, and then those of the next
    public static let turn = Animation.smooth(duration: 0.45)                 // a whole page of the set-up, pushed aside by the next
    public static let count = Animation.smooth(duration: 0.35)                // figures, bars and lines that change
    public static let drop = Animation.spring(duration: 0.35, bounce: 0.2)    // a dragged row, let go
    public static let refill = Animation.smooth(duration: 0.6)                // a limit starts again: rare and good
    public static let draw = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.55)   // a chart uncovers once for each opening of its page
    public static let fly = Animation.smooth(duration: 0.7)                   // the mark going to the menu bar, once in the app's life
    public static let fade = Animation.easeOut(duration: 0.15)                // what stands in for movement with Reduce Motion

    @MainActor public static var isStill: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// `still`: what happens instead with Reduce Motion. A fade for things that change, nil for things that only travel.
    @MainActor public static func run(_ a: Animation, still: Animation? = fade, _ change: () -> Void) { withAnimation(isStill ? still : a, change) }
}
extension Motion {
    /// Small moments stay away: Reduce Motion, Low Power Mode, or a Mac that is hot. Read when a moment would begin, so nothing has to be watched.
    @MainActor static var isQuiet: Bool {
        let p = ProcessInfo.processInfo; return isStill || p.isLowPowerModeEnabled || p.thermalState == .serious || p.thermalState == .critical
    }
}

extension View {
    /// Moves when `value` changes, or fades with Reduce Motion. On the smallest view that changes, never on a list or a page.
    func moves<V: Equatable>(_ a: Animation = Motion.count, value: V) -> some View { modifier(Moves(run: a, value: value)) }
}
private struct Moves<V: Equatable>: ViewModifier {
    let run: Animation, value: V
    @Environment(\.accessibilityReduceMotion) private var isStill
    func body(content: Content) -> some View { content.animation(isStill ? Motion.fade : run, value: value) }
}
/// A figure whose digits roll in the direction it changed. The first one is simply there.
struct CountingText: View {
    let text: String, value: Double
    init(_ text: String, value: Double) { self.text = text; self.value = value; _shown = State(initialValue: Said(text: text, value: value)) }
    /// What stands there. It follows in the same update, once it is known whether the figure rolls or counts: laid out as the new figure first, it stood beside its place.
    @State private var shown: Said
    @State private var refill: Refill?
    /// Only ever goes up, one for each reset: taking it back to 0 first would be lost in the same update.
    @State private var at = 0.0
    @Environment(\.accessibilityReduceMotion) private var isStill
    private struct Said: Equatable { var text: String, value: Double }
    var body: some View {
        Counted(text: shown.text, value: shown.value, refill: refill, at: at, isStill: isStill)
            .onChange(of: Said(text: text, value: value)) { old, new in
                refill = nil; shown = new; guard !isStill, let r = Refill(old.text, new.text), new.value < old.value else { return }
                var mine = r; mine.from0 = at; refill = mine; withAnimation(Motion.refill) { at += 1 } completion: { if refill == mine { refill = nil } }
            }
    }
    private struct Counted: View, Animatable {
        let text: String, value: Double, refill: Refill?; var at: Double; let isStill: Bool
        nonisolated var animatableData: Double { get { at } set { at = newValue } }
        var body: some View { Text(refill.map { $0.words(at - $0.from0) } ?? text).monospacedDigit().contentTransition(refill != nil ? .identity : isStill ? .opacity : .numericText(value: value)).animation(refill != nil ? nil : isStill ? Motion.fade : Motion.count, value: text) }
    }
}
/// A limit that starts again: its figure counts with its bar, in the same time, so the two never say different things.
struct Refill: Equatable {
    let from: Int, to: Int, before: String, after: String
    /// Where the count of resets stood when this one began.
    var from0 = 0.0
    /// Only for a share that changes by more than the bar's own measure of a reset, five in a hundred.
    init?(_ old: String, _ new: String) {
        guard new.contains("%") || new.contains("％"), let a = old.firstMatch(of: #/\d+/#), let b = new.firstMatch(of: #/\d+/#), let from = Int(a.0), let to = Int(b.0), from <= 100, to <= 100, abs(from - to) > 5 else { return nil }
        self.from = from; self.to = to; before = String(new[..<b.range.lowerBound]); after = String(new[b.range.upperBound...])
    }
    func words(_ at: Double) -> String { before + String(Int((Double(from) + Double(to - from) * min(max(at, 0), 1)).rounded())) + after }
}
