import Foundation
import HelperCore

/// "Available until 16:00". A word, not a hold: it keeps nothing awake, and it is over when the Mac sleeps, whatever time was said.
extension Router {
    func here(_ args: Args, _ who: Who, _ title: String) async throws -> Answer {
        let by = who.owner ? "owner" : Text.safe(who.agent, max: 24); var may = who.owner; if !may { may = try await hub.setupStore.access() >= .manage }
        // What the owner said about his own Mac is not an agent's to change, unless he let agents manage it. Looked at and changed in one step.
        func put(_ h: HereUntil?) async throws -> HereUntil? {
            let (old, isDone) = await hub.takeHere(h, overOwner: may)
            guard isDone else { throw Failure(.ownerOnly, "The owner said that \(title) is here until \(Say.clock(old!.until)). Nothing was changed.", fix: "Ask the owner to change it.") }
            guard await hub.keepHere() else { throw Failure(.failed, "\(title) shows it now, but it could not be saved. After a restart of the helper it may be as before.", retry: "safe") }
            await hub.speak(); return old
        }
        switch try args.need("action") {
        case "end":
            guard let old = try await put(nil) else { return Answer(req: "", text: "Nobody had said how long \(title) is here.") }
            await hub.log("setting", "\(title) is no longer said to be here until \(Say.clock(old.until)).")
            return Answer(req: "", text: "\(title) is no longer said to be here until \(Say.clock(old.until)).", data: .object(["here": .null]))
        case "say":
            let now = Date(), end: Date
            if let u = try args.date("until") { end = u }
            else if let s = try args.num("for_s") { end = now.addingTimeInterval(s) }
            else if let c = try args.text("until_local", max: 5) { guard let d = Self.next(c, now) else { throw Failure(.usage, "Enter a time such as 16:00. Nothing was changed.") }; end = d }
            else { throw Failure(.usage, "Say until when. Nothing was changed.", fix: "MacAgentHelper here until 16:00") }
            guard end > now, end.timeIntervalSince(now) <= HereUntil.longest else { throw Failure(.usage, "Choose a time from now to a week ahead. Nothing was changed.") }
            let word = HereUntil(until: end, since: now, by: by); _ = try await put(word); await hub.log("setting", "\(title) is here until \(Say.clock(end)), said by \(Say.tool(by)).")
            let m = await hub.me(), stays = m.awake?.awake == true
            return Answer(req: "", text: "\(title) is here until \(Say.clock(end)). It ends sooner if this Mac sleeps." + (stays ? "" : " This keeps nothing awake."), facts: [Say.fact(m, me: hub.macID)], data: .object(["here": Wire.value(word)]), next: stays ? [] : ["MacAgentHelper hold --for 2h --reason TEXT"])
        default: throw Failure(.usage, "action must be say or end. Nothing was changed.")
        }
    }
    /// The coming time that the clock here shows this.
    static func next(_ clock: String, _ now: Date) -> Date? {
        let p = clock.split(separator: ":", omittingEmptySubsequences: false); guard p.count == 2, let h = Int(p[0]), let m = Int(p[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return Calendar.current.nextDate(after: now, matching: DateComponents(hour: h, minute: m, second: 0), matchingPolicy: .nextTime)
    }
}

extension Hub {
    func hereNow(_ now: Date = Date()) -> HereUntil? { here.flatMap { $0.holds(at: now) ? $0 : nil } }
    /// What was said before, and whether this took its place.
    func takeHere(_ h: HereUntil?, overOwner may: Bool) -> (old: HereUntil?, isDone: Bool) {
        let old = hereNow(); if !may, old?.by == "owner" { return (old, false) }; here = h; return (old, true)
    }
    /// Writes down what is so at this moment.
    @discardableResult func keepHere() async -> Bool {
        let h = here; return await db("here") { d in if let h { try await d.set("here.until", String(decoding: try Wire.encoder().encode(h), as: UTF8.self)) } else { try await d.run("DELETE FROM kv WHERE k='here.until'") } }
    }
    func unsay() { here = nil }        // for tests: as after a restart of the helper, with what was kept
    /// After a restart of the helper. A Mac that slept or restarted since it was said is no longer held to it.
    func loadHere(broken: Date? = Hub.lastBreak()) async throws {
        guard let s = try await ctx.db.get("here.until"), let h = try? Wire.decoder().decode(HereUntil.self, from: Data(s.utf8)), h.holds(), broken.map({ $0 <= h.since }) ?? true else { return }; here = h
    }
    /// When this Mac last woke up or started, whichever was later.
    static func lastBreak() -> Date? {
        ["kern.boottime", "kern.waketime"].compactMap { name -> Date? in
            var t = timeval(), n = MemoryLayout<timeval>.size; guard sysctlbyname(name, &t, &n, nil, 0) == 0, t.tv_sec > 0 else { return nil }; return Date(timeIntervalSince1970: Double(t.tv_sec))
        }.max()
    }
    func refreshTailnet(fresh: Bool = false) async {
        let s = peerSync; guard let t = await ask("tailnet", 12, { await s.tailnet(fresh: fresh) }) ?? nil, !t.isSame(as: tailnet) else { return }; tailnet = t
    }
    /// Before an answer about which Mac to use: those whose last reading is more than a moment old are asked again. One that is known to be away is not waited for.
    func askThoseHere() async {
        guard !currentConfig().peers.isEmpty else { return }
        let old = (peers.value ?? []).filter { $0.state == .live && lives[$0.id] == nil && Date().timeIntervalSince($0.takenAt) > 45 }.map(\.id); if !old.isEmpty { _ = await askNow(old, within: 3) }
    }
}

extension Say {
    static func way(_ m: MacSnapshot) -> String { m.way?.kind == .tailscale ? ", through Tailscale" : "" }
    static func here(_ m: MacSnapshot, now: Date = Date()) -> String { m.here.flatMap { $0.holds(at: now) ? ", here until \(clock($0.until, now: now))" : nil } ?? "" }
    static func tailnet(_ m: MacSnapshot) -> String {
        guard let t = m.tailnet else { return "" }
        let s = switch t.state { case .absent: ""; case .off: " Tailscale is off."; case .signedOut: " Tailscale is signed out."; case .waiting: " Tailscale waits for this Mac to be approved."; case .starting: " Tailscale is starting."; case .on: " Tailscale is on."; case .unknown: " Tailscale could not be read." }
        return s + (t.copies > 1 ? " Two copies of Tailscale run there." : "") + (m.way.map { " Reached \($0.kind == .tailscale ? "through Tailscale" : "at its home address") since \(clock($0.since))." } ?? "")
    }
    static func stay(_ m: MacSnapshot, until end: Date?, now: Date = Date()) -> [String: JSONValue] {
        let s = Staying(m, now: now); func b(_ x: Bool?) -> JSONValue { x.map { .bool($0) } ?? .null }
        return ["here_until": Wire.value(s.until), "stays": end == nil ? .null : b(s.until.map { $0 >= end! }), "mains": b(s.mains), "internet_steady": b(s.steady)]
    }
}
