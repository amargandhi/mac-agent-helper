import Foundation
import HelperCore

/// The fastest way to each Mac: a Thunderbolt cable, then Ethernet, then Wi-Fi, then the rest as the list has it. Tailscale stays the second way, for when none of these answers.
/// It is looked at when a way is first taken and when macOS says that a cable came or went, and never on a timer of its own.
struct WayBook: Sendable {
    struct One: Sendable, Equatable { var host: String, port: WayPort?; var rank: Int { WayPort.rank(port) }; var route: MacRoute.Kind { TailWay(host) != nil ? .tailscale : CableWay(host) != nil ? .thunderbolt : WayPort.route(port) } }
    /// Seconds between the looks after a change. The other end of a cable needs a moment longer to get its address.
    static let tries: [Double] = [1.5, 3, 8, 20], again: TimeInterval = 600
    var order: [String: (at: Date, hosts: [String], all: [One])] = [:]
    var cables: [String: CableWay] = [:]                         // what the two Macs told each other. Kept until it leads nowhere
    var hops: [String: Int] = [:]                                // goes up each time the cable in use was taken out
    var looked: [String: (host: String, at: Date)] = [:]         // for which way in use a better one was last looked for
    var looking: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    var waiting: [String: [UUID: Task<LinkReply, Never>]] = [:]  // reads that go over a way now
    var ports: [OwnPort]?, ear: Task<Void, Never>?
    /// Looked at again when it is next needed. What was known stays: which port a way goes through has to be known still when its cable comes out.
    mutating func old(_ id: String) { order[id]?.at = .distantPast }
    mutating func forget(_ id: String) { order[id] = nil; cables[id] = nil; looked[id] = nil; looking.removeValue(forKey: id)?.task.cancel() }
    mutating func forgetOrder() { order = [:]; looked = [:]; for l in looking.values { l.task.cancel() }; looking = [:] }
}

