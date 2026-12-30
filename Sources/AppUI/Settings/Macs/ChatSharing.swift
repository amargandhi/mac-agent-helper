import Foundation
import HelperCore

/// Whether chats are shared with one other Mac, from what the helper says. Nothing is guessed: what was not heard is not called on.
struct ChatSharing: Equatable {
    enum State: Equatable {
        case off              // not chosen here
        case unchecked        // chosen here, and no round has ended since
        case checking
        case away             // it did not answer. When it was last there and when its chats were last copied are two dates
        case older            // the app there is from before this one, and it has not said that it shares
        case waits            // it answers, and nobody has turned it on there for this Mac
        case trouble, partial, copied
    }
    var state: State, words: String, level: PanelPicture.Level = .calm

    /// `chosenAt`: when sharing was last chosen here. A round from before that says nothing about it.
    /// Without a folder nothing was asked of the other Mac, and the line of the folder says so once for all of them.
    /// `build`: this Mac's own, to tell that the app there is the older one.
    init(_ p: PeerSpec, isChosen: Bool, sync: SyncStatus?, mac: MacSnapshot?, hasFolder: Bool = true, chosenAt: Date? = nil, build: String? = nil) {
        guard isChosen else { state = .off; words = SettingsWords.off; return }
        let row = sync?.perPeer.first { $0.id == p.id }, last = row?.lastSynced.map { SettingsWords.lastFull(When.at($0)) }
        let isNews = sync?.lastFinished != nil && (chosenAt.map { at in sync?.lastStarted.map { $0 >= at } ?? false } ?? true)
        if sync?.running == true { state = .checking; words = SettingsWords.join(SettingsWords.checkingNow, last); return }
        if let mac, mac.state != .live { state = .away; level = .old; words = SettingsWords.join(ConnectWords.away(mac), last ?? SettingsWords.neverCopied); return }
        guard let row, isNews, hasFolder else { state = .unchecked; words = SettingsWords.join(SettingsWords.notChecked, last); return }
        guard row.reachable else { state = .away; level = .old; words = SettingsWords.join(mac == nil ? ConnectWords.away(nil) : SettingsWords.noReply, last ?? SettingsWords.neverCopied); return }
        if Self.lacksYes(row.error) {
            let isOlder = mac.map { m in m.update.map { UpdateBuild.isNewer(build, than: $0.build) } ?? true } ?? false
            state = isOlder ? .older : .waits; level = .fast
            words = SettingsWords.join(isOlder ? SettingsWords.sharingOlder : SettingsWords.sharingWaits(p.title), last); return
        }
        let r = CopyResult(row, isRunning: false); words = r.words; level = r.level
        state = switch r.state { case .copied: .copied; case .trouble: .trouble; default: .partial }
    }
    /// The engine's sentences for a Mac that answered and gave no yes. `SharingWordsTests` finds each of them in SyncKit, so a new wording there is noticed.
    static let noYes = ["does not share chats with this Mac", "has not said that its chats may be copied"]
    static func lacksYes(_ error: String?) -> Bool { error.map { e in noYes.contains { e.contains($0) } } ?? false }
    /// Said of this Mac's own chats while no other Mac has agreed. The lines of those Macs say it already.
    static let nobody = "No other Mac shares chats with this one now"
}

