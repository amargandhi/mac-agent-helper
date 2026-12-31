import SwiftUI
import HelperCore
import struct SwiftUI.Text

struct FleetVPN: View {
    let f: FleetSettings
    @Environment(SettingsStore.self) private var store
    var body: some View {
        SettingsCard {
            if let v = f["vpn.on"] { FleetFlag(f: f, value: v, title: SettingsWords.vpnScope) { LineSymbol(Part.vpn.name) } }
            if let v = f["vpn.block_if_down"] { FleetFlag(f: f, value: v, title: FleetWords.block) { LineSymbol("network.slash") } }
            if let v = f["vpn.server"], !v.macs.isEmpty {
                FleetMenu(f: f, value: v, title: say("Settings.fleet.through"), symbol: Part.macs.name, choices: v.choices ?? []) { x in
                    x.string.map(f.name) ?? SettingsWords.notChosen
                }
            }
        }
        // By destination, on the Macs whose helper knows it.
        let providers = f.values.filter { $0.id.hasPrefix("vpn.provider/") }
        if !providers.isEmpty {
            SettingsCard(ChosenWords.providers, note: ChosenWords.providersWhat) {
                ForEach(providers) { v in
                    let id = String(v.id.dropFirst("vpn.provider/".count))
                    FleetFlag(f: f, value: v, title: ChosenWords.provider(id) ?? HelperCore.Text.safe(id, max: 30)) { if let x = VPNIcon.provider(id) { ProviderIcon(provider: x, size: PanelLook.icon) } else { LineSymbol("building.2") } }
                }
            }
        }
        SettingsCard(ChosenWords.apps, note: ChosenWords.appsWhat) {
            ForEach(f.values.filter { $0.app != nil }) { v in
                if let app = v.app {
                    FleetFlag(f: f, value: v, title: HelperCore.Text.safe(app.title, max: 40)) { AppPicture(path: app.path, id: app.id) }
                }
            }
        }
        SettingsCard(ChosenWords.sites) {
            ForEach(f.values.filter { $0.id.hasPrefix("vpn.site/") }) { v in
                let site = String(v.id.dropFirst("vpn.site/".count))
                FleetFlag(f: f, value: v, title: HelperCore.Text.safe(site, max: 60)) { LineSymbol("globe") }
            }
            AddVPNSite(key: "vpn.site") { await store.fleet("vpn", ["action": "choose", "sites": .object([$0: true])], key: "vpn.site") }
        }
    }
}

/// A VPN file and the administrator's permission belong to the Mac that uses them.
struct RemoteVPN: View {
    let id: String, r: JSONValue?
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let mac = store.settings(.vpn)?.macs.first { $0.id == id }
        if let r { VPNLiveNow(r: r, target: .mac(id)) } else { MissingMacReport(id: id) }
        if mac?.need == .file || r?["state"] == "not_set_up" {
            SettingsCard {
                SettingsLine(FleetWords.file, SettingsWords.vpnElsewhere, icon: { LineSymbol("doc.badge.gearshape") }) { EmptyView() }
                VPNFileHelp()
            }
        }
        if let r { choices(r) }
    }
    @ViewBuilder private func choices(_ r: JSONValue) -> some View {
        ChosenCards(r: r, target: .mac(id))
        if r["on"] == true { ChosenCheck(r: r) }
        SettingsCard(note: ChosenWords.whileAway) {
            SettingsLine(SettingsWords.ifDrops, keys: ["vpn.drop"], icon: { LineSymbol("network.slash") }) {
                if let down = r["ifDown"]?.string, ["stop", "direct"].contains(down) {
                    HelperMenu(SettingsWords.ifDrops, value: down, choices: [("stop", FleetWords.stop), ("direct", FleetWords.direct)]) {
                        await store.vpn("vpn.drop", ["action": "configure", "block_if_down": .bool($0 == "stop")], on: .mac(id)) != nil
                    }
                } else { InfoNote(FleetWords.unknown) }
            }
            if r["file"] == nil || r["file"] == .null { server(r) }
        }
    }
    private func server(_ r: JSONValue) -> some View {
        let now = r["server"]?.string ?? "", others = (store.model.fleet?.macs ?? []).filter { $0.id != id }
        let extra = others.contains { $0.id == now } ? [] : [(now, now.isEmpty ? SettingsWords.chooseMac : SettingsWords.mac(now))]
        return SettingsLine(say("Settings.fleet.through"), SettingsWords.macAwake, keys: ["vpn.server"], icon: { LineSymbol(Part.macs.name) }) {
            HelperMenu(SettingsWords.chooseMac, value: now, choices: extra + others.map { ($0.id, SettingsWords.mac($0.title)) }) { endpoint in
                guard others.contains(where: { $0.id == endpoint }) else { return false }
                return await store.vpn("vpn.server", ["action": "configure", "kind": "ssh", "endpoint": .string(endpoint)], on: .mac(id)) != nil
            }
        }
    }
}
