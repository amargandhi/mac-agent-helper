import HelperCore

public enum PanelRules: Sendable {
    public enum RunActivity: Sendable { case waiting, quiet, working }
    public enum MacWork: Sendable { case work, idle, unknown }

    public static func live(_ m: MacSnapshot, down: Bool) -> Bool { !down && m.state == .live }

    /// One answer for the rows, the headings and the icon. Nil for an agent that is resting.
    public static func state(_ r: AgentRun) -> RunActivity? { r.load?.waiting == true ? .waiting : !r.busy ? nil : r.load?.quietSeconds != nil ? .quiet : .working }
    /// Runs at work: not stopped at a question, and not quiet for ten minutes.
    public static func workingRuns(_ macs: [MacSnapshot], down: Bool) -> [AgentRun] {
        macs.filter { live($0, down: down) }.flatMap { $0.agents.filter { state($0) == .working } }
    }

    /// Silence is unknown, never idle. No Macs on one side is no work there.
    public static func work(_ macs: [MacSnapshot], down: Bool) -> MacWork {
        !workingRuns(macs, down: down).isEmpty ? .work : macs.allSatisfy { live($0, down: down) } ? .idle : .unknown
    }

    public static func badStores(_ m: MacSnapshot) -> [StoreStatus] { m.storage?.stores.filter { $0.phase == .needsAttention || $0.health == .problem } ?? [] }
    /// A backup that was chosen and has a fault, whether or not one has ever finished. With no place chosen there is nothing to fail.
    public static func badBackup(_ m: MacSnapshot) -> Bool { m.backup.map { !$0.running && ($0.destination != nil || $0.lastFinished != nil) && ($0.health == .problem || $0.sources.contains { $0.error != nil }) } ?? false }
    public static func notCopied(_ b: BackupStatus) -> Int { b.sources.reduce(0) { $0 + max(0, $1.found - $1.saved) } }

    public static let veryLowDisk: Int64 = 5_000_000_000
    /// The disk macOS runs from, once it is under the minimum the owner set. Another disk inside the Mac may fill up without stopping anything.
    public static func lowDisk(_ m: MacSnapshot) -> DriveInfo? { m.drives.startupDisk.flatMap { ($0.knownSpare ?? 0) < 0 ? $0 : nil } }

    /// So little space that work may stop or be lost. Being under the owner's own minimum is only a full Mac, and that is a normal day.
    public static func fullDisk(_ m: MacSnapshot) -> DriveInfo? { m.drives.startupDisk.flatMap { d in d.knownFree.flatMap { $0 < veryLowDisk ? d : nil } } }

    /// A copy, a round between the Macs, a folder that moves, a VPN that starts or an update is on its way, on a Mac that answers. What a silent Mac said last is not going on.
    public static func isUnderWay(_ f: FleetSnapshot) -> Bool {
        f.macs.contains { m in
            m.state == .live && (m.backup?.running == true || m.sync?.running == true || m.proxy?.state == .starting || m.update?.job?.isGoing == true
                || m.storage?.stores.contains { $0.phase == .copying || $0.phase == .verifying } == true)
        }
    }
    /// The same of one report with a shape of its own, such as the saved chats or what this Mac carries for another: a state that passes, a progress or a move, at any depth.
    public static func isUnderWay(_ report: JSONValue) -> Bool {
        switch report {
        case let .array(a): a.contains(where: isUnderWay)
        case let .object(o):
            o.contains { key, v in
                switch key {
                case "state": v.string.map(passing.contains) ?? false
                case "running": v.bool == true
                case "progress", "move": v != .null
                default: isUnderWay(v)
                }
            }
        default: false
        }
    }
    private static let passing: Set = ["accepted", "running", "moving", "sending", "starting", "going", "deleting", "restoring"]
}
