import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// A new target starts with fresh controls, including any unsaved text or previous VPN check.
struct AimedPage<Content: View>: View {
    let about: FleetSettings.About
    @ViewBuilder let content: Content
    @Environment(SettingsStore.self) private var store
    private struct Watch: Equatable { let target: SettingsAim, seen: Bool }
    var body: some View {
        let target = store.aim, ids = store.otherMacs.map(\.id), watch = Watch(target: store.aim, seen: store.isWatched)
        SettingsPage {
            MacAimLine()
            VStack(alignment: .leading, spacing: 24) {
                if target == .all {
                    if let f = store.settings(about) {
                        FleetCard(f: f)
                        if about == .awake { FleetAwake(f: f) } else { FleetVPN(f: f) }
                    } else {
                        SettingsCard { SettingsLine(SettingsWords.allMacs, SettingsWords.noReply, keys: [about.key]) }
                    }
                } else { content }
            }
            .id(target)
        }
        .onAppear { if !store.model.isPreview { store.aim = .here } }
        .onDisappear { store.leavePage() }
        .onChange(of: ids) { _, list in
            if list.isEmpty || store.far.map({ !list.contains($0) }) == true { store.aim = .here }
        }
        .task(id: watch) { await store.watchPage(about, on: target) }
        .task(id: watch) {
            // The local helper can still say a Mac needs a file while that Mac is away.
            if about == .vpn, target.far != nil { await store.watch("fleet-settings", ["about": "vpn"]) }
        }
    }
}

struct MacAimLine: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        if let me = store.me, (store.model.fleet?.macs.count ?? 0) > 1 {
            let id = store.far ?? me.id
            SettingsCard {
                SettingsLine(ConnectionWords.mac, icon: {
                    if store.aim == .all { LineSymbol(Part.macs.name) } else { MacIcon(id, store.title(ofMac: id)) }
                }) {
                    Picker(ConnectionWords.mac, selection: Binding { store.aim } set: { choice in Motion.run(Motion.move) { store.aim = choice } }) {
                        Text(SettingsWords.allMacs).tag(SettingsAim.all)
                        Divider()
                        Text(SettingsWords.mac(me.title)).tag(SettingsAim.here)
                        ForEach(store.otherMacs) { Text(SettingsWords.mac($0.title)).tag(SettingsAim.mac($0.id)) }
                    }
                    .labelsHidden().fixedSize().accessibilityLabel(ConnectionWords.mac)
                }
            }
        }
    }
}

struct MissingMacReport: View {
    let id: String
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let title = SettingsWords.mac(store.title(ofMac: id)), live = store.otherMacs.first { $0.id == id }?.state == .live
        SettingsCard { SettingsLine(title, live ? FleetWords.older : SettingsWords.noReply, icon: { MacIcon(id, title) }) { EmptyView() } }
    }
}
