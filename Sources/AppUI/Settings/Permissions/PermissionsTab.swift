import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Everything macOS guards that this app uses, each said once with its state. Reading this page never makes macOS ask.
struct PermissionsTab: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let s = store.system, all = PermissionRow.rows(me: store.me, isDown: store.isDown, isChecking: store.model.connection == .connecting, login: s.login, helperBlocked: s.helperBlocked, alerts: s.alerts, roots: store.roots, peers: store.peers)
        SettingsPage {
            ForEach(PermissionRow.Group.allCases, id: \.self) { g in
                let rows = all.filter { $0.group == g }
                if !rows.isEmpty {
                    SettingsCard(g == .system ? SettingsWords.permSystem : g == .files ? SettingsWords.permFiles : SettingsWords.permMacs, note: g == .files ? SettingsWords.permissionsNote : g == .macs ? SettingsWords.remoteLoginWhat : nil) { ForEach(rows) { line($0) } }
                }
            }
            Deeper(SettingsWords.notNeeded) { Text(SettingsWords.notNeededWhat).font(PanelLook.note).foregroundStyle(PanelLook.quiet).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, SettingsLook.pad) }
        }
    }
    private func line(_ r: PermissionRow) -> some View {
        SettingsLine(r.title, r.level == .calm || r.group == .macs ? nil : r.what, icon: { if let p = store.peers.first(where: { "ssh/" + $0.id == r.id }) { MacIcon(peer: p) } else { LineSymbol(r.symbol) } }) {
            HStack(spacing: 10) {
                // A button only where something is lacking. What works has a quiet tick, and what nobody can know says nothing.
                if r.level == .calm { Label(r.state, systemImage: Symbols.chosen).font(PanelLook.note).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize() }
                else { Text(r.state).font(PanelLook.note).foregroundStyle(r.level == .old ? AnyShapeStyle(PanelLook.quiet) : AnyShapeStyle(PanelLook.text(r.level))).monospacedDigit().fixedSize() }
                switch r.level == .calm ? nil : r.fix {
                case .askAlerts: Button(SettingsWords.requestNotifications) { Task { await store.askForAlerts() } }.fixedSize()
                case .login: open(r) { SystemSettings.openLoginItems() }
                case .fullDisk: open(r) { SystemSettings.openFullDisk() }
                case .pane(let p): open(r) { SystemSettings.open(p) }
                case nil: EmptyView()
                }
            }
        }
        .help(r.what).accessibilityElement(children: .contain)
    }
    /// A real button, as on every other page. Where it leads is in its tooltip, and in full for VoiceOver.
    private func open(_ r: PermissionRow, _ act: @escaping () -> Void) -> some View { Button(SettingsWords.open, action: act).fixedSize().help(SettingsWords.openSettingsButton).accessibilityLabel("\(SettingsWords.openSettingsButton), \(r.title)") }
}
