import SwiftUI

/// LANE: use LimitBar (Charts/LimitParts.swift). BarShape stays.
/// How much of a limit is used. It began as CodexBar's UsageProgressBar (MIT, see ThirdPartyNotices.md).
struct PanelBar: View {
    let used: Double, level: PanelPicture.Level; var height: CGFloat = 4
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        ZStack {
            BarShape(share: 1).fill(.primary.opacity(contrast == .increased ? 0.3 : 0.1))
            BarShape(share: used / 100).fill(PanelLook.fill(level))
        }
        .frame(height: height).accessibilityHidden(true)
    }
}
struct BarShape: Shape {
    var share: Double
    var animatableData: Double { get { share } set { share = newValue } }
    func path(in r: CGRect) -> Path {
        guard share > 0.002 else { return Path() }      // the end of a reset is empty, not a stub that waits for the spring
        let whole = Path(roundedRect: r, cornerRadius: r.height / 2)
        return whole.intersection(Path(CGRect(x: r.minX, y: r.minY, width: max(r.height * 0.75, r.width * min(1, share)), height: r.height)))
    }
}
