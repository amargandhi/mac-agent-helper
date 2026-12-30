import Foundation
import HelperCore
import Synchronization

/// `speed` and `speed-test`. A test runs only when it is asked for, one at a time, and what it will use is known before it starts.
extension Router {
    private struct Target { var id: String?, title: String?, folder: URL?, medium: String?, there: Connection?, bytes: Int64 = 0, network = false, route: MacRoute.Kind? = nil, used: MacRoute.Kind? = nil }      // route: the way that was asked for. used: the one a test would take now

    func speed(_ args: Args) async throws -> Answer {
        if let k = args.keys.sorted().first(where: { !["kind", "to", "plan", "hotspot", "limit", "on", "route", "routes"].contains($0) }) { throw Failure(.usage, "\(Say.quote(k, max: 30)) does not go with speed.", fix: "MacAgentHelper speed --help") }
        if try args.flag("routes") == true { return try await speedRoutes(args) }
        let title = Text.safe(await ctx.config.value.macTitle, max: 30)
        if try args.flag("plan") == true {
            let (kind, t) = try await target(args), p = try await plan(kind, t, args, title)
            return Answer(req: "", text: p.text + (p.refused.map { " " + $0 } ?? ""), data: Wire.value(p))
        }
        let kind = args["kind"] == nil ? nil : try Self.kind(args); var to: String?
        if args["to"] != nil { to = kind == .mac ? try await resolveMac(try args.need("to", max: 120)) : try await target(args).1.id }          // about what was measured, so that Mac is not asked
        let n = Int(min(100, max(1, try args.num("limit") ?? 20))), way = try args["route"] == nil ? nil : Self.route(args, Self.kind(args)), all = Array(try await hub.links.tests(kind: kind?.rawValue, to: to, limit: way == nil ? n : LinkLog.mostTests).filter { way == nil || $0.route == way }.prefix(n))
        let now = await hub.network.value?.connection
        return Answer(req: "", text: Say.fit(["\(title): \(now?.words ?? "connection not known")."] + (all.isEmpty ? ["No speed tests yet."] : all.map { "\(Say.clock($0.at)) \(Say.tested($0))" }), tokens: 500, more: "Use --json for all of it."), facts: [await hub.reading("network")] + all.map { Say.fact($0) }, data: Wire.value(all), next: all.isEmpty ? ["MacAgentHelper speed test internet"] : [])
    }

