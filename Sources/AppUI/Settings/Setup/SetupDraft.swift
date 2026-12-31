import Foundation
import HelperCore

enum SetupStep: String, CaseIterable, Codable, Identifiable {
    case macs, history, access      // in the order they are asked. The first is there only when there are other Macs
    var id: String { rawValue }
    var fields: [String] { switch self { case .macs: []; case .history: ["history.on", "history.place", "history.every_h"]; case .access: ["access.level"] } }
}
extension SetupReport {
    func field(_ id: String) -> SetupField? { fields.first { $0.id == id } }
    func value(_ id: String) -> JSONValue? { field(id)?.value }
}
/// Where the copies go: each Mac keeps its own, or all of them on one drive that every Mac reaches.
enum KeepShape: String, Codable, Equatable { case each, one }

/// Only what was changed in the set-up and is not saved yet. Everything else is read from the report, so looking at a question changes nothing. Pure, so it can be tested.
struct SetupDraft: Codable, Equatable {
    var unticked: Set<String> = []           // Macs that were found and are not wanted
    var names: [String: String] = [:]        // given to a Mac before it was on the list. Sent when it is
    var keeps: Bool?, shape: KeepShape?, everyHours: Double?
    /// The place of each way, kept apart, so that going back and forth loses neither.
    var place: String?, shared: String?
    /// Where the other Macs keep their own, by Mac.
    var far: [String: String] = [:]
    var level: String?
    /// The two switches of the last page. Both begin on in a first set-up, and as they are in a later one.
    var alerts: Bool?, login: Bool?
    /// What each field was when it was changed here, so a change made elsewhere since then is noticed and never undone.
    private(set) var was: [String: JSONValue] = [:]

    // MARK: As it stands, with what was changed here
    func isKeeping(_ r: SetupReport) -> Bool { keeps ?? (r.value("history.on")?.bool == true) }
    /// Chosen, or as the settings are: a network drive is one place for all.
    func shape(_ r: SetupReport) -> KeepShape? { shape ?? (r.value("history.on")?.bool != true ? nil : r.field("history.place")?.choices?.first { $0.value == r.value("history.place") }?.note?.hasPrefix("network") == true ? .one : .each) }
    func place(_ r: SetupReport) -> String? { (shape(r) == .one ? shared : place) ?? (shape == nil || isAsBefore(r) ? r.value("history.place")?.string : nil) }
    /// The way chosen here is the one in force, so its place is too.
    private func isAsBefore(_ r: SetupReport) -> Bool { var d = self; d.shape = nil; return d.shape(r) == shape }
    func hours(_ r: SetupReport) -> Double { everyHours ?? r.value("history.every_h")?.double ?? 6 }
    func level(_ r: SetupReport) -> String { level ?? r.access.level }

    /// Remembers what a question looked like before the first change to it.
    mutating func noting(_ s: SetupStep, _ r: SetupReport) { for f in s.fields where was[f] == nil { was[f] = r.value(f) ?? .null } }
    func isChanged(_ s: SetupStep) -> Bool { s.fields.contains { was[$0] != nil } }
    /// Saved, so it is no longer a change. A later set-up starts from what is true then.
    mutating func drop(_ s: SetupStep) {
        s.fields.forEach { was[$0] = nil }
        switch s { case .macs: break; case .history: keeps = nil; shape = nil; place = nil; shared = nil; far = [:]; everyHours = nil; case .access: level = nil }
    }

    // MARK: To send
    /// The fields one question changes on this Mac. Nothing for a question nobody changed, or one that ends up as it was.
    func values(_ s: SetupStep, _ r: SetupReport) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        switch s {
        case .macs: break      // a Mac is added when the app has been installed there. Taking one off has its own question, in Settings
        case .history:
            if let keeps { out["history.on"] = .bool(keeps) }
            if isKeeping(r) { if let place = place(r) { out["history.place"] = .string(place) }; if let everyHours { out["history.every_h"] = .number(everyHours) } }
        case .access: if let level { out["access.level"] = .string(level) }
        }
        // The history switch is sent even when it matches a default, so the owner's word is what is kept.
        return out.filter { id, v in r.field(id).map { $0.value != v || id == "history.on" && !$0.chosen } ?? false }
    }
    /// Why a question cannot be saved as it stands, or nil.
    func problem(_ s: SetupStep, _ r: SetupReport) -> String? {
        if values(s, r).keys.contains(where: { id in was[id].map { $0 != r.value(id) ?? .null } ?? false }) { return SettingsWords.changedElsewhere }
        return switch s {
        case .history where keeps == true && place(r) == nil: SettingsWords.chooseCopies
        default: nil
        }
    }
}

