import Foundation

/// What a Mac is like for work just now: things that make a screen test, a build or a long job go wrong without anyone saying why.
/// nil always means that macOS does not say, never "no".
public struct MacCondition: Codable, Sendable, Hashable {
    public var screenLocked: Bool?
    public var hasLid: Bool?                 // nil on a Mac that says nothing about a lid, which is every desktop Mac
    public var lidClosed: Bool?
    public var displays: Int?, otherDisplays: Int?       // all that are connected, and those that are not built in
    public var onMains: Bool?, batteryPercent: Int?      // batteryPercent nil: no battery, or not known
    public var weakCharge: WeakCharge?       // plugged in, and the battery falls all the same
    public var restartedAt: Date?
    /// A macOS update that is ready to be installed, which restarts the Mac. Whether a restart is already waiting is not something macOS says without administrator rights.
    public var macUpdate: String?
    public var since: [String: Date]?        // when each part in `Part` last changed, as far as that was seen
    public init() {}

    /// The amount that is certain: the percentage when it began to fall while plugged in, and now.
    public struct WeakCharge: Codable, Sendable, Hashable { public var since: Date, from: Int, to: Int
        public init(since: Date, from: Int, to: Int) { self.since = since; self.from = from; self.to = to } }

    /// What is kept over time.
    public enum Part: String, Codable, Sendable, CaseIterable { case screen, lid, displays, power, charging }
    /// In one word, for the record. nil: not known.
    public func word(_ p: Part) -> String? {
        switch p {
        case .screen: screenLocked.map { $0 ? "locked" : "unlocked" }
        case .lid: lidClosed.map { $0 ? "closed" : "open" }
        case .displays: displays.map { "\($0)" + (otherDisplays.map { "/\($0)" } ?? "") }
        case .power: onMains.map { $0 ? "mains" : "battery" }
        case .charging: onMains == nil || batteryPercent == nil ? nil : weakCharge == nil ? "ok" : "falling"
        }
    }
    /// That word as a person says it.
    public static func words(_ p: Part, _ w: String?) -> String {
        guard let w else { return "\(p == .screen ? "screen lock" : p == .lid ? "lid" : p.rawValue) not known" }
        switch p {
        case .screen: return "screen \(w)"
        case .lid: return "lid \(w)"
        case .displays: 
            let n = w.split(separator: "/").compactMap { Int($0) }, all = n.first ?? 0, s = all == 1 ? "display" : "displays"; guard all > 0 else { return "no display" }
            guard n.count == 2 else { return "\(all) \(s)" }; return n[1] == all ? "\(all) external \(s)" : n[1] == 0 ? "only the built-in display" : "\(all) \(s), \(n[1]) external"
        case .power: return w == "mains" ? "on mains power" : "on battery"
        case .charging: return w == "ok" ? "charger keeping up" : "battery falling while plugged in"
        }
    }

    /// Why it matters to somebody about to work here, only for what gets in the way now.
    public var concerns: [String: String] {
        var c: [String: String] = [:]
        if screenLocked == true { c["screen"] = "Apps cannot be clicked or seen until somebody unlocks it, so screen tests and screenshots fail. Builds go on." }
        if displays == 0 { c["displays"] = "No display is connected, so screen tests and screenshots may fail." }
        else if lidClosed == true, otherDisplays == 0 { c["lid"] = "Closed with no other display, so this Mac may sleep and screen tests may fail." }
        if onMains == false { c["power"] = "A long job can empty the battery." + (batteryPercent.map { $0 <= 20 ? " It has \($0)% left." : "" } ?? "") }
        if let w = weakCharge { c["charging"] = "The charger cannot keep up: \(w.from)% has become \(w.to)%. A long job can still empty the battery. Use a stronger charger or do less here." }
        if macUpdate != nil { c["update"] = "Installing it restarts this Mac and ends running work. macOS does not say whether a restart is already waiting." }
        return c
    }
}
public struct ConditionChange: Codable, Sendable, Hashable { public var at: Date, part: MacCondition.Part, value: String?      // value nil: not known from then on
    public init(at: Date, part: MacCondition.Part, value: String?) { self.at = at; self.part = part; self.value = value }
    public var words: String { MacCondition.words(part, value) } }

/// Told by macOS. `condition` reads what is cheap to read; `conditions` gives one value each time something changed.
public protocol ConditionWatching: Sendable {
    func condition() async -> MacCondition
    func conditions() async -> AsyncStream<Void>
}
