import Foundation

/// The same settings on several Macs: what each one has, where they differ, and what became of one change on all of them.
/// The helper works all of it out. A screen, a script or another app draws `values` and sends the `act` of the one that was pressed. See docs/CONTRACT.md, Several Macs at once.
public struct FleetSettings: Codable, Sendable {
    public enum About: String, Codable, Sendable, CaseIterable { case awake, vpn }
    public var about: About, macs: [FleetMac], values: [FleetValue]      // this Mac first
    /// What a rule can wait for on every Mac that answered. Only when it was asked for, because each Mac is asked.
    public var choices: [AwakeChoice]? = nil
    public subscript(id: String) -> FleetValue? { values.first { $0.id == id } }
}
public struct FleetMac: Codable, Sendable, Identifiable {
    /// `asleep`: it said so itself. `away`: it does not answer, and nobody knows why. `older`: it answers, but cannot say this yet.
    public enum State: String, Codable, Sendable { case ready, asleep, away, older }
    /// What somebody has to do at that Mac itself. `file`: it needs a VPN file of its own. `setup`: another part is missing. `permission`: macOS asks an administrator there once.
    public enum Need: String, Codable, Sendable { case file, setup, permission }
    public var id: String, title: String, isHere: Bool, state: State, at: Date       // at: when its readings are from
    public var need: Need?, awake: AwakeReport?, vpn: VPNReport?
}
public struct FleetValue: Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case flag, number, choice }
    /// `unknown`: no Mac has said. Never drawn as off.
    public enum State: String, Codable, Sendable { case same, mixed, unknown }
    public struct On: Codable, Sendable, Equatable { public var mac: String, value: JSONValue; public init(_ mac: String, _ value: JSONValue) { self.mac = mac; self.value = value } }
    public var id: String, kind: Kind, state: State
    /// What they all have, when `state` is `same`. Then nothing here is a value too: no battery limit.
    public var value: JSONValue?
    /// The Macs it is about, each with what it has or last had. A Mac without a battery is not in the battery's.
    public var macs: [On]
    public var choices: [JSONValue]? = nil, app: VPNChoices.App? = nil      // app: for its name and icon. Its path is this Mac's
    public var act: FleetAct
    init(_ id: String, _ kind: Kind, _ macs: [On], _ act: FleetAct, choices: [JSONValue]? = nil, app: VPNChoices.App? = nil) {
        self.id = id; self.kind = kind; self.macs = macs; self.act = act; self.choices = choices; self.app = app
        let all = Set(macs.map(\.value)); state = all.isEmpty ? .unknown : all.count == 1 ? .same : .mixed; value = all.count == 1 ? all.first : nil
    }
    /// The Macs that have it on. For a flag.
    public var on: [String] { macs.filter { $0.value == true }.map(\.mac) }
}
/// The request that changes a value. `at`: the place in `args` for the new value. Without it `args` turns a flag on and `off` turns it off.
public struct FleetAct: Codable, Sendable, Equatable {
    public var verb: String, args: [String: JSONValue], off: [String: JSONValue]?, at: [String]?
    public init(_ verb: String, _ args: [String: JSONValue], off: [String: JSONValue]? = nil, at: [String]? = nil) { self.verb = verb; self.args = args; self.off = off; self.at = at }
    public func args(_ new: JSONValue, on to: FleetTarget) -> [String: JSONValue] {
        var a = args
        if let at { a = Self.put(new, at[...], in: a) } else if new == false, let off { a = off }
        return a.merging(to.args) { $1 }
    }
    private static func put(_ v: JSONValue, _ at: ArraySlice<String>, in o: [String: JSONValue]) -> [String: JSONValue] {
        guard let k = at.first else { return o }; var o = o
        if at.count == 1 { o[k] = v } else { var inner: [String: JSONValue] = [:]; if case .object(let x)? = o[k] { inner = x }; o[k] = .object(put(v, at.dropFirst(), in: inner)) }
        return o
    }
}
/// Which Macs an act is for. A list, also of one, is answered Mac by Mac, as `all` is.
public enum FleetTarget: Sendable, Hashable {
    case all, macs([String])
    public var args: [String: JSONValue] { switch self { case .all: ["on": "all"]; case .macs(let l): ["on": .array(l.map(JSONValue.string)), "on_exact": true] } }
}
/// What became of a change on one Mac.
public enum FleetResult: String, Codable, Sendable, CaseIterable {
    case done, asleep, away, refused, older, unconfirmed, failed
    case needsFile = "needs_file", needsSetup = "needs_setup"      // the VPN cannot be turned on there yet
    case keepsFile = "keeps_file"      // it has a VPN file of its own, which another connection would put out of use
    case itself                        // the VPN cannot go through the Mac it is for
    case noBattery = "no_battery", notInstalled = "not_installed"  // means nothing there, so nothing was sent or changed
    /// Nothing was wrong with this Mac or the request.
    public var isFine: Bool { [.done, .noBattery, .notInstalled, .keepsFile, .itself].contains(self) }
    /// It was not changed, and the same request may work a moment later.
    public var isAway: Bool { self == .asleep || self == .away }
}
/// The answer to an act for several Macs, read from its `data`.
public struct FleetOutcome: Codable, Sendable {
    public struct Mac: Codable, Sendable, Identifiable { public var id: String, title: String, result: FleetResult, text: String }
    public var macs: [Mac]
    /// Send the same act to these to try again. Nothing waits by itself: a Mac that was away stays as it was.
    public var again: [String]
    /// How they all stand after it. nil from a stored answer.
    public var settings: FleetSettings?
    public init?(_ a: Answer) { guard let d = a.data, let r = try? Wire.decode(FleetOutcome.self, from: d) else { return nil }; self = r }
}

