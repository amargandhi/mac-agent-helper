import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// The switch for the small scene after a reset, off at first, and a way to see it. The preview plays here with made-up figures and changes nothing.
struct MenuCelebrate: View {
    @Environment(SettingsStore.self) private var store
    @State private var run: Int
    init(shown: Bool = false) { _run = State(initialValue: shown ? 1 : 0) }
    private var panel: CataloguePanel { store.model.panel }
    var body: some View {
        SettingsCard {
            SettingsLine(SettingsWords.celebrate, SettingsWords.celebrateDetail) {
                HStack(spacing: 10) {
                    Button(SettingsWords.preview) { run += 1 }.fixedSize()
                    HelperSwitch(SettingsWords.celebrate, value: panel.celebrates) { on in var p = panel; p.celebrates = on; return await store.arrange(p) }
                }
            }
            if run > 0 { SecondWindScene(play: .sample(isLeft: panel.limits == .left, run: run)).id(run).padding(.horizontal, SettingsLook.pad).padding(.bottom, 14) }
        }
    }
}
