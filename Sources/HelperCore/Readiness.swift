import Foundation

/// Can agents work on this Mac now: the one answer that the menu, the main window, `show`, `show fleet` and `fit` all give.
/// What one job needs on top of it, such as disk space or Xcode, stays with `fit`. How busy the graphics are never counts.
public struct Readiness: Sendable, Hashable {
    public var answer: Room.Answer
    /// What decides it, worst first.
    public var reasons: [Room.Reason]
    /// What holds too, but does not decide.
    public var more: [Room.Reason] = []
    /// Since when, where the Mac says so. nil: something else decides, such as the disk, or it is an older version.
    public var since: Date?
    public init(_ answer: Room.Answer, _ reasons: [Room.Reason] = [], more: [Room.Reason] = [], since: Date? = nil) { self.answer = answer; self.reasons = reasons; self.more = more; self.since = since }
    /// The two that matter most, in words.
    public var why: [String] { reasons.prefix(2).map { Text.safe($0.text, max: 90) } }
}

public extension MacSnapshot {
    /// Something known to stop work comes first, then what is not known, then what limits it. Only then is it yes.
    /// A Mac that is away stays unknown, whatever it said before it went: that is told with its date, beside this.
    var readiness: Readiness {
        guard state == .live, let h = host else { return Readiness(.unknown, [.init(what: "no_reading", text: "no current reading", said: Said("room.unread"))]) }
        var stops: [Room.Reason] = []
        let disk = drives.startupDisk.flatMap { $0.spaceKnown == false ? nil : $0 }
        if network?.online == false { stops.append(.init(what: "offline", text: "it is offline", said: Said("room.offline"), severe: true)) }
        if let d = disk, d.spareBytes < 0 {
            let below = max(1_000_000, -d.spareBytes)
            stops.append(.init(what: "disk_space", text: "the startup disk is \(Text.bytes(below)) below its minimum of \(Text.bytes(d.keepFreeBytes))", said: Said("room.disk.below", .bytes(below)), severe: true))
        }
        let own = h.ownReadiness
        if !stops.isEmpty { return own.answer == .no ? Readiness(.no, stops + own.reasons, more: own.more) : Readiness(.no, stops, more: own.reasons + own.more) }
        if own.answer != .no, disk == nil { return Readiness(.unknown, [.init(what: "disk_space", text: "startup disk space unknown", said: Said("room.disk.unread"))], more: own.reasons + own.more) }
        return own
    }
}

public extension HostStats {
    /// What the Mac says of itself, without its disk and its network. One on an older version decided by its own rules, and that stands.
    internal var ownReadiness: Readiness {
        if let r = readings?.room { return Readiness(r.answer, r.reasons, more: r.more ?? [], since: r.since) }
        func one(_ a: Room.Answer, _ what: String, _ text: String, _ code: String, severe: Bool? = nil) -> Readiness { Readiness(a, [.init(what: what, text: text, said: Said(code), severe: severe)]) }
        if memoryPressure == "critical" { return one(.no, "memory", "macOS says memory is critically short", "room.memory.critical", severe: true) }
        if loadIsHeavy { return one(.no, "processor", "it is overloaded", "room.busy.very", severe: true) }
        if !["normal", "warning"].contains(memoryPressure) || knownLoad == nil { return one(.unknown, "no_reading", "memory or processor use is unknown", "room.unread") }
        if load1 > Double(cores) * 0.7 { return one(.tight, "processor", "it is busy", "room.busy") }
        return memoryPressure == "warning" ? one(.tight, "memory", "macOS says memory is short", "room.memory.short") : Readiness(.yes)
    }
    /// Too many jobs for the processor, memory critically short, or heavy swapping, as the Mac itself judged. A flat battery or a full disk is not this.
    /// A Mac that sends no verdict is judged by its load, as before.
    var isOverloaded: Bool { readings?.room?.isOverloaded ?? loadIsHeavy }
    /// Only how long the queue is, or memory critically short, at this moment. For holding back the app's own background work, never for telling people or agents that a Mac is full.
    var loadIsHeavy: Bool { memoryPressure == "critical" || knownLoad.map { $0 > Double(cores) * 2 } == true }
    /// overloaded, busy, quiet or unknown.
    var busyWord: String { isOverloaded ? "overloaded" : knownLoad == nil ? "unknown" : load1 > Double(cores) * 0.7 ? "busy" : "quiet" }
}

public extension Room {
    var isOverloaded: Bool {
        guard answer == .no else { return false }
        let kinds: Set = ["processor", "memory", "swap"]
        if reasons.contains(where: { $0.severe == true }) { return reasons.contains { $0.severe == true && kinds.contains($0.what) } }
        // From an older version, which did not mark them. The first one decided. How much memory was left is no longer a reason of this kind.
        guard let first = reasons.first else { return false }
        return kinds.contains(first.what) && first.said?.code.hasPrefix("room.left") != true
    }
}