// MARK: Working it out
extension FleetSettings {
    /// `macs`: this one first, as in a fleet snapshot. `now`: which part of the picture is asked for.
    public init(_ about: About, _ macs: [MacSnapshot], me: String) {
        self.about = about
        self.macs = macs.map { m in
            // What a Mac that is away last had counts too: it still differs, and it is not made the same by being asleep.
            let live = m.id == me || m.state == .live, awake = about == .awake ? m.awake?.report : nil, vpn = about == .vpn ? m.proxy?.vpn?.withoutAddresses() : nil
            let state: FleetMac.State = !live ? (m.life?.state == .asleep ? .asleep : .away) : awake == nil && vpn == nil ? .older : .ready
            return FleetMac(id: m.id, title: m.title, isHere: m.id == me, state: state, at: m.takenAt, need: vpn.flatMap(Self.need), awake: awake, vpn: vpn)
        }
        values = about == .awake ? Self.awake(self.macs) : Self.vpn(self.macs)
    }
    public static func need(_ v: VPNReport) -> FleetMac.Need? {
        if let t = v.todo?.id, ["file", "key"].contains(t) || t == "kind" { return .file }
        if v.state == .notSetUp { return v.todo == nil ? .file : .setup }
        return v.choices?.setting == .ask ? .permission : nil
    }
    private static func awake(_ macs: [FleetMac]) -> [FleetValue] {
        let all = macs.compactMap { m in m.awake.map { (m.id, $0) } }
        func set(_ id: String, _ name: String, _ kind: FleetValue.Kind, battery: Bool = false, choices: [JSONValue]? = nil, _ v: (AwakeSettings) -> JSONValue) -> FleetValue {
            // An older version does not send these, and what would be filled in for it is not what it does.
            let isKnown = { (r: AwakeReport) in !AwakeReport.workNames.contains(name) || name == "screen" || r.knowsWork }
            return FleetValue(id, kind, all.filter { (!battery || $0.1.hasBattery) && isKnown($0.1) }.map { .init($0.0, v($0.1.settings)) }, FleetAct("awake-set", ["action": "set", "name": .string(name)], at: ["value"]), choices: choices)
        }
        // A timer of an earlier version runs beside Automatic.
        return [FleetValue("awake.mode", .choice, all.map { .init($0.0, .string($0.1.mode == .timed ? "auto" : $0.1.mode.rawValue)) }, FleetAct("awake-set", ["action": "mode"], at: ["mode"]), choices: ["auto", "on", "off"].map(JSONValue.string)),
                FleetValue("awake.sessions", .flag, all.map { .init($0.0, .bool(!$0.1.ownSessions.isEmpty)) }, FleetAct("awake-set", ["action": "start", "preset": true], off: ["action": "end", "id": "sessions"])),
                FleetValue("awake.rules_paused", .flag, all.filter { !$0.1.rules.isEmpty }.map { .init($0.0, .bool($0.1.rulesPaused)) }, FleetAct("awake-set", ["action": "pause", "id": "rules"], off: ["action": "resume", "id": "rules"])),
                set("awake.screen", "screen", .choice, choices: AwakeScreen.Want.allCases.map { .string($0.rawValue) }) { .string($0.screen.rawValue) },
                set("awake.display", "display", .flag) { .bool($0.display) },       // the word of earlier versions for a screen that stays on
                set("awake.after", "after", .number) { .number($0.after) },
                set("awake.commands", "commands", .flag) { .bool($0.commands) },
                set("awake.remote", "remote", .flag) { .bool($0.remote) },
                set("awake.builds", "builds", .flag) { .bool($0.builds) },
                set("awake.answer", "answer", .number) { .number($0.answer) },
                set("awake.quiet", "quiet", .number) { .number($0.quiet) },
                set("awake.strong", "strong", .flag) { .bool($0.strong) },
                set("awake.mains_only", "mains_only", .flag, battery: true) { .bool($0.mainsOnly) },
                set("awake.disks", "disks", .flag) { .bool($0.disks) },
                set("awake.battery_min", "battery", .number, battery: true) { $0.battery.map { .number(Double($0)) } ?? .null },
                set("awake.low_power", "low_power", .flag, battery: true) { .bool($0.lowPower) },
                set("awake.notify", "notify", .flag) { .bool($0.notify) },
                set("awake.duration", "duration", .number) { .number($0.duration) }]
    }
    private static func vpn(_ macs: [FleetMac]) -> [FleetValue] {
        let all = macs.compactMap { m in m.vpn.map { (m.id, $0) } }, chosen = all.filter { $0.1.choices != nil }
        var out = [FleetValue("vpn.on", .flag, all.filter { $0.1.state != .notSetUp }.map { .init($0.0, .bool($0.1.on)) }, FleetAct("vpn", ["action": "on"], off: ["action": "off"])),
                   FleetValue("vpn.block_if_down", .flag, all.map { .init($0.0, .bool($0.1.ifDown == "stop")) }, FleetAct("vpn", ["action": "configure"], at: ["block_if_down"])),
                   // Only where another connection would not put a file out of use.
                   FleetValue("vpn.server", .choice, all.filter { $0.1.file == nil }.map { .init($0.0, $0.1.server.map(JSONValue.string) ?? .null) }, FleetAct("vpn", ["action": "configure", "kind": "ssh"], at: ["endpoint"]), choices: macs.map { .string($0.id) })]
        // An app is only asked about where it is. A website is the same everywhere, so where it is not listed it is not chosen.
        var apps: [VPNChoices.App] = [], sites: [String] = []
        for c in chosen.compactMap(\.1.choices) { for a in c.apps where !apps.contains(where: { $0.id == a.id }) { var a = a; if c != chosen.first?.1.choices { a.path = nil }; apps.append(a) }; for s in c.sites where !sites.contains(s.id) { sites.append(s.id) } }
        out += apps.map { a in FleetValue("vpn.app/" + a.id, .flag, chosen.compactMap { m, v in v.choices!.apps.first { $0.id == a.id }.map { .init(m, .bool($0.through)) } }, FleetAct("vpn", ["action": "choose"], at: ["apps", a.id]), app: a) }
        // By destination, where the helper knows it: 1.0.1 and later.
        let knows = chosen.filter { $0.1.choices?.providers != nil }
        if !knows.isEmpty { out += VPNVendor.allCases.map { v in FleetValue("vpn.provider/" + v.id, .flag, knows.map { m, r in .init(m, .bool(r.choices!.providers!.first { $0.id == v.id }?.through == true)) }, FleetAct("vpn", ["action": "choose"], at: ["providers", v.id])) } }
        out += sites.map { s in FleetValue("vpn.site/" + s, .flag, chosen.map { m, v in .init(m, .bool(v.choices!.sites.first { $0.id == s }?.through == true)) }, FleetAct("vpn", ["action": "choose"], at: ["sites", s])) }
        return out
    }
    /// What a rule can wait for on every one of them. One copy, one process, and what macOS has not named yet belong to one Mac.
    public static func shared(_ all: [[AwakeChoice]]) -> [AwakeChoice] {
        guard let first = all.first else { return [] }
        return first.filter { c in !["job", "command"].contains(c.kind) && !c.id.hasSuffix(":") && all.allSatisfy { $0.contains { $0.id == c.id } } }
            .map { c in var c = c; if !all.allSatisfy({ $0.first { $0.id == c.id }?.now == c.now }) { c.now = .unknown }; c.note = nil; return c }
    }
}
extension AwakeReport {
    /// The settings that came with the screen's three choices. `awake-set` of an earlier version refuses their names.
    public static let workNames: Set = ["screen", "after", "commands", "remote", "builds", "answer", "quiet", "strong", "mains_only", "disks"]
    public var knowsWork: Bool { screen != nil }
    /// What a person started by hand. `end` with the id `sessions` ends these.
    public var ownSessions: [AwakeReason] { reasons.filter { $0.kind == "timer" || $0.kind == "session" && $0.by == "owner" } }
}