/// Somewhere copies can go on one Mac.
struct Spot: Identifiable, Equatable, Codable {
    var value: String, kind: DriveInfo.Kind, title: String?, drive: String?, medium: DriveInfo.Medium?, free: Int64?, floor: Int64 = 0
    /// The folder on its drive, so that another Mac finds the same one where the drive is mounted there.
    var tail = ""
    var isReadOnly = false
    /// Its drive's size, the second sign that a share another Mac names otherwise is this one.
    var total: Int64? = nil
    /// The folder's own name when the place is a folder on another drive, not the drive itself: the title alone named only the drive (install run, 30 December 2026).
    var folder: String? {
        guard kind != .internal, let last = tail.split(separator: "/").last, !last.isEmpty else { return nil }
        return HelperCore.Text.safe(String(last), max: 40)
    }
    var id: String { value }
    var symbol: String { kind == .internal ? "folder" : Symbols.drive(kind, medium) }
    /// What copies may use there: the free space without the part that is always kept free.
    var room: Int64? { free.map { max(0, $0 - floor) } }
    func isSmall(for need: Int64?) -> Bool { guard let need, let free else { return false }; return free - floor < need }

    /// From what the helper offers for that Mac, one for each drive. What was chosen comes along when it is none of them.
    static func all(_ r: SetupReport?, _ drives: [DriveInfo], also chosen: String? = nil) -> [Spot] {
        guard let r else { return [] }
        var out: [Spot] = []
        for c in r.field("history.place")?.choices ?? [] {
            guard let v = c.value.string else { continue }
            let kind: DriveInfo.Kind = c.note?.hasPrefix("network") == true ? .network : c.note?.hasPrefix("external") == true ? .external : .internal
            // A folder on the list has its path in the note, after the kind.
            let path = v.hasPrefix("/") ? v : c.note.flatMap { n in n.firstRange(of: ", /").map { "/" + n[$0.upperBound...] } }
            out.append(make(v, path, kind, HelperCore.Text.safe(c.title, max: 40), drives))
        }
        if let chosen, !out.contains(where: { $0.value == chosen }) { out.append(make(chosen, chosen.hasPrefix("/") ? chosen : nil, .internal, HelperCore.Text.safe((chosen as NSString).lastPathComponent, max: 40), drives)) }
        // One line for each drive, the chosen folder before another one there.
        var seen: Set<String> = []
        return (out.filter { $0.value == chosen } + out.filter { $0.value != chosen }).filter { s in s.drive.map { seen.insert($0).inserted } ?? true }.sorted { order($0) < order($1) }
    }
    private static func order(_ s: Spot) -> Int { switch s.kind { case .network: 0; case .external: 1; case .internal: 2 } }
    private static func make(_ v: String, _ path: String?, _ kind: DriveInfo.Kind, _ title: String, _ drives: [DriveInfo]) -> Spot {
        guard let path, let d = PlaceMatch.drive(holding: path, in: drives), let m = d.mountPath, m != "/" || !path.hasPrefix("/Volumes/") else {
            // A drive that is not there now. Its folder is not one on this Mac's own disk.
            if kind == .internal, let name = path?.split(separator: "/").dropFirst().first, path?.hasPrefix("/Volumes/") == true { return Spot(value: v, kind: .external, title: HelperCore.Text.safe(String(name), max: 40), drive: nil, medium: nil, free: nil) }
            return Spot(value: v, kind: kind, title: kind == .internal ? nil : title, drive: nil, medium: nil, free: nil) }
        let tail = m == "/" ? path : String(path.dropFirst(m.count))
        return Spot(value: v, kind: d.kind, title: d.kind == .internal ? nil : HelperCore.Text.safe(d.label ?? d.name, max: 40), drive: d.id, medium: d.medium, free: d.knownFree, floor: d.keepFreeBytes, tail: tail, isReadOnly: d.readOnly == true, total: d.spaceKnown == false ? nil : d.totalBytes)
    }
    /// The same folder as another Mac sees it. Nil: that Mac does not have the drive now. A network share may have another ID there.
    func path(on drives: [DriveInfo]) -> String? {
        guard let drive, let m = DriveIdentity.sameShare(drive, size: total, in: drives)?.mountPath, m != "/" else { return nil }
        return m + tail
    }
}
/// What another Mac is to be asked, and what stands in the way.
enum FarPlace: Equatable { case ask([String: JSONValue]), same, unread, unreached }
extension SetupDraft {
    /// Nothing is ever sent for a place that Mac cannot reach.
    func far(_ mac: String, _ mine: SetupReport, there: SetupReport?, spot: Spot?, drives: [DriveInfo]) -> FarPlace {
        guard isKeeping(mine) else { return .same }
        guard let there else { return .unread }
        let to: String?
        if shape(mine) == .one { to = spot?.path(on: drives); if to == nil { return .unreached } } else { to = far[mac] ?? Self.own(there) }
        guard let to else { return .unread }
        // A folder on that Mac's list goes by its ID there, so the same place is not asked for twice.
        let known = there.field("history.place")?.choices?.first { $0.value.string == to || $0.note?.hasSuffix(", " + to) == true }?.value ?? .string(to)
        let want: [String: JSONValue] = ["history.on": true, "history.place": known, "history.every_h": .number(hours(mine))]
        return want.allSatisfy { there.value($0.key) == $0.value } ? .same : .ask(want)
    }
    /// The place that Mac has now, or a folder on it.
    static func own(_ there: SetupReport) -> String? {
        there.value("history.place")?.string ?? there.field("history.place")?.choices?.last { c in c.value.string?.hasPrefix("/") == true && ["network", "external"].allSatisfy { c.note?.hasPrefix($0) != true } }?.value.string
    }
}
