import HelperCore
import SwiftUI

/// Which version this is, on every Mac. Under it the last look for a newer one and the choices about it, once the app has an address for them.
struct UpdatesCard: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        SettingsCard {
            if let g = store.model.me?.update, g.hasSource {
                let flow = UpdateFlow.one, line = flow.line(store.model), looked = g.checkedAt.map { say("Update.checked", PanelWords.when($0, now: Date())) } ?? say("Update.never")
                SettingsLine(AppVersion.line, PanelWords.join([looked, line.map { $0.text } ?? (g.newest == nil || g.failed != nil ? nil : say("Update.current"))]), icon: { LineSymbol("arrow.down.circle") }) {
                    let hasNew = line.map { $0.act != .none } == true
                    Button { if hasNew { flow.click(store.model) } else { flow.check(store.model) } } label: { Text(hasNew ? say("Update.update") : say("Update.check")).opacity(flow.phase == .checking ? 0 : 1).overlay { if flow.phase == .checking { ProgressView().controlSize(.mini) } } }.fixedSize().disabled(flow.phase != .idle)
                }
                if let p = flow.problem(store.model) { PanelNoteLine(text: p, level: .critical).padding(.leading, SettingsLook.toText).padding(.bottom, 6) }
                ForEach(["updates.check", "updates.auto", "updates.agents"], id: \.self) { FieldLine($0) }
            } else { SettingsLine(AppVersion.line, store.model.me?.update == nil ? nil : say("Settings.version.none"), icon: { LineSymbol("info.circle") }) { EmptyView() } }
        }
        .textSelection(.enabled)
    }
}
/// The version and build of the app that is open, as its own file says it. The build tells two copies of one version apart.
enum AppVersion {
    static let line = words(Bundle.main.infoDictionary)
    static func words(_ info: [String: Any]?) -> String {
        func one(_ k: String, _ other: String) -> String { (info?[k] as? String).map { HelperCore.Text.safe($0, max: 20) } ?? other }
        return say("Settings.version", one("CFBundleShortVersionString", "1.0.0"), one("CFBundleVersion", "1"))      // a trial copy run by itself has neither
    }
}
