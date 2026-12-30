import Foundation
import HelperCore

typealias Args = [String: JSONValue]
extension Dictionary where Key == String, Value == JSONValue {
    func text(_ k: String, max: Int = 200) throws -> String? {
        guard let v = self[k], v != .null else { return nil }
        guard let s = v.string else { throw Failure(.usage, "Enter text for \(k). Nothing was done.") }
        let t = Text.safe(s, max: max); return t.isEmpty ? nil : t
    }
    func need(_ k: String, max: Int = 200) throws -> String { guard let s = try text(k, max: max) else { throw Failure(.usage, "Enter \(k). Nothing was done.") }; return s }
    /// Words that are compared with others later. Cut to fit, two that begin the same would become one, so words that are too long are refused.
    func whole(_ k: String, most: Int, _ so: String = "Nothing was saved.") throws -> String {
        let s = try need(k, max: .max); guard s.count <= most else { throw Failure(.usage, "\(k) can have \(most) characters at most. This has \(s.count). \(so)", fix: "Say it in fewer words.") }; return s
    }
    /// A path or saved id, exactly as given: tidying its spaces would name a different file.
    func exact(_ k: String) throws -> String {
        guard let s = self[k]?.string, !s.isEmpty else { throw Failure(.usage, "Enter \(k). Nothing was done.") }
        guard s.utf8.count <= 1000, !s.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else { throw Failure(.usage, "Use up to 1,000 bytes for \(k), without line breaks or control characters. Nothing was done.") }
        return s
    }
    /// Left out means the latest one. Empty, null or anything else that is no id is refused, and never taken for "the latest".
    func changeID(_ list: String) throws -> String? {
        guard let v = self["id"] else { return nil }
        guard let s = v.string, (1...40).contains(s.utf8.count), s.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) }) else { throw Failure(.usage, "That is not the id of a change. Nothing was changed.", fix: list) }
        return s
    }
    func folder() throws -> String? { self["folder"] == nil || self["folder"] == .null ? nil : try exact("folder") }
    func num(_ k: String, accepting valid: (Double) -> Bool = { _ in true }) throws -> Double? {
        guard let v = self[k], v != .null else { return nil }
        guard let d = v.double ?? v.string.flatMap(Double.init), d.isFinite, valid(d) else { throw Failure(.usage, "Enter a number for \(k). Nothing was done.") }; return d
    }
    /// GB as bytes. Text keeps every digit; a number is taken as it is written, not as the nearest binary fraction.
    func gigabytes(_ k: String) throws -> Int64? {
        guard let v = self[k], v != .null else { return nil }
        guard let b = Text.gigabytes(v.string ?? v.double.map { $0 == $0.rounded() && abs($0) < 1e15 ? String(Int64($0)) : "\($0)" } ?? "") ?? v.double.flatMap({ $0 >= 0 && $0 < 9e9 ? Int64(($0 * 1e9).rounded(.up)) : nil }) else { throw Failure(.usage, "\(k) must be a size in GB, such as 8. Nothing was done.") }; return b
    }
    func flag(_ k: String) throws -> Bool? {
        guard let v = self[k], v != .null else { return nil }
        guard let b = v.bool ?? v.string.flatMap({ ["true": true, "false": false][$0] }) else { throw Failure(.usage, "Choose true or false for \(k). Nothing was done.") }; return b
    }
    /// ISO text or seconds since 1970.
    func date(_ k: String) throws -> Date? {
        guard let v = self[k], v != .null else { return nil }
        if let d = v.double, abs(d) < 1e11 { return Date(timeIntervalSince1970: d) }
        if let s = v.string { if let d = try? Date(s, strategy: .iso8601) { return d }; let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; if let d = f.date(from: s) { return d } }
        throw Failure(.usage, "Enter a date for \(k), such as 2026-12-26T03:00:00Z. Nothing was done.")
    }
    func list(_ k: String) throws -> [String]? {
        guard let v = self[k], v != .null else { return nil }
        if case .array(let a) = v { return try a.map { guard let s = $0.string else { throw Failure(.usage, "Use a list of names for \(k). Nothing was done.") }; return s } }
        if let s = v.string { return s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        throw Failure(.usage, "Use a list of names for \(k). Nothing was done.")
    }
    /// 90s, 30m, 2h, 7d.
    func span(_ k: String, or fallback: TimeInterval) throws -> TimeInterval {
        guard let v = self[k], v != .null else { return fallback }
        if let d = v.double { return Swift.max(0, d) }
        if let s = v.string, let u = s.last, let x = Double(s.dropLast()), x >= 0, let m = ["s": 1.0, "m": 60, "h": 3600, "d": 86400][String(u)] { return x * m }
        throw Failure(.usage, "Enter a length of time for \(k), such as 24h. Nothing was done.")
    }
}

