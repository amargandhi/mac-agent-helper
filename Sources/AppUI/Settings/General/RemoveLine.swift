import SwiftUI
import struct SwiftUI.Text

/// Takes the app off this Mac. It asks first, and says what stays.
struct RemoveLine: View {
    @State private var asks = false
    @State private var isRunning = false
    @State private var result: RemoveRun.Result?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsLine(SettingsWords.removeApp, icon: { LineSymbol(Symbols.remove) }) {
                Button(isRunning ? SettingsWords.removingApp : SettingsWords.removeAppMenu) { asks = true }.disabled(isRunning)
            }
            if let result, !result.removed { PanelNoteLine(text: Beside.sentences(result.lines), level: .critical).padding(.leading, SettingsLook.toText).padding(.bottom, 6) }
        }
        .confirmationDialog(SettingsWords.removeAppAsk, isPresented: $asks) {
            Button(SettingsWords.removeAppButton, role: .destructive) { remove(false) }
            Button(SettingsWords.removeAppAndSettings, role: .destructive) { remove(true) }
        } message: { Text(SettingsWords.removeAppBody) }
        .alert(SettingsWords.appRemoved, isPresented: .constant(result?.removed == true)) {
            Button(SettingsWords.quitApp) { NSApplication.shared.terminate(nil) }
        } message: { Text(result?.lines.dropFirst().joined(separator: "\n") ?? "") }
    }
    private func remove(_ settingsToo: Bool) {
        isRunning = true; result = nil
        Task { result = await RemoveRun.run(settingsToo: settingsToo); isRunning = false }
    }
}
