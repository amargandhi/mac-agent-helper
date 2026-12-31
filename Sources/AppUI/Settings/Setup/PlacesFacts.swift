import Foundation
import HelperCore

/// One Mac and where its copies go, as a page shows it.
struct KeepMac: Identifiable, Equatable {
    let id: String, title: String, code: String?
    var isMine = false
    /// Where this Mac's own copies go. Nil: not chosen, or not known.
    var place: String?, placeSymbol = "folder"
    /// Nothing is chosen, so the picture must not look as if copies were being made.
    var isOpen = false
    /// Too little room, or that Mac does not reach the place now: the way there is broken, and it is said below why.
    var isStuck = false
}
/// Where the chats go, as it stands now: what each Mac can use, what is chosen, and what stands in the way. Worked out here and only drawn by the page, so the page can be drawn in any way.
@MainActor struct PlacesFacts {
    let guide: SetupGuide, store: SettingsStore, r: SetupReport
    /// As the page shows it: what was chosen, or what is proposed while nothing is.
    var draft: SetupDraft { guide.shown(store) }

    // MARK: What there is
    var others: [PeerSpec] { guide.wanted(store) }
    var mine: [DriveInfo] { store.me?.drives ?? [] }
    var myTitle: String { store.me?.title ?? r.title }
    var need: Int64? { guide.need(store) }
    var place: String? { draft.place(r) }
    /// This Mac's places, one for each drive, with the chosen one.
    var spots: [Spot] { Spot.all(r, mine, also: place) }
    /// The one this Mac's copies go to.
    var spot: Spot? { place.flatMap { p in spots.first { $0.value == p } } }
    /// Its drive is not plugged in, or the network drive is not connected. Not said before this Mac's drives are known.
    var isAway: Bool { spot.map { !mine.isEmpty && $0.drive == nil && $0.kind != .internal } ?? false }
    /// It is there, has room and can be written to, so the main button may name it.
    var isUsable: Bool { spot.map { !isAway && !isShut($0, need: need) } ?? false }
    /// Those that every Mac may reach.
    var shared: [Spot] { spots.filter { $0.kind == .network } }
    /// A drive on one Mac cannot take the others' copies, so it is named and not offered.
    var onlyHere: [Spot] { spots.filter { $0.kind == .external } }
    /// Another Mac's places and the one it uses. Nil: it has not said yet.
    func theirs(_ p: PeerSpec) -> (spots: [Spot], place: String?)? {
        guide.farReports[p.id].map { there in let own = draft.far[p.id] ?? SetupDraft.own(there); return (Spot.all(there, guide.drives(p.id, store), also: own), own) }
    }

    // MARK: What is chosen
    var shape: KeepShape? { draft.shape(r) }
    var keeps: Bool { guide.draft.isKeeping(r) }      // chosen, not only shown
    var isDecided: Bool { guide.draft.keeps != nil || r.field("history.on")?.chosen == true }
    var hours: Int { Int(draft.hours(r)) }
    func change(_ f: (inout SetupDraft) -> Void) { guide.change(.history, store, f) }
    /// The first place that can do it is there at once, and is saved only by Finish. When this Mac has room nowhere, its own folder is there and is said to be too small.
    func pick(_ s: KeepShape) {
        let all = Spot.all(r, mine), need = self.need, fits = all.filter { !$0.isReadOnly && !$0.isSmall(for: need) }
        change { d in
            d.keeps = true; d.shape = s
            if s == .one, d.shared == nil { d.shared = fits.first { $0.kind == .network }?.value }
            if s == .each, d.place == nil { d.place = d.place(r) ?? (fits.last { $0.kind == .internal } ?? fits.first { $0.kind == .external } ?? all.last { $0.kind == .internal } ?? all.first { $0.kind != .network })?.value }
        }
    }
    /// This Mac's own place.
    func keep(at path: String) { change { $0.keeps = true; $0.shape = .each; $0.place = path } }
    func keepNothing() { change { $0.keeps = false } }
    /// One place for all. False, and nothing is changed: only a folder on a network drive is one every Mac can reach.
    func share(_ path: String) -> Bool {
        guard PlaceMatch.drive(holding: path, in: mine)?.kind == .network else { return false }
        change { $0.shared = path }; return true
    }

    // MARK: What stands in the way
    private var far: [(peer: PeerSpec, place: FarPlace)] { others.map { ($0, guide.far($0.id, store, draft)) } }
    /// They will ask on their own screens. One that is being installed is asked once it answers.
    var willAsk: [PeerSpec] { place == nil ? [] : far.filter { if case .ask = $0.place { true } else { $0.place == .unread && guide.isComing($0.peer.id) } }.map(\.peer) }
    /// This Mac's place has too little room for what there is.
    var isTooSmall: Bool { spots.first { $0.value == place }?.isSmall(for: need) == true }
    /// They have not said what they can use, and are not being installed now.
    var silent: [PeerSpec] { others.filter { theirs($0) == nil && !guide.isComing($0.id) } }
    /// They do not reach the place all are to use.
    var unreached: [PeerSpec] { shape == .one && drive != nil ? far.filter { $0.place == .unreached }.map(\.peer) : [] }

