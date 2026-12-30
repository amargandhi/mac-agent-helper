import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Sharing chats with the other Macs: one switch, the Macs it is for, and how each of them stands. Off until a person ticks a Mac by its name.
struct SharingCard: View {
    @Environment(SettingsStore.self) private var store
    @State private var question: Question?
    @State private var isStopping = false
    private let key = SettingsStore.key(SettingsStore.sharing)
    private struct Question: Identifiable { let id = UUID(), ticked: [PeerSpec] }
    var body: some View {
        let isOn = store.sharesChats
        // With no other Mac there is nobody to share with. If it is on all the same, it can still be stopped here.
        if store.field(SettingsStore.sharing) != nil, isOn || !store.peers.isEmpty {
            SettingsCard(SettingsWords.sync, note: isOn ? SettingsWords.sharingStays : SettingsWords.chatsNote) {
                SettingsLine(SettingsWords.share, store.hasOldSharing ? SettingsWords.updateApp : isOn ? nil : SettingsWords.sharingOff, keys: [key], icon: { LineSymbol(Part.sync.name) }) {
                    HStack(spacing: 8) {
                        if store.running.contains(key) { ProgressView().controlSize(.mini) }
                        // On only opens the question, so the switch stays where it is until Macs were named there. Off is done at once.
                        Toggle(SettingsWords.share, isOn: Binding { isOn && !isStopping } set: { if $0 { question = Question(ticked: []) } else { stop() } }).toggleStyle(.switch).labelsHidden().controlSize(.small)
                            .disabled(store.isDown || store.hasOldSharing || store.running.contains(key))
                    }
                }
                if isOn {
                    ForEach(store.peers) { p in SharedMacLine(peer: p) { question = Question(ticked: store.peers.filter { store.sharedWith.contains($0.id) } + [p]) } }
                    OwnCopiesLine()
                    SharedFolder()
                    FieldLine("macs.share_every_min", symbol: "timer")
                    SyncLine()
                }
            }
            .moves(Motion.move, value: isOn)
            .sheet(item: $question) { SharingSheet(ticked: $0.ticked) }
        }
    }
    private func stop() {
        guard !isStopping else { return }
        isStopping = true; Task { await store.stopSharing(); isStopping = false }
    }
}
/// One other Mac: whether it is chosen here, and what came of it. Off is done at once. On is a yes for one more Mac, so it asks as the first one did.
private struct SharedMacLine: View {
    let peer: PeerSpec, ask: () -> Void
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let s = store.chatSharing(peer), title = SettingsWords.mac(peer.title), key = SettingsStore.shareKey(peer.id)
        SettingsLine(title, SettingsWords.sentence(s.words), level: s.level, keys: [key], icon: { MacIcon(peer: peer) }) {
            HStack(spacing: 8) {
                if store.running.contains(key) { ProgressView().controlSize(.mini) }
                Toggle(title, isOn: Binding { store.sharedWith.contains(peer.id) } set: { if $0 { ask() } else { Task { await store.copyChats(peer, false) } } }).toggleStyle(.switch).labelsHidden().controlSize(.small)
                    .disabled(store.isDown || store.hasOldSharing || store.running.contains(key))
            }
        }
        .moves(Motion.fade, value: s.state)
    }
}
/// This Mac's own chats on their way to the folder. Said only once another Mac has agreed: until then nothing of them is opened.
private struct OwnCopiesLine: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        if store.hasSharedFolder, let own = store.ownCopies, own.error?.contains(ChatSharing.nobody) != true, store.peers.contains(where: { [.checking, .trouble, .partial, .copied].contains(store.chatSharing($0).state) }) {
            let r = CopyResult(own, isRunning: store.me?.sync?.running == true), id = store.myID, title = store.me?.title ?? store.config?.macTitle ?? ""
            SettingsLine(SettingsWords.mac(title), SettingsWords.join(SettingsWords.sentence(r.words), SettingsWords.thisMac), level: r.level, icon: { MacIcon(id, title) }) { EmptyView() }
        }
    }
}
private struct SyncLine: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let s = store.me?.sync, bad = store.peers.filter { store.chatSharing($0).state == .trouble }.compactMap { p in s?.perPeer.first { $0.id == p.id } }.map { CopyResult($0, isRunning: false) }
        SettingsLine(SettingsWords.lastSync, CopyResult.sum(s, bad), level: !bad.isEmpty ? .fast : .calm, keys: ["sync", "force"], icon: { LineSymbol(Symbols.search) }) {
            HStack(spacing: 8) {
                ActButton(SettingsWords.syncNow, key: "sync") { await store.run("sync", "sync") }
                MoreMenu(SettingsWords.sync) { Button(SettingsWords.fullSync) { Task { await store.run("force", "sync", ["force": true]) } } }
            }
            .disabled(store.isDown || s?.running == true || store.sharedWith.isEmpty)
        }
    }
}
/// Which Macs to share with, and what goes to them. When sharing is turned on nothing is ticked, also when something was chosen once before: a yes is given here, by name, or not at all.
struct SharingSheet: View {
    @Environment(SettingsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var ticked: [String: PeerSpec]
    private let key = SettingsStore.key(SettingsStore.sharing)
    init(ticked: [PeerSpec] = []) { _ticked = State(initialValue: Dictionary(ticked.map { ($0.id, $0) }) { a, _ in a }) }
    var body: some View {
        let isBusy = store.running.contains(key)
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(SettingsWords.sharingChoose).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(SettingsWords.sharingBothEnds).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                SettingsCard { ForEach(store.peers) { line($0) } }
            }
            .scrollBounceBehavior(.basedOnSize).frame(maxHeight: 230).fixedSize(horizontal: false, vertical: true).disabled(isBusy)
            SettingsCard { SharedFolder() }
            SharingWarning()
            if let p = store.problems[key] { ProblemNote(p) }
            HStack {
                Spacer()
                Button(SettingsWords.cancel, role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).disabled(isBusy)
                ActButton(SettingsWords.sharingStart(ticked.count), key: key, isMain: true) { await start() }.keyboardShortcut(.defaultAction).disabled(ticked.isEmpty || store.isDown)
            }
        }
        .padding(20).frame(width: 460).interactiveDismissDisabled(isBusy).onAppear { store.clear(key) }
        // A Mac taken off the list meanwhile is not shared with, and the button does not count it.
        .onChange(of: store.peers.map(\.id)) { _, now in ticked = ticked.filter { now.contains($0.key) } }
    }
    private func line(_ p: PeerSpec) -> some View {
        let title = SettingsWords.mac(p.title), mac = store.model.fleet?.macs.first { $0.id == p.id }
        return SettingsLine(title, SettingsWords.join(MacLook.model(p, mac), mac.map { ConnectWords.way($0, hasNotes: store.readsNotes) } ?? ConnectWords.away(nil)), icon: { MacIcon(peer: p) }) {
            Toggle(title, isOn: Binding { ticked[p.id] != nil } set: { ticked[p.id] = $0 ? p : nil }).toggleStyle(.checkbox).labelsHidden()
        }
    }
    private func start() async {
        guard await store.startSharing(Array(ticked.values)) else { return }
        dismiss()
        // The first round goes at once, so the page soon says which Mac still has to agree. Without a folder it could only say that one is missing.
        if store.hasSharedFolder { Task { await store.run("sync", "sync") } }
    }
}
/// What a yes means, said wherever one can be given: chats go as they are, and what went does not come back.
struct SharingWarning: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelNoteLine(text: SettingsWords.sharingWhole, level: .fast)
            Text(SettingsWords.sharingStays).font(PanelLook.note).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
/// Where shared chats go: one of the places that are already set up.
private struct SharedFolder: View {
    @Environment(SettingsStore.self) private var store
    private static let key = "shared-folder"
    var body: some View {
        let id = store.config?.libraryRootID, now = store.roots.first { $0.id == id }
        SettingsLine(SettingsWords.sharedFolder, now.map { ShortPath.of($0.path) } ?? SettingsWords.chooseShared, level: now == nil ? .fast : .calm, keys: [Self.key], icon: { LineSymbol("folder") }) {
            Menu(now.map { HelperCore.Text.safe($0.title, max: 24) } ?? SettingsWords.choose) {
                ForEach(store.roots) { r in Toggle(HelperCore.Text.safe(r.title, max: 40), isOn: Binding { r.id == id } set: { if $0 { Task { await store.run(Self.key, "set", ["libraryRootID": .string(r.id)]) } } }) }
            }
            .fixedSize().disabled(store.running.contains(Self.key) || store.roots.isEmpty).accessibilityLabel(SettingsWords.sharedFolder)
        }
    }
}
