import Foundation

/// A sign of work. Only a program name goes with it, never its arguments.
public struct AwakeWork: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case agent, answer, command, remote, build }
    public var kind: Kind, tool: String?, name: String?, since: Date, busy: Bool
    public init(kind: Kind, tool: String? = nil, name: String? = nil, since: Date, busy: Bool = false) {
        self.kind = kind; self.tool = tool; self.name = name.map { Text.safe($0, max: 32) }; self.since = since; self.busy = busy
    }
    var bare: Self { var w = self; w.name = nil; return w }
}

public struct AwakeSlept: Codable, Sendable, Hashable, Identifiable {
    public enum Why: String, Codable, Sendable { case idle, lid, battery, heat, chosen, unknown }
    public var id: String, at: Date, until: Date?, why: Why, work: [AwakeWork], held: Bool, mains: Bool?, percent: Int?
    public var ran: Double? = nil    // seconds of it that the Mac was up in the dark. A job held on mains goes on there
    public init(id: String, at: Date, until: Date? = nil, why: Why, work: [AwakeWork], held: Bool, mains: Bool?, percent: Int?) {
        self.id = id; self.at = at; self.until = until; self.why = why; self.work = work; self.held = held; self.mains = mains; self.percent = percent
    }
}

/// SleepDisabled belongs to macOS. We only read it.
public struct AwakeLid: Codable, Sendable, Hashable {
    public var closed: Bool, display: Bool, disabled: Bool, needs: String
    public init(closed: Bool, display: Bool, disabled: Bool, needs: String = "administrator") {
        self.closed = closed; self.display = display; self.disabled = disabled; self.needs = needs
    }
}

/// The screen while the Mac is kept awake. Agents go on working with it off.
public struct AwakeScreen: Codable, Sendable, Hashable {
    public enum Want: String, Codable, Sendable, CaseIterable { case off, work, on }    // may turn off, stays on while agents work, stays on
    public var want: Want, on: Bool, offAfter: Double?      // on: we hold it now. offAfter: seconds without use until macOS turns it off, 0 never, nil not read
    enum CodingKeys: String, CodingKey { case want, on, offAfter = "off_after" }
    public init(want: Want, on: Bool, offAfter: Double?) { self.want = want; self.on = on; self.offAfter = offAfter }
}
public extension AwakeSettings {
    /// One choice of three. `display` stays the word for the last one, as older versions know it.
    var screen: AwakeScreen.Want {
        get { display ? .on : screenWork ? .work : .off }
        set { display = newValue == .on; screenWork = newValue == .work }
    }
}

public protocol SleepKeeping: Sendable {
    func asleep(lid: Bool, asked: Bool, at: Date) async
    func awoke(at: Date) async
    func mayRefuseSleep() async -> Bool
}