    // MARK: Words and the picture
    /// What there is to copy, and how much room that takes here.
    var found: String? {
        guard let me = r.chats?[r.mac] else { return nil }
        return SettingsWords.join(others.isEmpty ? SettingsWords.found(me) : SettingsWords.foundOn(myTitle, me), need.map { Figures.bytes($0) })
    }
    /// Nothing can be kept there: too little room, or nothing may be written. It is shown with why, and cannot be chosen.
    func isShut(_ s: Spot, need: Int64?) -> Bool { s.isSmall(for: need) || s.isReadOnly }
    /// A drive by its name, a folder chosen on it as the drive and that folder, and this Mac's own disk as a folder on it.
    func title(_ s: Spot, on mac: String? = nil) -> String { SetupWord.name(s) ?? SetupWord.folder(mac ?? myTitle) }
    func detail(_ s: Spot, need: Int64?) -> String? {
        if let free = s.free, let need, s.isSmall(for: need) { return SetupWord.smallOf(free, need, floor: s.floor) }
        return SettingsWords.join(s.free.map { SettingsWords.free($0) }, s.kind == .internal ? DriveWords.note("Same disk as your chats") : nil)
    }
    /// The drive all of them use, or would use.
    var drive: (title: String, symbol: String)? {
        let chosen = shape == .one ? spot : nil
        if let chosen, chosen.kind == .network { return (SetupWord.name(chosen) ?? "NAS", chosen.symbol) }
        return Spot.all(r, mine).first { $0.kind == .network }.map { ($0.title ?? "NAS", $0.symbol) }
    }
    /// Every Mac with its place, this one first. For a way that is not chosen: what choosing it would do.
    func macs(_ s: KeepShape) -> [KeepMac] {
        let place = shape == .one ? draft.place : self.place, now = Spot.all(r, mine, also: place).first { $0.value == place }
        let one = Spot.all(r, mine, also: draft.shared).first { draft.shared == nil ? $0.kind == .network : $0.value == draft.shared }
        let me = KeepMac(id: r.mac, title: myTitle, code: store.me?.modelCode, isMine: true, place: now.map { title($0) }, placeSymbol: now?.symbol ?? "folder",
                         isOpen: others.isEmpty && (!keeps || self.place == nil), isStuck: (s == .each ? now : one)?.isSmall(for: need) == true)
        return [me] + others.map { p in
            let there = theirs(p), at = there.flatMap { t in t.spots.first { $0.value == t.place } }, m = store.model.fleet?.macs.first { $0.id == p.id }
            return KeepMac(id: p.id, title: guide.title(p), code: m?.modelCode ?? p.modelCode, place: at.map { title($0, on: guide.title(p)) }, placeSymbol: at?.symbol ?? "folder", isStuck: s == .one && keeps && shape == .one && guide.far(p.id, store, draft) == .unreached)
        }
    }
}
extension SetupGuide {
    /// How much room a first save can need at most: everything the agents have written here.
    func need(_ s: SettingsStore) -> Int64? {
        guard let stores = s.me?.storage?.stores, let count = StoreStatus.countedSize(of: stores), count.complete else { return nil }
        return count.bytes
    }

    // MARK: The other Macs' installations, for every page after theirs
    var installing: PeerSpec? { known.first { $0.id == others.now } }
    var waitingForSwitch: [PeerSpec] { known.filter { others.runs[$0.id]?.isWaiting == true && !others.isDone($0.id) } }
    /// It was tried there and did not work.
    var withoutApp: [PeerSpec] { known.filter { p in others.runs[p.id].map { !$0.isListed && !$0.isWaiting && p.id != others.now && !isQueued(p.id) } == true } }

    // MARK: What will happen now, where and when
    func promise(_ s: SettingsStore, _ now: Date) -> String? {
        guard let r = s.report, !isAgain || draft.isChanged(.history) else { return nil }
        guard draft.isKeeping(r), let spot = spot(s) else { return SetupWord.finishNone }
        let to = SetupWord.name(spot) ?? SetupWord.folderInside(s.me?.title ?? r.title)
        return Self.nextSave(Int(draft.hours(r)), now).map { SetupWord.finishNow(to, When.inWords($0, now: now)) } ?? SetupWord.finishAsked(to)
    }
    /// The helper saves at the same times every day, counted from midnight.
    nonisolated static func nextSave(_ hours: Int, _ now: Date, _ cal: Calendar = .current) -> Date? {
        guard hours > 0 else { return nil }
        let day = cal.startOfDay(for: now), tomorrow = cal.date(byAdding: .day, value: 1, to: day)!
        return stride(from: hours, to: 24, by: hours).lazy.compactMap { cal.date(bySettingHour: $0, minute: 0, second: 0, of: day) }.first { $0 > now } ?? tomorrow
    }
}
