import SwiftUI
import HelperCore
import struct SwiftUI.Text

struct MacsTab: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let title = store.me?.title ?? store.config?.macTitle ?? ""
        SettingsPage {
            SettingsCard(SettingsWords.yourMacs) {
                SettingsLine(SettingsWords.mac(title), SettingsWords.join(MacPicture.name(store.me?.modelCode) ?? store.me.flatMap { $0.model.isEmpty ? nil : HelperCore.Text.safe($0.model, max: 40) }, SettingsWords.thisMac), keys: ["here/" + store.myID], icon: { MacIcon(store.myID, title) }) { MoreMenu(title) { Button(PanelWords.rename) { store.openName("mac", store.myID) }; HereMenu(mac: store.me, id: store.myID) } }
                    .named(store.naming("mac", store.myID)).help(HereSaid.until(store.me) ?? "")
                RemoteLoginLine()
                MacLines()
            }
            LinkingCard()
            SharingCard()
        }
        .task(id: store.isWatched) { await store.watch("mailbox") }
    }
}
/// What this Mac knows about one Mac's chat copies. The date is only ever when all of them were surely copied.
struct CopyResult: Equatable {
    enum State { case off, unknown, checking, partial, copied, trouble }
    var state: State, words: String, level: PanelPicture.Level = .calm
    private init(_ s: State, _ w: String) { state = s; words = w }
    init(_ p: PeerSpec, _ s: SyncStatus?) {
        guard p.syncChats else { self.init(.off, SettingsWords.copiesOff); return }
        guard let row = s?.perPeer.first(where: { $0.id == p.id }) else { self.init(.unknown, SettingsWords.noSync); return }
        self.init(row, isRunning: s?.running == true)
    }
    init(_ row: SyncStatus.PeerSync, isRunning: Bool) {
        let last = row.lastSynced.map { SettingsWords.allCopied(When.at($0)) }
        if isRunning { state = .checking; words = SettingsWords.join(SettingsWords.checkingNow, last) }
        else if !row.reachable || row.error != nil { state = .trouble; level = .fast; let before = row.lastSynced.map { SettingsWords.lastFull(When.at($0)) }; words = row.reachable ? [HelperCore.Text.safe(row.error ?? "", max: 160), before.map(SettingsWords.sentence)].compactMap(\.self).joined(separator: " ") : SettingsWords.join(SettingsWords.noReply, before) }
        else { state = last == nil ? .partial : .copied; words = SettingsWords.join(row.conflicts > 0 ? SettingsWords.twoVersions(row.conflicts) : nil, last ?? SettingsWords.neverCopied, row.filesMoved > 0 ? SettingsWords.moved(row.filesMoved, row.bytesMoved) : nil) }
    }
    /// Only trouble counts. A Mac that is away or has not agreed yet is no fault.
    static func sum(_ s: SyncStatus?, _ rows: [CopyResult]) -> String {
        guard let s, s.lastStarted != nil else { return SettingsWords.noSync }
        if s.running { return PanelWords.syncing }
        let bad = rows.count { $0.state == .trouble }
        return SettingsWords.join(s.lastFinished.map(When.at), bad > 0 ? SettingsWords.incomplete(bad) : nil)
    }
}
