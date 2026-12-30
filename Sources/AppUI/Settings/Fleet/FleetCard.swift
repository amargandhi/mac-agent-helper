import SwiftUI
import HelperCore
import struct SwiftUI.Text

struct FleetCard: View {
    let f: FleetSettings
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let said = store.fleetSaid[f.about], retry = said?.outcome.again.isEmpty == false
        SettingsCard(note: retry ? FleetWords.unchanged : nil) {
            ForEach(f.macs) { mac in
                let result = said?.result(mac.id), needsFile = f.about == .vpn && mac.need == .file
                let warning = result.map { !$0.result.isFine && !$0.result.isAway } ?? (mac.state == .older)
                let state = result.map(FleetWords.result) ?? FleetWords.state(mac.state)
                let detail = SettingsWords.join(state, needsFile && result?.result != .needsFile ? FleetWords.file : nil, needsFile && !mac.isHere ? SettingsWords.vpnElsewhere : nil, mac.need == .permission ? FleetWords.permission : mac.need == .setup && result?.result != .needsSetup ? PanelWords.notSetUp : nil)
                SettingsLine(SettingsWords.mac(mac.title), detail, level: warning ? .fast : .calm, icon: { MacIcon(mac.id, mac.title) }) {
                    if needsFile && mac.isHere { Button(FleetWords.here) { Motion.run(Motion.move) { store.aim = .here } } }
                }
                if needsFile && !mac.isHere { VPNFileHelp() }
            }
            if retry { CardFoot { ActButton(SettingsWords.tryAgain, key: f.about.key) { await store.tryAgain(f.about) } } }
            if let p = store.problems[f.about.key] { ProblemNote(p).padding(.horizontal, SettingsLook.pad) }
        }
    }
}
