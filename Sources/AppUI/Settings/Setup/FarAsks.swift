import Foundation
import HelperCore

/// What was chosen in the set-up for the other Macs, until each of them has been asked. A Mac can be asleep, still being installed, or waiting for its switch, long after the window is closed.
struct FarWish: Codable, Equatable {
    /// As it was finished here: the way, how often, and the places of the others.
    var draft: SetupDraft
    /// This Mac's own place, to find the same folder from another Mac, and to see whether it is still the choice in force.
    var spot: Spot?
    var waits: Set<String>
    /// The app is being put there, or is there and its helper may not run yet. Not on the list so far.
    var adding: [PeerSpec] = []
    var names: [String: String] = [:]
    var at = Date()
    /// After two weeks it is an old wish. That Mac then asks its own questions, as any other.
    static let lasts: TimeInterval = 14 * 86400

    /// Chosen otherwise since then, here: the other Macs are not asked for something nobody wants any more.
    func isInForce(_ r: SetupReport, _ drives: [DriveInfo]) -> Bool {
        guard r.value("history.on")?.bool == true, r.value("history.every_h")?.double ?? 6 == draft.everyHours ?? 6, let now = r.value("history.place")?.string else { return false }
        guard let spot, let drive = spot.drive, let at = Spot.all(r, drives, also: now).first(where: { $0.value == now }), at.drive != nil else { return true }
        return at.drive == drive && at.tail == spot.tail
    }
}
/// Asks the other Macs, and keeps at it while the app runs. Each one still needs a person's yes on its own screen.
@MainActor public final class FarAsks {
    public static let shared = FarAsks()
    nonisolated private static let key = "setupFarAsks"
    private let memory: UserDefaults?
    private(set) var wish: FarWish?
    /// An installation runs in the window, and it puts its Macs on the list itself.
    var isInstalling = false
    private var isLooking = false, looked = Date.distantPast
    init(memory: UserDefaults? = .standard) { self.memory = memory; wish = memory?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(FarWish.self, from: $0) } }

    func keep(_ w: FarWish?) {
        wish = w.flatMap { $0.waits.isEmpty && $0.adding.isEmpty ? nil : $0 }
        if let wish { memory?.set(try? JSONEncoder().encode(wish), forKey: Self.key) } else { memory?.removeObject(forKey: Self.key) }
    }
    /// From the app, whenever it has read how the Macs are. Costs nothing while there is nothing to ask.
    public func look(_ model: AppModel, now: Date = Date()) {
        guard wish != nil, !isLooking, now.timeIntervalSince(looked) > 60 else { return }
        Task { let s = SettingsStore(model: model); await s.catchUp(); await look(s, now: now) }
    }
    /// What came of each: true, asked; false, not now. One that has it so already is not named.
    @discardableResult func look(_ s: SettingsStore, only: String? = nil, now: Date = Date()) async -> [String: Bool] {
        while isLooking { try? await Task.sleep(for: .milliseconds(50)) }
        guard let first = wish else { return [:] }
        isLooking = true; looked = now; defer { isLooking = false }
        guard now.timeIntervalSince(first.at) < FarWish.lasts else { keep(nil); return [:] }
        guard s.config != nil, let mine = s.report else { return [:] }
        guard first.isInForce(mine, s.me?.drives ?? []) else { keep(nil); return [:] }
        if !isInstalling { for p in first.adding where only == nil || only == p.id { await add(p, s) } }
        var out: [String: Bool] = [:]
        for p in s.peers where wish?.waits.contains(p.id) == true && (only == nil || only == p.id) {
            guard let there = await Self.report(p.id, s), let w = wish else { out[p.id] = false; continue }
            switch w.draft.far(p.id, mine, there: there, spot: w.spot, drives: s.model.fleet?.macs.first { $0.id == p.id }?.drives ?? []) {
            case .same: settle(p.id, w)
            case .unread, .unreached: out[p.id] = false
            case .ask(let v):
                out[p.id] = (try? await s.ask("setup-set", ["action": "ask", "values": .object(v), "on": .string(p.id), "on_exact": true])) != nil
                if out[p.id] == true { settle(p.id, w) }
            }
        }
        return out
    }
    static func report(_ id: String, _ s: SettingsStore) async -> SetupReport? { (try? await s.ask("setup", ["on": .string(id)]).data).flatMap { try? Wire.decode(SetupReport.self, from: $0) } }
    /// Something newer may have been chosen while that Mac was asked. Then it is asked again.
    private func settle(_ id: String, _ asked: FarWish) { guard var w = wish, w.at == asked.at else { return }; w.waits.remove(id); keep(w) }
    /// Its helper runs by now, or it simply does not answer yet.
    private func add(_ p: PeerSpec, _ s: SettingsStore) async {
        if !s.peers.contains(where: { $0.id == p.id }) {
            guard (try? await s.ask("peer-add", ["id": .string(p.id), "title": .string(p.title), "hosts": .array(p.hosts.map(JSONValue.string)), "sync_chats": false])) != nil else { return }
            await s.catchUp()
        }
        guard var w = wish else { return }
        w.adding.removeAll { $0.id == p.id }; if let n = w.names[p.id], await s.model.rename("mac", p.id, to: n) { w.names[p.id] = nil }
        keep(w)
    }
}
/// What the page of places starts with. Only shown: it is chosen by the button that names it.
struct Proposal: Equatable { var shape: KeepShape, place: String }
extension SetupDraft {
    /// One drive that every Mac can write to, else a folder on each. A Mac that has not said yet which drives it has holds nothing up: it is asked once it answers.
    static func proposal(_ r: SetupReport, _ mine: [DriveInfo], need: Int64?, others: [[DriveInfo]?]) -> Proposal? {
        let all = Spot.all(r, mine).filter { !$0.isSmall(for: need) && !$0.isReadOnly }
        if !others.isEmpty, let s = all.first(where: { s in s.kind == .network && others.allSatisfy { d in d.map { s.path(on: $0.filter { $0.readOnly != true }) != nil } ?? true } }) { return Proposal(shape: .one, place: s.value) }
        // Its own disk, then a drive that is plugged in, then one on the network.
        return (all.last { $0.kind == .internal } ?? all.first { $0.kind == .external } ?? all.first).map { Proposal(shape: .each, place: $0.value) }
    }
    mutating func take(_ p: Proposal) { keeps = true; shape = p.shape; if p.shape == .one { shared = p.place } else { place = p.place } }
    /// The answers as they stand, by themselves, so that they mean the same after they were saved.
    func settled(_ r: SetupReport) -> SetupDraft {
        var d = SetupDraft(); d.keeps = isKeeping(r); d.shape = shape(r); d.everyHours = hours(r); d.far = far; if d.shape == .one { d.shared = place(r) } else { d.place = place(r) }; return d
    }
}