/// Who is asking, after checking what the kernel says.
struct Who: Sendable {
    var agent: String, run: String?, proof: String, owner: Bool, viaPeer: String?, key: String, app = false, agentPid: Int32? = nil      // agentPid: known only for a process on this Mac
    var holder: String?        // whose hold it is: the run, and the program that says so. nil: the program cannot be told from others
    var pid: Int32?, line: [PeerInfo.Program] = []       // an agent on this Mac: the program that asked, and everything above it
    /// Only somebody at this Mac can pass on the owner's words here.
    var isHere: Bool { viaPeer == nil && !overSSH }
    var stays = false          // this Mac was named, or another Mac sent it here: never look for the item elsewhere
    var cloud = false          // a person read that this folder is in a cloud folder, and still wants it. Never set for an agent
    var overSSH = false        // the program that asked was started over SSH, as the kernel tells it
    /// The one rule for titles, paths and an agent's own words, whichever command asks. They stay on the Mac that has the chats:
    /// for a caller on it, and for its owner's window on another Mac once that Mac has been asked back.
    var mayReadTitles: Bool { viaPeer == nil ? !overSSH : owner }
    static let noTitles = "Titles are only given on the Mac that has the chats."
    static let vouchable: Set = ["awake-mode", "awake-set", "clear-need", "snooze-need", "undo-need", "release", "hold", "here", "mailbox", "carry-set"]   // small, undoable owner acts one helper may pass to another, once checked with it
    static func isVouchable(_ verb: String, _ args: Args) -> Bool { vouchable.contains(verb) || verb == "catalogue" && ["set", "undo", "auto"].contains(args["action"]?.string) || verb == "vpn" && isVouchableVPN(args) }
    var rawRun: String?, rawVia: String?, life: String?      // for telling runs apart: never cut or tidied, so two never become one

    init(_ r: Request, peer: PeerInfo) {
        overSSH = peer.overSSH
        let claimed = Text.safe(r.caller.agent, max: 24)
        // One tool started by another can carry the outer one's run. That run is not its own.
        let run = peer.agent != nil && peer.agent != claimed ? nil : r.caller.run.map { Text.safe($0, max: 80) }
        self.run = run; rawRun = run == nil ? nil : r.caller.run
        if let via = r.caller.viaPeer, peer.agent == nil, !peer.isApp {   // an agent here is that agent, whatever it says
            viaPeer = Text.safe(via, max: 128); rawVia = via; agent = claimed.isEmpty ? "unknown" : claimed; proof = "claimed"
            owner = false
            key = "peer:\(via)/\(claimed)/\(run ?? "-")"; // That Mac's helper says which program, and when it started, as here. The process that carries the request is a new one each time.
            holder = r.args["holder"]?.string.flatMap { !$0.isEmpty && Text.safe($0, max: 400) == $0 ? "peer:\(via)/\($0)" : nil } ?? key + "@\(r.caller.pid)"; return
        }
        if peer.isApp { app = true; agent = "owner"; proof = "owner"; owner = true; key = "owner"; holder = key; return }
        if peer.agent == nil, r.args["owner"]?.bool == true, peer.hasTerminal, !peer.overSSH { agent = "owner"; proof = "owner"; owner = true; key = "owner"; holder = key; return }
        // The app's own remover: a person pressed the button, and the app runs the script that asks. It counts for the things that script does.
        if peer.agent == nil, peer.fromApp, r.args["owner"]?.bool == true, r.verb == "uninstall" || r.verb == "vpn" && ["off", "restore"].contains(r.args["action"]?.string) { agent = "owner"; proof = "owner"; owner = true; key = "owner"; holder = key; return }
        // A name a program gives itself is a label. Whose a thing is comes from the kernel: the program and when it started, or its shell.
        owner = false
        if let a = peer.agent { agent = a; agentPid = peer.agentPid; proof = "process"; pid = peer.pid; line = peer.line }
        else { agent = claimed.isEmpty || claimed == "owner" ? "unknown" : claimed; proof = agent == "unknown" ? "unknown" : "claimed" }
        let me = agent, own = peer.program(named: run != nil).map { "\(me)/" + (run.map { "\($0)@" } ?? "") + $0 }
        holder = own; life = ((peer.toolHasTTY ? peer.tool : nil) ?? peer.shell).flatMap { $0.started > 0 ? $0.id : nil }
        // What a run asked the owner for is found again by its session after a restart. Without a session, only by its program.
        key = peer.agent != nil && run != nil ? "\(me)/\(run!)" : own ?? "\(me)/-"
        localPid = peer.agentPid ?? peer.tool?.pid ?? peer.shell?.pid
    }
    private var localPid: Int32?
    /// For another Mac. It cannot look at programs here, so it is told which one asked.
    var caller: Caller { Caller(agent: agent, run: run ?? (owner || viaPeer != nil ? nil : holder.map { String($0.drop { $0 != "/" }.dropFirst()) }), pid: localPid ?? getpid(), proof: proof) }
}
