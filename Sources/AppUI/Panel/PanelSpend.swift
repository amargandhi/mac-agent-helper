import SwiftUI
import HelperCore

/// Tokens and the API estimate for today, in one line. A click opens the window, where every other day is.
struct PanelSpend: View {
    let store: PanelStore, spend: PanelPicture.Spend
    @Environment(\.panelSizes) private var sizes
    var body: some View {
        PanelRow(store: store, stop: .today) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(PanelWords.today).font(PanelLook.strong).lineLimit(1).fixedSize()
                    Spacer(minLength: 0)
                    Text(spend.words).monospacedDigit().lineLimit(1).fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(PanelWords.today).font(PanelLook.strong).lineLimit(1)
                    Text(spend.words).font(PanelLook.second).foregroundStyle(PanelLook.quiet).monospacedDigit().lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, PanelLook.pad).padding(.vertical, 4).frame(maxWidth: .infinity, minHeight: sizes.row, alignment: .leading)
        }
        .help(PanelWords.costNote).accessibilityLabel(PanelWords.today).accessibilityValue(spend.words).accessibilityHint(PanelWords.costNote)
    }
}
