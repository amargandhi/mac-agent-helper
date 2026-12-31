import Foundation
import HelperCore

/// The helper: one cache, one socket, one scheduler.
public final class HelperServer: @unchecked Sendable {
    public static let version = "1.0.1"
    let hub: Hub, router: Router; private let socket: SocketServer, scheduler: Scheduler, icon: IconSignalWriter; private var followers: [Task<Void, Never>] = []

    public convenience init(_ ctx: HelperContext, services: Services, socket path: String = Paths.socket.path, facts: URL = Paths.facts, peers: PeerIdentifying = SocketPeers(), news: [String] = [], restart: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        try await self.init(ctx, services: services, socket: path, facts: facts, peers: peers, news: news, updates: nil, restart: restart)
    }
    init(_ ctx: HelperContext, services: Services, socket path: String = Paths.socket.path, facts: URL = Paths.facts, peers: PeerIdentifying = SocketPeers(), news: [String] = [], updates: Updates?, restart: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        let hub = try await Hub(ctx: ctx, services: services), router = Router(hub: hub, ctx: ctx, services: services, updates: updates); try await router.moves.load(); await router.noteUpdate()
        self.hub = hub; self.router = router
        if let history = services.history as? CheckoutAsking, let git = services.mac as? CheckoutLooking { await history.looksAt(checkouts: git) }
        for n in news { await hub.log("helper", n) }          // what was put right before there was anybody to tell
        socket = SocketServer(path: path, peers: peers) { line, peer in await router.handle(line: line, peer: peer) }
        icon = IconSignalWriter(hub: hub, file: Paths.iconSignal(in: facts.deletingLastPathComponent()))
        scheduler = Scheduler(hub: hub, router: router, services: services, facts: facts, restart: restart)
    }
    /// Answers at once; readings fill in over the next seconds and say so until then.
    public func start() throws {
        try socket.start(); scheduler.start(); icon.start()
        let h = hub, s = router.s
        Task(executorPreference: Lanes.work) { [moves = router.moves] in await moves.resume() }
        // Linking through iCloud: a round after a wake or a change of network, beside the one a minute (Scheduler).
        // At start, LinkKit's switch follows the settings first, in case the helper stopped between the two.
        if s.link != nil { let r = router; Task(executorPreference: Lanes.work) { await r.alignLink(); await h.onBack { _ in Task(executorPreference: Lanes.work) { await r.linkRound() } } } }
        followers = [
            Task(executorPreference: Lanes.work) { await h.followAccounts(); await h.refreshBlocked(); await h.followLife() },        // these ask once to be told
            follow("keepFresh") { await h.works.keepFresh(h) },
            follow("followAwake", available: s.power is AwakeService) { await h.followAwake() },
            follow("followConnection", available: s.mac is ConnectionWatching) { await h.followConnection() },
            follow("followCondition", available: s.power is ConditionWatching) { await h.followCondition() }
        ].compactMap { $0 }
    }
    public func lastWord() async {
        // Leave room for the deadline's 5% tolerance inside 1.8 seconds.
        try? await within(1.7) { [hub, mac = router.s.mac] in
            if let life = await (mac as? LifeWatching)?.ending() { await hub.leaving(life) }
        }
    }
    /// What is still in memory goes into the database. After `stop`, so nothing is read any more.
    public func settle() async { await hub.settle() }
    public func stop() { followers.forEach { $0.cancel() }; followers = []; scheduler.stop(); socket.stop(); icon.stop() }
}
