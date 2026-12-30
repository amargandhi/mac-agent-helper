import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// What this is, which one, and who made it. Plain addresses: nothing in them says where they were pressed.
struct AboutTab: View {
    @Environment(SettingsStore.self) private var store
    static let links: [(symbol: String, title: String, shown: String, to: URL)] = [
        ("at", say("About.x"), "x.com/amargandhi", URL(string: "https://x.com/amargandhi")!),
        ("chevron.left.forwardslash.chevron.right", say("About.github"), "github.com/amargandhi", URL(string: "https://github.com/amargandhi")!),
    ]
    var body: some View {
        SettingsPage {
            VStack(spacing: 4) {
                Image(nsImage: NSApp?.applicationIconImage ?? NSImage()).resizable().frame(width: 96, height: 96).accessibilityHidden(true)
                Text(AppName.current).font(.title.weight(.semibold)).accessibilityAddTraits(.isHeader).padding(.top, 4)
                Text(PanelWords.join([AppVersion.line, Self.kind])).font(PanelLook.note).foregroundStyle(PanelLook.quiet).monospacedDigit().textSelection(.enabled)
                Text(say("About.what")).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 420).padding(.top, 8)
                if UpdateFlow.canCheck(store.model) { UpdateButton().padding(.top, 10) }
            }
            .frame(maxWidth: .infinity).padding(.top, 10)
            SettingsCard { ForEach(Self.links, id: \.shown) { l in SettingsLine(l.title, icon: { LineSymbol(l.symbol) }) { Link(l.shown, destination: l.to).foregroundStyle(Look.link).pointerStyle(.link).accessibilityLabel(l.title) } } }
            Deeper(say("About.thanks")) { Text(verbatim: Acknowledgements.text).font(PanelLook.note).foregroundStyle(PanelLook.quiet).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).padding(.horizontal, SettingsLook.pad) }
        }
    }
    /// A trial copy says so.
    private static let kind = (Bundle.main.object(forInfoDictionaryKey: "AgentHelperBuildKind") as? String).map { HelperCore.Text.safe($0, max: 30) }
}
private struct UpdateButton: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let flow = UpdateFlow.one, line = flow.line(store.model), hasNew = line.map { $0.act != .none } == true
        VStack(spacing: 4) {
            Button { if hasNew { flow.click(store.model) } else { flow.check(store.model) } } label: { Text(hasNew ? say("Update.update") : say("Update.check")).opacity(flow.phase == .checking ? 0 : 1).overlay { if flow.phase == .checking { ProgressView().controlSize(.mini) } } }.disabled(flow.phase != .idle)
            if let t = flow.problem(store.model) ?? line?.text { Text(t).font(PanelLook.note).foregroundStyle(PanelLook.quiet) }
        }
    }
}