extension SyncEngine {
    /// The ways that the list has to a Mac, and a cable that was found, fastest first. Ways that are as fast as each other stay in the order of the list.
    func order(_ p: PeerSpec) async -> [WayBook.One] {
        let hosts = p.hosts + (book.cables[p.id].map { isWay($0.host, p) ? [$0.host] : [] } ?? [])
        guard ports.isReal else { return hosts.map { .init(host: $0, port: nil) } }
        if let o = book.order[p.id], o.hosts == hosts, Date().timeIntervalSince(o.at) < WayBook.again { return o.all }
        // With one name and no cable in there is nothing to choose from, so nothing is asked.
        if hosts.count == 1, !hasCable { return [.init(host: hosts[0], port: nil)] }
        let ports = ports, all = await withTaskGroup(of: (Int, WayPort?).self) { g in
            for (i, h) in hosts.enumerated() { g.addTask { (i, await ports.port(of: h)) } }
            var o = [WayPort?](repeating: nil, count: hosts.count); for await (i, w) in g { o[i] = w }; return o
        }
        // A cable that was taken out leaves its address leading to the router, or to a port with nothing at the other end. Only a way over a port that has a connection comes first.
        let up = Set(ports.now().map(\.name)), list = zip(hosts, all).map { h, w in WayBook.One(host: h, port: w.map { w in up.contains(w.name) ? w : { var w = w; w.isDirect = false; return w }() }) }
        let sorted = list.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element)
        book.order[p.id] = (Date(), hosts, sorted); return sorted
    }
    /// The same without looking, for when a way is known to work and somebody waits.
    func knownOrder(_ p: PeerSpec) -> [String] { book.order[p.id]?.all.map(\.host).filter { isWay($0, p) } ?? p.hosts }
    var hasCable: Bool { ports.now().contains { $0.kind == .thunderbolt } }

    /// A way was just taken, or answered again. If a faster one could be there it is looked for beside, and nobody waits for that.
    func lookFurther(_ id: String) {
        guard ports.isReal, let r = routes[id], book.looking[id] == nil else { return }
        if let l = book.looked[id], l.host == r.host {
            guard Date().timeIntervalSince(l.at) >= WayBook.again else { return }
            guard let all = book.order[id]?.all, let mine = all.first(where: { $0.host == r.host }), all[0].rank < mine.rank else { return }      // the best one is in use
        }
        look(id, [0])
    }
    private func look(_ id: String, _ waits: [Double]) {
        book.looking.removeValue(forKey: id)?.task.cancel(); let n = UUID()
        book.looking[id] = (n, Task { [weak self] in await self?.climb(id, waits); await self?.lookedNow(id, n) })
    }
    private func lookedNow(_ id: String, _ n: UUID) { if book.looking[id]?.id == n { book.looking[id] = nil } }
    /// For a speed test and whoever asks which ways there are: the best way is in use when this is over.
    func takeBest(_ id: String) async {
        guard ports.isReal else { return }; if let l = book.looking[id] { await Self.patiently(l.task) }
        guard let r = routes[id], book.order[id]?.all.first?.host != r.host || hasCable && WayPort.rank(book.order[id]?.all.first?.port) > 0 else { return }
        look(id, [0]); if let l = book.looking[id] { await Self.patiently(l.task) }
    }
    /// A key can wait for its owner to allow it. The look goes on then, but whoever asked is told of the way in use.
    private static func patiently(_ t: Task<Void, Never>) async {
        let (done, c) = AsyncStream.makeStream(of: Void.self), a = Task { await t.value; c.finish() }, b = Task { try? await Task.sleep(for: .seconds(8)); c.finish() }
        for await _ in done {}; a.cancel(); b.cancel()
    }

    private enum Taken { case yes, no, stop }
    /// Moves to the first faster way that answers and is the right Mac. The one in use stays until then.
    private func climb(_ id: String, _ waits: [Double]) async {
        for wait in waits {
            if wait > 0 { do { try await Task.sleep(for: .seconds(wait)) } catch { return }; book.old(id) }
            guard !Task.isCancelled, let p = await context.config.value.peers.first(where: { $0.id == id }), let r = routes[id], TailWay(r.host) == nil else { return }      // over Tailscale the ways at home are tried by the next question
            book.looked[id] = (r.host, Date())
            var all = await order(p)
            if all.first?.rank != 0, p.uuid != nil, hasCable {
                // The two Macs may have a cable that nobody wrote down. The other one is asked for its end of it, over the way that works.
                let turn = gone[id], said = await link.run(r.host, PeerScripts.askingCable, input: nil, timeout: 10); guard gone[id] == turn, !Task.isCancelled else { return }
                for w in CableWay.ways(said.ok ? said.out : "", own: ports.now(), over: CableWay(r.host)?.over ?? r.host) {
                    switch await take(p, w.host) { case .yes: book.cables[id] = w; book.old(id); _ = await order(p); return; case .stop: return; case .no: continue }
                }
                all = await order(p)
            }
            guard let mine = all.first(where: { $0.host == routes[id]?.host })?.rank else { return }
            let better = all.prefix { $0.rank < mine }; if better.isEmpty, all.first?.rank == 0 || !hasCable { return }
            for b in better {
                switch await take(p, b.host) { case .yes, .stop: return; case .no: if b.host == book.cables[id]?.host { book.cables[id] = nil; book.old(id) } }
            }
        }
    }
    /// Whether anything answers there is asked first, without signing in. A key that waits to be allowed is asked for once and not again.
    private func take(_ p: PeerSpec, _ host: String) async -> Taken {
        let turn = gone[p.id]; guard await link.isAnswering(host), !Task.isCancelled else { return .no }
        let o = await link.open(host, timeout: 45); guard gone[p.id] == turn, !Task.isCancelled else { return .stop }
        guard o.ok else { return Why.needsApproval(o) ? .stop : .no }
        guard await wrong(p, host) == nil else { return .no }; guard gone[p.id] == turn, !Task.isCancelled, routes[p.id] != nil else { return .stop }
        book.looked[p.id] = (host, Date()); went(p.id, host); down[p.id] = nil; misses[p.id] = nil; return .yes
    }

    /// Listens from the first use on.
    func hearPorts() {
        guard ports.isReal, book.ear == nil else { return }; let all = ports.changes(); book.ports = ports.now()
        book.ear = Task { [weak self] in for await _ in all { await self?.portsChanged() } }
    }
    /// A cable was taken out: what went over it moves to the next way at once. One was put in: a faster way is looked for beside the one in use.
    func portsChanged() async {
        let now = ports.now(), was = book.ports; guard now != was else { return }; book.ports = now
        let up = Set(now.map(\.name)), lost = Set((was ?? []).map(\.name)).subtracting(up), isMore = now.contains { !(was ?? []).contains($0) }
        let via = book.order.mapValues(\.all), peers = await context.config.value.peers; for id in via.keys { book.old(id) }
        for (id, r) in routes {
            if let port = via[id]?.first(where: { $0.host == r.host })?.port?.name, lost.contains(port) {
                routes[id] = nil; book.hops[id, default: 0] += 1; book.looked[id] = nil; book.looking.removeValue(forKey: id)?.task.cancel()
                for t in (book.waiting[id] ?? [:]).values { t.cancel() }
                let link = link; Task { await link.close(r.host) }
                if let p = peers.first(where: { $0.id == id }) { Task { _ = try? await self.reach(p, timeout: 10, evenIfDown: true, forWord: true) } }       // so that the next question finds it open
            } else if isMore { if TailWay(r.host) != nil { homeTried[id] = nil } else { look(id, WayBook.tries) } }
        }
        // One that did not answer may do so over the new cable. One that sleeps is left alone.
        if isMore { for (id, d) in down where !asleep.contains(id) && d.until.timeIntervalSinceNow <= Self.pauses.last! { down[id] = nil; misses[id] = nil } }
    }

    /// One step of something longer that only reads: over the way in use now, and once more over the next one when its cable was taken out meanwhile.
    func steady(_ p: PeerSpec, _ host: String, _ ask: @escaping @Sendable (String) async -> LinkReply) async -> LinkReply {
        let n = book.hops[p.id], at = routes[p.id]?.host ?? host, r = await cuttable(p.id) { await ask(at) }
        guard !r.ok, book.hops[p.id] != n, !Task.isCancelled, let next = try? await reach(p, timeout: 10, evenIfDown: true) else { return r }
        return await cuttable(p.id) { await ask(next) }
    }
    /// A read that ends at once when its way is gone. A connection that the owner opened cannot be closed here, and would keep it waiting.
    func cuttable(_ id: String, _ ask: @escaping @Sendable () async -> LinkReply) async -> LinkReply {
        let n = UUID(), t = Task { await Shell.$endsWithCaller.withValue(true) { await ask() } }
        book.waiting[id, default: [:]][n] = t; defer { book.waiting[id]?[n] = nil }
        return await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
    }
}

/// What a copy of chats uses in place of the plain connection, so that a cable that comes or goes in the middle of it is no fault.
struct SteadyLink: PeerTransport {
    let engine: SyncEngine, peer: PeerSpec, link: PeerTransport
    func open(_ host: String, timeout: TimeInterval) async -> LinkReply { await link.open(host, timeout: timeout) }
    func run(_ host: String, _ command: [String], input: String?, timeout: TimeInterval) async -> LinkReply { await engine.steady(peer, host) { await link.run($0, command, input: input, timeout: timeout) } }
    func fetch(_ host: String, folder: String, files: [String], into: URL, timeout: TimeInterval) async -> LinkReply { await engine.steady(peer, host) { await link.fetch($0, folder: folder, files: files, into: into, timeout: timeout) } }
    func resume(_ host: String, folder: String, file: String, into: URL, timeout: TimeInterval) async -> LinkReply { await engine.steady(peer, host) { await link.resume($0, folder: folder, file: file, into: into, timeout: timeout) } }
}