extension SettingsStore {
    static let sharing = "macs.share_chats", others = "macs.others"
    static func shareKey(_ id: String) -> String { "share/" + id }
    /// On only when the helper's own field says so. `config.syncEnabled` and `PeerSpec.syncChats` can be left from an earlier version, and nobody chose them here.
    var sharesChats: Bool { !hasOldSharing && field(Self.sharing)?.value?.bool == true }
    /// In the middle of an update an older helper still answers. Its field means only that something was saved, and it cannot share.
    var hasOldSharing: Bool { isOlder || me?.update.map { UpdateBuild.isNewer(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String, than: $0.build) } ?? false }
    /// The Macs a person chose, by the field. One that says nothing about it is not chosen.
    var sharedWith: Set<String> { hasOldSharing ? [] : Self.chosen(field(Self.others)) }
    static func chosen(_ f: SetupField?) -> Set<String> { Set((f?.value?.items ?? []).filter { $0["shareChats"]?.bool == true }.compactMap { $0["id"]?.string }) }
    var hasSharedFolder: Bool { config?.libraryRootID.map { id in roots.contains { $0.id == id } } ?? false }
    /// This Mac's own line in the result of a sync: whether its chats went to the folder.
    var ownCopies: SyncStatus.PeerSync? { me?.sync?.perPeer.first { $0.id == config?.macID } }

    func chatSharing(_ p: PeerSpec) -> ChatSharing {
        let at = [field(Self.sharing)?.at, field(Self.others)?.at].compactMap(\.self).max()
        return ChatSharing(p, isChosen: sharesChats && sharedWith.contains(p.id), sync: me?.sync, mac: model.fleet?.macs.first { $0.id == p.id }, hasFolder: hasSharedFolder, chosenAt: at, build: me?.update?.build)
    }

    /// Turns sharing on for exactly the Macs that were ticked, all or nothing. `seen`: those Macs as they stood in the question.
    /// Any that is not ticked is sent as off, so a choice left from earlier never comes along.
    func startSharing(_ seen: [PeerSpec]) async -> Bool {
        let key = Self.key(Self.sharing); guard !seen.isEmpty else { return false }
        return await inTurn(Self.others) {
            await freshList()
            let now = peers
            guard configProblem == nil, reportProblem == nil, seen.allSatisfy({ s in now.contains { $0.id == s.id && $0.uuid == s.uuid } }) else {
                fail(key, configProblem ?? reportProblem ?? Failure(.notMet, SettingsWords.macListChanged)); return false
            }
            let ids = Set(seen.map(\.id))
            return await choose([Self.sharing: true, Self.others: .array(now.map { Self.entry($0, copies: ids.contains($0.id)) })], key: key, only: unchanged)
        }
    }
    /// Needs no other Mac and no list, so it is never refused for being out of date.
    @discardableResult func stopSharing() async -> Bool { await choose([Self.sharing: false]) }

    /// One Mac more or less while sharing is on. Changes only the choice on this Mac, so it also works while the other one is away.
    func copyChats(_ peer: PeerSpec, _ on: Bool) async {
        let key = Self.shareKey(peer.id)
        // The whole list is sent, so the switches of two Macs take turns, and each reads the list first: a Mac added elsewhere must not be dropped.
        await inTurn(Self.others) {
            await freshList()
            guard configProblem == nil, reportProblem == nil, peers.contains(where: { $0.id == peer.id }) else { return fail(key, configProblem ?? reportProblem ?? Failure(.notMet, SettingsWords.macListChanged)) }
            let said = field(Self.others)?.value?.items ?? []
            // The others go back as the field has them. Where it says nothing, nothing is said, and the helper leaves that Mac as it is.
            var values: [String: JSONValue] = [Self.others: .array(peers.map { p in Self.entry(p, copies: p.id == peer.id ? on : said.first { $0["id"]?.string == p.id }?["shareChats"]?.bool) })]
            // With the last Mac gone there is nobody to share with, so it does not go on saying that it is on.
            if !on, sharesChats, sharedWith == [peer.id] { values[Self.sharing] = false }
            await choose(values, key: key, only: unchanged)
        }
    }
    nonisolated static func entry(_ p: PeerSpec, copies: Bool?) -> JSONValue {
        var e: [String: JSONValue] = ["id": .string(p.id), "title": .string(p.title), "hosts": .array(p.hosts.map(JSONValue.string))]
        e["shareChats"] = copies.map(JSONValue.bool); return .object(e)
    }
}
