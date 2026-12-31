import HelperCore
import SwiftUI
import struct SwiftUI.Text

/// The one line about a new version, at the foot of the menu. There is no line when there is nothing to do.
struct PanelUpdateLine: View {
    let store: PanelStore
    @Environment(\.panelSizes) private var sizes
    var body: some View {
        let flow = UpdateFlow.one
        if let l = store.updateLine {
            if l.act == .none { label(l.text).foregroundStyle(PanelLook.quiet) } else { PanelRow(store: store, stop: .update) { label(l.text) } }
        }
        if flow.phase == .idle, let p = store.controlsPart.updateProblem { PanelNoteLine(text: p, level: .critical).padding(.horizontal, PanelLook.pad) }
    }
    private func label(_ s: String) -> some View {
        HStack(spacing: 7) { Image(systemName: "arrow.down.circle").font(.system(size: 14)).foregroundStyle(PanelLook.quiet).frame(width: PanelLook.icon).accessibilityHidden(true); Text(s).font(PanelLook.note.weight(.medium)).lineLimit(1); Spacer(minLength: 0) }
            .padding(.horizontal, PanelLook.pad).frame(minHeight: sizes.heading)
    }
}
