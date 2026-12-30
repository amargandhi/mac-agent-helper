import AppKit
import SwiftUI

/// The panel's few sizes, in one place. Rows highlight inside an inset, so text lines up at `edge` everywhere.
enum PanelLook {
    static let inset: CGFloat = 6, pad: CGFloat = 10
    static let edge = inset + pad
    /// The panel's own corner less the inset, so every fill inside it runs parallel to its edge.
    static let corner: CGFloat = panelCorner - inset
    static let panelCorner: CGFloat = 16
    static let icon: CGFloat = 22, smallIcon: CGFloat = 18, iconGap: CGFloat = 10
    /// Beyond the figures of a row, for the mark that says it opens.
    static let markRoom: CGFloat = 12
    /// Where a name starts, after its icon.
    static let indent = icon + iconGap
    /// LANE: use Motion.move and Motion.quick.
    static let change = Motion.move
    static let arrive = Motion.fade

    static let name = Font.body, strong = Font.body.weight(.medium)
    static let note = Font.subheadline
    static let heading = Font.system(size: 12, weight: .medium)
    /// The strongest thing in a row, and the same name where it stands under a Mac.
    static let rowName = Font.system(size: 13, weight: .semibold), innerName = Font.system(size: 13)
    static let second = ChartType.small

    static func fill(_ l: PanelPicture.Level) -> AnyShapeStyle {
        switch l { case .old: AnyShapeStyle(.tertiary); case .calm: AnyShapeStyle(.tint); case .fast: AnyShapeStyle(.orange); case .critical: AnyShapeStyle(.red) }
    }
    static func text(_ l: PanelPicture.Level) -> Color { switch l { case .critical: Look.badText; case .fast: Look.warnText; default: quiet } }
    /// For second lines. The system's secondary colour falls under 4.5 to 1 on glass, so this one is stronger, and stronger again with Increase Contrast.
    static let quiet = Color(nsColor: NSColor(name: nil) { a in
        let all: [NSAppearance.Name] = [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua], best = a.bestMatch(from: all) ?? .aqua
        return quiet(dark: best == .darkAqua || best == .accessibilityHighContrastDarkAqua, loud: best == .accessibilityHighContrastAqua || best == .accessibilityHighContrastDarkAqua)
    })
    /// A fine picture that is on. The system's accent falls under 3 to 1 on dark glass over a light desktop and on light glass over a dark one, so it goes a little towards the ink.
    static let on = Color(nsColor: NSColor(name: nil) { a in let dark = a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua; return NSColor.controlAccentColor.blended(withFraction: dark ? 0.42 : 0.18, of: dark ? .white : .black) ?? .controlAccentColor })
    static func quiet(dark: Bool, loud: Bool) -> NSColor { NSColor(white: dark ? 1 : 0, alpha: dark ? (loud ? 0.92 : 0.74) : (loud ? 0.88 : 0.68)) }
    /// Under the words and over the glass, so a dark picture behind a light panel cannot make it hard to read. Solid with Reduce Transparency.
    static func backing(dark: Bool, solid: Bool) -> Color { Color(white: dark ? 0.12 : 0.97, opacity: solid ? 1 : dark ? 0.62 : 0.8) }
}

/// The few heights that change with the owner's spacing and with a short screen.
struct PanelSizes: Equatable {
    /// `group`: between one Mac and the next. `isCompact`: an account is its name, its bar and its time.
    var heading: CGFloat = 26, row: CGFloat = 32, footer: CGFloat = 32, gap: CGFloat = 8, group: CGFloat = 10, isCompact = false
    init(isCompact: Bool, isShort: Bool) {
        self.isCompact = isCompact
        if isShort { heading = 22; gap = 4; group = 4; row = 28 } else if isCompact { gap = 6; group = 6; row = 28 }
    }
}
extension EnvironmentValues { @Entry var panelSizes = PanelSizes(isCompact: false, isShort: false) }
