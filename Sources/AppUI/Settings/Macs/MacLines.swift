import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// The Macs already added, nearby discovery, then Remote Login and explicit SSH names.
struct MacLines: View {
    @Environment(SettingsStore.self) private var store
    @State private var sheet: Sheet?
    @State private var showsNearby = false
    private enum Sheet: Identifiable { case new, edit(PeerSpec); var id: String { if case .edit(let p) = self { p.id } else { "" } }; var peer: PeerSpec? { if case .edit(let p) = self { p } else { nil } } }
    var body: some View {
        Group {
            ForEach(store.peers) { p in PeerLine(peer: p) { sheet = .edit(p) } }
            if store.knowsPeers {
                let empty = store.peers.isEmpty && store.found == nil
                SettingsLine(empty ? SettingsWords.noMacs : SettingsWords.findMacs, SettingsWords.nearbyDetail, icon: {
                    if empty { LiveFace(.noMacs, side: 28, toward: .init(dx: 1, dy: 0), once: "noMacs") }
                    else { LineSymbol(Part.macs.name) }
                }) {
                    Button(SettingsWords.findNearbyMacs) { showsNearby = true }
                        .fixedSize().disabled(store.isDown || store.running.contains("discover"))
                        .sheet(isPresented: $showsNearby) { NearbyMacPicker(store: store) }
                }
            }
            if let new = store.newMacs {
                ForEach(Array(new.enumerated()), id: \.element.id) { i, p in FoundLine(peer: p).arrives(i, id: "macs.\(p.id)") }
                if new.isEmpty, !store.running.contains("discover") { SettingsLine(SettingsWords.noNewMacs, icon: { LineSymbol(Symbols.search) }) { EmptyView() } }
            }
            if store.running.contains("discover") { WaitLine(SettingsWords.looking) }
            // Before the settings have arrived nobody knows which Macs there are. With the helper down, the card above says so.
            else if !store.knowsPeers { if !store.isDown { WaitLine(SettingsWords.checkingHelper) } }
            else {
                SettingsLine(SettingsWords.remoteLogin, SettingsWords.findDetail, keys: ["discover"], icon: { LineSymbol(Symbols.search) }) {
                    // One over the other in every language: side by side, shorter words took the room of the sentence beside them.
                    VStack(alignment: .trailing, spacing: 6) { sshActions }
                }
            }
        }
        .sheet(item: $sheet) { MacSheet(peer: $0.peer) }
    }
    @ViewBuilder private var sshActions: some View {
        ActButton(SettingsWords.findBySSH, key: "discover") { await store.findMacs() }
        Button(SettingsWords.addBySSH) { sheet = .new }.fixedSize()
    }
}
private struct FoundLine: View {
    let peer: PeerSpec
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let key = "peer/" + peer.id
        SettingsLine(SettingsWords.mac(peer.title), MacLook.line(peer), keys: [key], icon: { MacIcon(peer: peer) }) {
            ActButton(SettingsWords.add, key: key, spoken: "\(SettingsWords.add) \(peer.title)", isMain: true) { _ = await store.savePeer(key, id: peer.id, title: peer.title, hosts: peer.hosts, syncChats: false) }
        }
        .help(MacLook.addresses(peer))
    }
}
enum MacLook {
    @MainActor static func symbol(_ title: String, _ model: String = "", code: String? = nil) -> String { var m = MacSnapshot(id: "", title: title, model: model.isEmpty ? guess(title) : model); m.modelCode = code; return PanelFacts.symbol(m) }
    /// Before a Mac has said what it is, its name may: “Air” is a MacBook Air.
    private static func guess(_ title: String) -> String {
        let words = title.lowercased().split { !$0.isLetter }
        return words.contains { $0 == "air" || $0.hasPrefix("macbook") } ? "MacBook" : words.contains("mini") ? "Mac mini" : ""
    }
    /// What a person can tell it by. Its addresses are for whoever looks closer: under the pointer, and in Edit once it is added.
    @MainActor static func line(_ p: PeerSpec, _ mac: MacSnapshot? = nil) -> String {
        MacPicture.name(mac?.modelCode ?? p.modelCode) ?? mac.flatMap { $0.model.isEmpty ? nil : HelperCore.Text.safe($0.model, max: 40) } ?? (p.hosts == [p.title] ? SettingsWords.addedByName : SettingsWords.onNetwork)
    }
    /// Which model it is, or the kind its name gives away. Nil: nobody knows yet. How it was found is no answer to that.
    @MainActor static func model(_ p: PeerSpec, _ mac: MacSnapshot? = nil) -> String? {
        MacPicture.name(mac?.modelCode ?? p.modelCode) ?? mac.flatMap { $0.model.isEmpty ? nil : HelperCore.Text.safe($0.model, max: 40) } ?? { let g = guess(p.title); return g.isEmpty ? nil : g }()
    }
    /// How it was found and where it is tried, for the tooltip: a list of Macs says what each is.
    @MainActor static func found(_ p: PeerSpec) -> String { let l = line(p); return [l == model(p) ? nil : l, addresses(p)].compactMap(\.self).joined(separator: "\n") }
    static func addresses(_ p: PeerSpec) -> String { SettingsWords.addresses(p.hosts.map { HelperCore.Text.safe($0, max: 40) }) }
}
/// The picture of one Mac, in the room a line has for an icon. Every line that is a Mac uses it, so that Mac looks the same everywhere.
struct MacIcon: View {
    let id: String, title: String; var code: String?, size: CGFloat = 25
    @Environment(SettingsStore.self) private var store
    init(_ id: String, _ title: String, code: String? = nil, size: CGFloat = 25) { self.id = id; self.title = title; self.code = code; self.size = size }
    init(peer p: PeerSpec) { self.init(p.id, p.title, code: p.modelCode) }
    init(_ m: MacSnapshot) { self.init(m.id, m.title, code: m.modelCode) }
    var body: some View { let m = store.model.fleet?.macs.first { $0.id == id }, c = m?.modelCode ?? code ?? store.peers.first { $0.id == id }?.modelCode; MacPicture(code: c, symbol: MacLook.symbol(m?.title ?? title, m?.model ?? "", code: c), size: size) }
}
private struct PeerLine: View {
    let peer: PeerSpec, edit: () -> Void
    @Environment(SettingsStore.self) private var store
    @Environment(SettingsNavigator.self) private var navigator
    @State private var asksToRemove = false
    private var key: String { "peer/" + peer.id }
    /// Without this Mac the VPN would stop, so that has to be settled first, even when the VPN is off.
    private var carriesVPN: Bool { store.field("vpn.kind")?.value == "ssh" && store.field("vpn.server")?.value?.string == peer.id }
    private var mac: MacSnapshot? { store.model.fleet?.macs.first { $0.id == peer.id } }
    private var state: (String, PanelPicture.Level) {
        // Every Mac alike: what it is, then how it is reached or when it was last there. One that is away is usual, so it is said quietly.
        (SettingsWords.join(MacLook.model(peer, mac), mac.map { ConnectWords.way($0, hasNotes: store.readsNotes) } ?? ConnectWords.away(nil)), mac?.state == .live ? .calm : .old)
    }
    var body: some View {
        let busy = store.running.contains(key)
        SettingsLine(SettingsWords.mac(peer.title), SettingsWords.sentence(SettingsWords.join(state.0, store.notes[key])), level: state.1, keys: [key, "here/" + peer.id], icon: { MacIcon(peer: peer) }) {
            HStack(spacing: 8) {
                if busy { ProgressView().controlSize(.mini) }
                MoreMenu(peer.title) {
                    Button(PanelWords.rename) { store.openName("mac", peer.id) }
                    Button(SettingsWords.testConnection) { Task { if await store.testPeer(key, peer) { store.say(key, SettingsWords.replied(nil)) } } }   // each SSH name is tried now, and nothing is saved
                    Button(SettingsWords.edit, action: edit)
                    HereMenu(mac: mac, id: peer.id)
                    Divider()
                    Button(SettingsWords.removeMenu, role: .destructive) { asksToRemove = true }
                }
                .disabled(busy)
            }
        }
        .named(store.naming("mac", peer.id)).help([HereSaid.until(mac), MacLook.addresses(peer)].compactMap(\.self).joined(separator: "\n"))
        .confirmationDialog(SettingsWords.removeMac(peer.title), isPresented: $asksToRemove) {
            if carriesVPN { Button(SettingsWords.openVPN) { navigator.tab = .vpn } } else { Button(SettingsWords.removeMacButton, role: .destructive) { Task { await store.run(key, "peer-remove", ["id": .string(peer.id)]) } } }
        } message: { Text(carriesVPN ? SettingsWords.vpnUsesMac : Beside.sentences([SettingsWords.removeMacBody, SettingsWords.appStays])) }
    }
}
/// Add a Mac by its SSH names, or change the names and their order.
struct MacSheet: View {
    let peer: PeerSpec?
    @Environment(SettingsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var routes: [Route]
    private let key = "mac-sheet"
    private struct Route: Identifiable { let id = UUID(); var host: String }
    init(peer: PeerSpec?) {
        self.peer = peer; _title = State(initialValue: peer?.title ?? ""); _routes = State(initialValue: (peer?.hosts ?? [""]).map { Route(host: $0) })
    }
    private var hosts: [String] { routes.map { $0.host.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(peer == nil ? SettingsWords.addMac : SettingsWords.editMac).font(.title3.weight(.semibold))
            LabeledContent(SettingsWords.name) { TextField(SettingsWords.name, text: $title, prompt: Text("Mac mini")).labelsHidden().accessibilityLabel(SettingsWords.name) }
            VStack(alignment: .leading, spacing: 6) {
                Text(SettingsWords.sshNames)
                ForEach($routes) { $r in
                    HStack(spacing: 4) {
                        TextField(SettingsWords.sshName, text: $r.host, prompt: Text(SettingsWords.sshExample)).labelsHidden().autocorrectionDisabled().accessibilityLabel(SettingsWords.sshName)
                        Group {
                            act(SettingsWords.tryEarlier, "arrow.up", r.host) { shift(r.id, by: -1) }.disabled(r.id == routes.first?.id)
                            act(SettingsWords.tryLater, "arrow.down", r.host) { shift(r.id, by: 1) }.disabled(r.id == routes.last?.id)
                            act(SettingsWords.removeName, Symbols.remove, r.host) { routes.removeAll { $0.id == r.id } }.disabled(routes.count == 1)
                        }
                    }
                }
                Button { routes.append(Route(host: "")) } label: { Text(SettingsWords.addName).frame(minHeight: 24).contentShape(.rect) }.buttonStyle(.link)
                Text(SettingsWords.sshHelp + (peer == nil ? " " + SettingsWords.oneWay : "")).font(PanelLook.note).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true)
            }
            if let p = store.problems[key] { ProblemNote(p) }
            HStack {
                Spacer()
                Button(SettingsWords.cancel, role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                ActButton(peer == nil ? SettingsWords.testAndAdd : SettingsWords.testAndSave, key: key, isMain: true) { await save() }.keyboardShortcut(.defaultAction).disabled(hosts.isEmpty)
            }
        }
        .padding(20).frame(width: 440).onAppear { store.clear(key) }
    }
    /// A picture that can be hit, and says which name it is about.
    private func act(_ title: String, _ symbol: String, _ host: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 24, height: 24).contentShape(.rect) }.buttonStyle(.borderless).help(title).accessibilityLabel(PanelWords.join([host.isEmpty ? nil : host, title]))
    }
    private func shift(_ id: UUID, by step: Int) {
        guard let i = routes.firstIndex(where: { $0.id == id }), routes.indices.contains(i + step) else { return }
        Motion.run(Motion.move) { routes.swapAt(i, i + step) }
    }
    private func save() async {
        let n = title.trimmingCharacters(in: .whitespaces)
        if await store.savePeer(key, id: peer?.id, title: n.isEmpty ? hosts[0] : n, hosts: hosts, syncChats: peer == nil ? false : nil) { dismiss() }
    }
}