    private static func kind(_ args: Args) throws -> SpeedResult.Kind {
        guard let k = SpeedResult.Kind(rawValue: try args.need("kind", max: 20)), k != .unknown else { throw Failure(.usage, "kind is internet, mac or drive. Nothing was tested.", fix: "MacAgentHelper speed --help") }; return k
    }
    private func target(_ args: Args) async throws -> (SpeedResult.Kind, Target) {
        let kind = try Self.kind(args), cfg = await ctx.config.value, route = try Self.route(args, kind)
        switch kind {
        case .mac:
            let id = try await resolveMac(try args.need("to", max: 120)); guard id != hub.macID else { throw Failure(.usage, "Name another Mac. Nothing was tested.", fix: "MacAgentHelper show macs") }
            let there = await connection(of: id), l = s.sync as? LinkTesting, isAway = await l?.silence(of: id) != nil
            // The best way there is, is taken now, so that what is said of the test is true of it.
            let used = isAway ? nil : await l?.routes(to: id, now: true).first(where: \.inUse)?.kind, k = route ?? used
            let mine = await connectionHere()?.kind, isPhone = there?.kind == .hotspot || mine == .hotspot          // a phone on a cable looks like Ethernet, and its data is not for large tests
            return (kind, Target(id: id, title: cfg.peers.first { $0.id == id }?.title ?? id, there: there, bytes: SpeedCaps.macBytes(over: isPhone && k != .thunderbolt ? nil : k), route: route, used: used))
        case .drive:
            try await readDrivesNow(); let me = await hub.me(), named = try args.text("to", max: 120)
            guard let d = named == nil || named == "internal" ? me.drives.startupDisk : try Self.only(me.drives, ["id": .string(named!)], "drive", { [$0.id, $0.name, $0.label ?? ""] }).first else { throw Failure(.notMet, "The drives of this Mac are not read yet. Nothing was tested.", fix: "Try again in a minute.", retry: "safe") }
            // Where the owner chose a place on that drive, that is ours. Otherwise a folder with our name, which goes again if it was not there.
            // Only while that place is on it: with two drives of one name the path can lead to the other one.
            let root = cfg.roots.first { r in r.driveID == d.id && d.mountPath.map { r.path == $0 || r.path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") } == true }.map { URL(filePath: $0.path, directoryHint: .isDirectory) }
            guard let folder = d.id == me.drives.startupDisk?.id ? Self.onStartupDisk(ctx.folder) : root ?? d.mountPath.map({ URL(filePath: $0, directoryHint: .isDirectory).appending(path: "AgentHelper", directoryHint: .isDirectory) }) else { throw Failure(.notMet, "\(Say.drive(d)) is not connected. Nothing was tested.") }
            guard d.readOnly != true else { throw Failure(.notMet, "\(Say.drive(d)) can only be read. Nothing was tested.") }
            guard let spare = d.knownSpare else { throw Failure(.notMet, "How full \(Say.drive(d)) is cannot be read. Nothing was tested.") }
            let bytes = min(SpeedCaps.driveBytes, spare / 2); guard bytes >= 64_000_000 else { throw Failure(.limit, "\(Say.drive(d)) has too little space above its minimum. Nothing was tested.", fix: "Make room, or test another drive.") }
            return (kind, Target(id: d.id, title: d.label ?? d.name, folder: folder, medium: d.kind == .network ? "network" : d.medium?.rawValue ?? (d.kind == .internal ? "internal" : nil), bytes: bytes, network: d.kind == .network))
        default:
            guard args["to"] == nil || args["to"] == .null else { throw Failure(.usage, "The internet test takes no name. Nothing was tested.") }; return (kind, Target())
        }
    }
    /// Our own folder, or macOS's folder for this person's temporary files when ours is on another drive.
    static func onStartupDisk(_ ours: URL) -> URL {
        func disk(_ p: String) -> dev_t? { var s = stat(); return stat(p, &s) == 0 ? s.st_dev : nil }
        var b = [CChar](repeating: 0, count: Int(PATH_MAX)); guard let a = disk(ours.path), let start = disk("/private/var"), a != start, confstr(_CS_DARWIN_USER_TEMP_DIR, &b, b.count) > 0 else { return ours }
        return URL(filePath: String(cString: b), directoryHint: .isDirectory)
    }
    private func plan(_ kind: SpeedResult.Kind, _ t: Target, _ args: Args, _ title: String) async throws -> SpeedPlan {
        var p: SpeedPlan; let name = Say.quote(t.title ?? "", max: 40)
        switch kind {
        case .mac: p = SpeedPlan(kind: kind, seconds: 10, maxBytes: t.bytes * 2, text: "Sends up to \(Text.bytes(t.bytes)) to \(name) and gets as much back, for about 10 seconds. Nothing is saved there."); p.said = [Said("speed.plan.mac", .bytes(t.bytes), .text(Text.safe(t.title ?? "", max: 40)), .count(10))]
            p.route = t.route ?? t.used; if let k = p.route, k != .other { p.text += " Goes over \(k.title)." }
        case .drive: p = SpeedPlan(kind: kind, seconds: 10, maxBytes: t.bytes * 2, text: "Writes up to \(Text.bytes(t.bytes)) to \(name), reads it back and removes it, in about 10 seconds."); p.said = [Said("speed.plan.drive", .bytes(t.bytes), .text(Text.safe(t.title ?? "", max: 40)), .count(10))]
        default:
            let used = try await hub.links.tests(kind: "internet", limit: 1).first?.figures.usedBytes
            p = SpeedPlan(kind: kind, seconds: SpeedCaps.internetSeconds, maxBytes: nil, text: "Uses as much internet as it can for \(SpeedCaps.internetSeconds) seconds. " + (used.map { "The last test used \(Text.bytes($0))." } ?? "That is about 150 MB at 100 Mbps, or 1.5 GB at 1 Gbps.")); p.said = [Said("speed.plan.internet", .count(SpeedCaps.internetSeconds)), used.map { Said("speed.plan.last", .bytes($0)) } ?? Said("speed.plan.first")]
        }
        // That Mac was asked a moment ago. If it cannot be reached there is no question to ask about its connection.
        if kind == .mac, let id = t.id, let why = await (s.sync as? LinkTesting)?.silence(of: id) { throw Failure(.peerDown, "\(Text.safe(why, max: 200)) Nothing was tested.", fix: "MacAgentHelper show macs", retry: "safe") }
        let here = await connectionHere()
        let phone = here?.kind == .hotspot ? title : t.there?.kind == .hotspot ? name : nil
        if let phone, kind != .drive || t.network, try args.flag("hotspot") != true { p.refused = "\(phone) is on a phone hotspot, so this could cost mobile data."; p.refusedSaid = Said("speed.plan.hotspot", .text(Text.safe(here?.kind == .hotspot ? title : t.title ?? "", max: 40))) }
        if p.refused == nil, kind != .drive || t.network, try args.flag("hotspot") != true, let (who, whole) = Self.isUnknown(here) ? (title, title) : kind == .mac && Self.isUnknown(t.there) ? (name, t.title ?? "") : nil {
            p.refused = Self.unknownWay(who); p.refusedSaid = Said("speed.refused.unknown", .text(Text.safe(whole, max: 40)))
        }
        return p
    }

    func speedTest(_ id: String, _ args: Args, _ who: Who, _ title: String) async throws -> Answer {
        if try args.flag("stop") == true {
            if let k = args.keys.sorted().first(where: { !["stop", "test"].contains($0) }) { throw Failure(.usage, "\(Say.quote(k, max: 30)) does not go with stopping a speed test. Nothing was stopped.", fix: "MacAgentHelper speed --help") }
            guard Self.testing.stop(hub.source, only: try args.text("test", max: 80)) else { throw Failure(.notMet, "No speed test is running on \(title).", fix: "MacAgentHelper speed") }
            return Answer(req: id, text: "The speed test on \(title) was stopped. No result was saved.")
        }
        if let k = args.keys.sorted().first(where: { !["kind", "to", "hotspot", "route"].contains($0) }) { throw Failure(.usage, "\(Say.quote(k, max: 30)) does not go with speed test. Nothing was tested.", fix: "MacAgentHelper speed --help") }
        // What is looked at first can take seconds. A stop in that time counts too.
        Self.testing.expect(hub.source, id); defer { Self.testing.forget(hub.source, id) }
        let (kind, t) = try await target(args), p = try await plan(kind, t, args, title), net = await hub.network.value
        if net?.connection?.kind == Connection.Kind.none, kind != .drive || t.network { throw Failure(.notMet, "\(title) is not connected. Nothing was tested.") }
        if let no = p.refused { throw Failure(.notMet, "\(no) Nothing was tested. \(p.text)", fix: "MacAgentHelper speed test \(kind.rawValue)\(kind == .internet ? "" : " " + (args["to"]?.string.flatMap { Self.isPlain($0) ? $0 : nil } ?? "NAME"))\(t.route.map { " --over \($0.rawValue)" } ?? "") --hotspot") }
        guard !Self.testing.isCalledOff(hub.source, id) else { throw Self.stopped }
        // What it measures runs in a task of its own, so that `stop` can end it.
        guard let work = Self.testing.begin(hub.source, id, { Task(executorPreference: Lanes.work) { [self] in try await measure(kind, t) } }) else { if Self.testing.isCalledOff(hub.source, id) { throw Self.stopped }; throw Failure(.notMet, "A speed test is already running on \(title). Nothing was started.", fix: "Wait for it to end, then try again.", retry: "safe") }
        defer { Self.testing.end(hub.source) }
        let m: LinkResult; do { m = try await work.value } catch { throw work.isCancelled ? Self.stopped : error }; guard !work.isCancelled else { throw Self.stopped }
        var f = m.figures, here = net?.connection, there = t.there
        if kind == .mac {
            // Two Macs can have a cable of their own, beside the way each has to the internet. A Thunderbolt cable is one at both ends.
            here = nil; if let port = m.port, let w = s.mac as? ConnectionWatching { here = await w.connection(through: port) }
            // The other Mac says which port of its own this connection came in on. It can be another one than it has to the internet, and then only the kind is known.
            if let k = m.there { if there?.kind != k, !(there?.kind == .hotspot && k != .thunderbolt) { there = Connection(k) } } else if here == nil || here?.kind == .thunderbolt { there = here }
        }
        if kind != .drive || t.network { f.limit = SpeedLimit.of(kind, f, here: here, there: there, sshBusy: m.sshBusy, shared: m.shared) }
        var r = SpeedResult(id: "t_" + UUID().uuidString.prefix(8).lowercased(), kind: kind, at: Date(), from: hub.macID, to: t.id, toTitle: t.title.map { Text.safe($0, max: 60) }, figures: f, here: here, there: there, vpn: kind == .drive ? nil : m.port.map(Connection.isTunnel), medium: t.medium)
        if m.overTailscale { r.overTailscale = true }
        // Compared with the last one over the same way: a cable is not a better Wi-Fi.
        let done = r, before = try await hub.links.tests(kind: kind.rawValue, to: t.id ?? "", limit: kind == .mac ? LinkLog.mostTests : 1).first { kind != .mac || $0.route == done.route }
        try await hub.links.save(r); await hub.loadTests()
        await hub.log("helper", "\(Say.tool(who.agent)) tested speed: \(Say.tested(r))")
        var lines = ["\(title), \(Say.tested(r))"]; if let w = SpeedLimit.words(r) { lines.append(w) }
        if kind == .internet, r.vpn == true { lines.append("The VPN was on, so this is the speed through it.") }
        if await hub.host.value?.busyWord == "overloaded" { lines.append("\(title) was overloaded, so the true speed may be higher.") }
        lines.append("Used \(Text.bytes(f.usedBytes))."); if let b = before { lines.append("Before, \(Say.clock(b.at)): \(Say.tested(b))") }
        return Answer(req: id, outcome: f.down == nil || f.up == nil ? .partial : .complete, text: lines.joined(separator: "\n"), facts: [Say.fact(r)], data: Wire.value(r), next: ["MacAgentHelper speed"])
    }
    private func measure(_ kind: SpeedResult.Kind, _ t: Target) async throws -> LinkResult {
        switch kind {
        case .mac: guard let l = s.sync as? LinkTesting, let to = t.id else { throw Self.noTests }; return if let k = t.route { try await l.linkSpeed(peer: to, over: k, bytes: t.bytes, seconds: SpeedCaps.secondsEachWay) } else { try await l.linkSpeed(peer: to, bytes: t.bytes, seconds: SpeedCaps.secondsEachWay) }
        case .drive: guard let m = s.mac as? SpeedTesting, let folder = t.folder else { throw Self.noTests }; return LinkResult(figures: try await m.driveSpeed(folder: folder, bytes: t.bytes, seconds: SpeedCaps.secondsEachWay), port: nil)
        default: guard let m = s.mac as? SpeedTesting else { throw Self.noTests }; return try await m.internetSpeed()
        }
    }
    private static let testing = OneTest(), stopped = Failure(.failed, "The speed test was stopped. No result was saved.", fix: "MacAgentHelper speed", retry: "safe"), noTests = Failure(.failed, "This helper cannot test speed. Nothing was tested.", fix: "Install the current version.")

    /// `show network` for a time that is past: how it was at one moment, or every change since.
    func pastNetwork(_ args: Args, _ title: String) async throws -> Answer {
        let at = try args.date("at"), to = at ?? Date()
        if args["since"] != nil {
            let from = to.addingTimeInterval(-(try args.span("since", or: 86400))), all = try await hub.links.changes(from: from, to: to)
            return Answer(req: "", text: Say.fit(["\(title), how it was connected:"] + (all.isEmpty ? ["Nothing was recorded in that time."] : all.reversed().map { "\(Say.clock($0.at)) \(Self.was($0))" }), tokens: 500, more: "Use a shorter --since."), data: Wire.value(all))
        }
        guard let c = try await hub.links.at(to) else { throw Failure(.notFound, "How \(title) was connected at \(Say.clock(to)) was not recorded.", fix: "MacAgentHelper show network --since 7d") }
        return Answer(req: "", text: "\(title) at \(Say.clock(to)): \(Self.was(c)), since \(Say.clock(c.at)).", data: Wire.value(c))
    }
    /// The same for the screen, the lid, the displays, the power and the charger.
    func pastState(_ args: Args, _ title: String) async throws -> Answer {
        let at = try args.date("at"), to = at ?? Date()
        if args["since"] != nil {
            let all = try await hub.links.conditionChanges(from: to.addingTimeInterval(-(try args.span("since", or: 86400))), to: to)
            return Answer(req: "", text: Say.fit(["\(title), what changed:"] + (all.isEmpty ? ["Nothing was recorded in that time."] : all.reversed().map { "\(Say.clock($0.at)) \($0.words)" }), tokens: 500, more: "Use a shorter --since."), data: Wire.value(all))
        }
        let all = try await hub.links.conditions(at: to); guard !all.isEmpty else { throw Failure(.notFound, "How \(title) was at \(Say.clock(to)) was not recorded.", fix: "MacAgentHelper show state --since 7d") }
        return Answer(req: "", text: "\(title) at \(Say.clock(to)): " + MacCondition.Part.allCases.compactMap { p in all.first { $0.part == p }?.words }.joined(separator: ", ") + ".", data: Wire.value(all))
    }
    private static func was(_ c: ConnectionChange) -> String { c.connection.kind == .unknown ? "not known" : c.connection.words }
}

/// The one speed test that may run on each Mac, and how to stop it.
final class OneTest: Sendable {
    typealias Work = Task<LinkResult, any Error>
    private struct State { var running: (id: String, work: Work)?, coming: [String: Bool] = [:] }       // request -> whether it was called off before it began
    private let now = Mutex<[String: State]>([:])
    func expect(_ mac: String, _ id: String) { now.withLock { $0[mac, default: State()].coming[id] = false } }
    func forget(_ mac: String, _ id: String) { now.withLock { $0[mac]?.coming[id] = nil } }
    func isCalledOff(_ mac: String, _ id: String) -> Bool { now.withLock { $0[mac]?.coming[id] == true } }
    /// nil: another one is running, or this one was called off, and it was not started.
    func begin(_ mac: String, _ id: String, _ start: () -> Work) -> Work? {
        now.withLock { var s = $0[mac] ?? State(); guard s.running == nil, s.coming[id] != true else { return nil }; let w = start(); s.running = (id, w); s.coming[id] = nil; $0[mac] = s; return w }
    }
    func end(_ mac: String) { now.withLock { $0[mac]?.running = nil } }
    /// `only`: the request that started it. Whoever started another one means that one.
    func stop(_ mac: String, only: String?) -> Bool {
        now.withLock {
            guard var s = $0[mac] else { return false }
            if let r = s.running, only == nil || only == r.id { r.work.cancel(); return true }
            let off = s.coming.keys.filter { only == nil || only == $0 }; for id in off { s.coming[id] = true }; $0[mac] = s; return !off.isEmpty
        }
    }
}

extension Say {
    /// "internet: Down 541 Mbps, up 179 Mbps, round trip 112 ms, on Ethernet"
    static func tested(_ r: SpeedResult) -> String {
        let what = r.kind == .internet ? "internet" : r.kind == .mac ? "to \(quote(r.toTitle ?? r.to ?? "", max: 40))" : "drive \(quote(r.toTitle ?? r.to ?? "", max: 40))"
        return "\(what): \(r.words)" + (r.kind == .drive && r.medium != "network" ? "" : r.here.map { ", on \($0.kind.title)" } ?? "") + (r.there.map { " to \($0.kind.title)" } ?? "") + "."
    }
    static func fact(_ r: SpeedResult) -> Fact {
        Fact(what: "speed", id: r.id, state: .live, ageSeconds: secs(r.at), src: "helper", values: ["kind": .string(r.kind.rawValue), "from": .string(r.from), "to": r.to.map { .string($0) } ?? .null, "down_bytes_s": r.figures.down.map { .number($0.rounded()) } ?? .null, "up_bytes_s": r.figures.up.map { .number($0.rounded()) } ?? .null,
            "round_trip_ms": r.figures.roundTripMs.map { .number(($0 * 10).rounded() / 10) } ?? .null, "on": r.here.map { .string($0.kind.rawValue) } ?? .null, "limit": r.figures.limit.map { .string($0) } ?? .null])
    }
}
