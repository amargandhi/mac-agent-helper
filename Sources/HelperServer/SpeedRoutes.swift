import Foundation
import HelperCore

/// `speed` with `routes`: which ways lead to the other Macs, the one in use, and the last speed of each. All of it is decided here, and every screen only draws it.
extension Router {
    /// The way that a test was asked to take. nil: the one in use.
    static func route(_ args: Args, _ kind: SpeedResult.Kind) throws -> MacRoute.Kind? {
        guard let w = try args.text("route", max: 20) else { return nil }
        guard kind == .mac else { throw Failure(.usage, "Only a test to another Mac can choose its connection. Nothing was tested.", fix: "MacAgentHelper speed --help") }
        guard let k = MacRoute.Kind(rawValue: w), k.isLocal else { throw Failure(.usage, "The connection is thunderbolt, ethernet or wifi. Nothing was tested.", fix: "MacAgentHelper speed routes") }; return k
    }
    func speedRoutes(_ args: Args) async throws -> Answer {
        if let k = args.keys.sorted().first(where: { !["routes", "to", "on"].contains($0) }) { throw Failure(.usage, "\(Say.quote(k, max: 30)) does not go with speed routes.", fix: "MacAgentHelper speed --help") }
        let peers = await ctx.config.value.peers; var ids = peers.map(\.id)
        if let to = try args.text("to", max: 120) { ids = [try await resolveMac(to)]; guard ids[0] != hub.macID else { throw Failure(.usage, "Name another Mac.", fix: "MacAgentHelper show macs") } }
        let l = s.sync as? LinkTesting, one = args["to"] != nil
        let found = await withTaskGroup(of: (String, [MacRoute]).self) { g in
            for id in ids { g.addTask { (id, await l?.routes(to: id, now: one) ?? []) } }      // about one Mac it is asked now. For all of them only what is known, so one that sleeps is left alone
            var o: [String: [MacRoute]] = [:]; for await (id, r) in g { o[id] = r }; return o
        }
        var all: [MacRoutes] = []
        for id in ids {
            let tests = try await hub.links.tests(kind: "mac", to: id, limit: LinkLog.mostTests)
            let routes = (found[id] ?? []).map { r in var r = r; r.last = tests.first { $0.route == r.kind }; return r }
            all.append(MacRoutes(to: id, title: Text.safe(peers.first { $0.id == id }?.title ?? id, max: 40), routes: routes))
        }
        let facts = all.flatMap { m in m.routes.map { Say.fact($0, to: m.to) } }, next = all.compactMap { m in m.routes.first { $0.last == nil }.map { "MacAgentHelper speed test mac \(m.to)" + ($0.inUse ? "" : " --over \($0.kind.rawValue)") } }
        return Answer(req: "", text: Say.fit(all.isEmpty ? ["No other Macs are on the list."] : all.map(Say.routes), tokens: 500, more: "Name one Mac, or use --json."), facts: facts, data: Wire.value(all), next: Array(next.prefix(2)))
    }
}
extension Say {
    /// "To "Mini": Thunderbolt, in use. Receive 8.6 Gbps, send 8.2 Gbps, 5 min ago. SSH encryption was the limit, not the network. Ethernet: not tested."
    static func routes(_ m: MacRoutes) -> String {
        guard !m.routes.isEmpty else { return "To \(quote(m.title, max: 40)): not reached now." }
        return "To \(quote(m.title, max: 40)): " + m.routes.map { r in
            let head = r.kind.title + (r.found ? ", found by the two Macs" : "") + (r.inUse ? ", in use" : "")
            guard let t = r.last else { return head + ", not tested yet." }
            return head + ". \(t.words), \(Text.age(Date().timeIntervalSince(t.at)))." + (SpeedLimit.words(t).map { " " + $0 } ?? "")
        }.joined(separator: " ")
    }
    static func fact(_ r: MacRoute, to: String) -> Fact {
        Fact(what: "route", id: "\(to)/\(r.kind.rawValue)", state: .live, ageSeconds: 0, src: "helper", values: ["to": .string(to), "kind": .string(r.kind.rawValue), "in_use": .bool(r.inUse), "found": .bool(r.found), "down_bytes_s": r.last?.figures.down.map { .number($0.rounded()) } ?? .null, "up_bytes_s": r.last?.figures.up.map { .number($0.rounded()) } ?? .null,
            "round_trip_ms": r.last?.figures.roundTripMs.map { .number(($0 * 10).rounded() / 10) } ?? .null, "limit": r.last?.figures.limit.map { .string($0) } ?? .null, "tested_at": r.last.map { .number($0.at.timeIntervalSince1970.rounded()) } ?? .null])
    }
}
