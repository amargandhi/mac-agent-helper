import Foundation
import HelperCore

/// A page that comes only when it is needed.
enum SetupSide: Hashable {
    /// Before macOS asks about the local network, and when no other Mac answered.
    case net, none
    /// Every place copies can go: this Mac's own, the one for all, or another Mac's.
    case pick(PlaceFor)
    /// The chosen drive is not there, macOS is about to ask about it, and macOS says no.
    case off, drive, refused
    enum PlaceFor: Hashable { case mine, all, mac(String) }
    /// The question it belongs to, where Back leads and where an unfinished set-up goes on.
    var step: SetupStep { switch self { case .net, .none: .macs; default: .history } }
}
extension SetupGuide.Page {
    var step: SetupStep? { switch self { case .ask(let s): s; case .side(let s): s.step; case .last: .access; default: nil } }
}
/// From the page of places to the next one, and what has to be true of a drive before copies can go there.
extension SetupGuide {
    /// The answers as the page of places shows them. While nothing is chosen, or saving was put off, that is what the main button would save.
    func shown(_ s: SettingsStore) -> SetupDraft {
        var d = draft; guard let r = s.report, !d.isKeeping(r) || d.shape(r) == nil && d.place(r) == nil else { return d }
        guard d.shape == nil || d.place(r) == nil else { d.keeps = true; return d }
        if let p = suggestion(s, r) { d.take(p) } else { d.keeps = true; d.shape = .each }
        return d
    }
    /// The main button of the page: what it shows is the answer now. Nothing is saved until the last button of the set-up.
    func takePlaces(_ s: SettingsStore) {
        guard let r = s.report else { return }; let d = shown(s); guard !draft.isKeeping(r) || d != draft else { return }
        change(.history, s) { $0.keeps = true; $0.shape = d.shape(r); $0.place = d.place; $0.shared = d.shared }
    }
    /// Where the main button of that page leads.
    func afterPlaces(_ s: SettingsStore) -> Page {
        guard let r = s.report else { return .ask(.history) }; let f = PlacesFacts(guide: self, store: s, r: r)
        if f.isAway { return .side(.off) }
        guard f.isUsable, let spot = f.spot else { return .side(.pick(f.shape == .one ? .all : .mine)) }
        return spot.kind == .internal || isOpened(spot, s) ? .ask(.access) : .side(.drive)
    }
    /// The helper has written there before, or has just opened it.
    func isOpened(_ spot: Spot, _ s: SettingsStore) -> Bool {
        opened.contains(spot.drive ?? spot.value) || s.report?.value("history.on")?.bool == true && s.report?.value("history.place")?.string == spot.value
    }
    /// Has the helper open the drive, which is when macOS asks. `quietly`: the person has just been in System Settings, so only a yes changes the page.
    func open(_ s: SettingsStore, quietly: Bool = false) async {
        guard !isOpening, let r = s.report, let spot = PlacesFacts(guide: self, store: s, r: r).spot, let was = Optional(page) else { return }
        isOpening = true; let came = await s.reach(spot.value); isOpening = false
        guard page == was else { return }      // the person went somewhere else meanwhile
        switch came {
        case .ok: opened.insert(spot.drive ?? spot.value); go(.ask(.access))
        case .refused: if !quietly { go(.side(.refused)) }
        case .away: if !quietly { go(.side(.off)) }
        case .waiting: break
        }
    }
    /// The drive that was missing is there again.
    func lookForDrive(_ s: SettingsStore) { if page == .side(.off), let r = s.report, !PlacesFacts(guide: self, store: s, r: r).isAway { go(.ask(.history)) } }
}
extension SettingsStore {
    /// An older helper does not know the question. Then the test before saving finds out, as it always did.
    func reach(_ place: String) async -> PlaceReach {
        do { return (try await ask("setup-set", ["action": "reach", "place": .string(place)]).data?["reach"]?.string).flatMap(PlaceReach.init) ?? .ok } catch { return Self.failure(error).code == .usage ? .ok : .waiting }
    }
}
