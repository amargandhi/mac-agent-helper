import Foundation
import HelperCore
import Testing
@testable import HelperServer

struct ChatPermissionRouterTests {
    private static let args: [String: JSONValue] = [
        "source": "11111111-1111-4111-8111-111111111111",
        "recipient": "22222222-2222-4222-8222-222222222222"
    ]

    @Test func onlyAPeerOverSSHCanAskAndMissingSupportRefuses() async throws {
        let rig = try await Rig()
        defer { rig.done() }
        let denied: [(PeerInfo, String?)] = [
            (Rig.app, "mini"), (Rig.agent, "mini"), (PeerInfo(pid: 80), "mini"),
            (Rig.far, nil), (Rig.far, ""), (PeerInfo(pid: 90, agent: "claude", overSSH: true), "mini")
        ]
        for (peer, via) in denied {
            let a = await rig.ask("sync-permission", Self.args, as: peer, via: via)
            #expect(a.error?.code == .usage)
            #expect(a.data == nil)
        }
        // FakeSync uses the default protocol implementation. Only a valid peer reaches it.
        let unavailable = await rig.ask("sync-permission", Self.args, as: Rig.far, via: "mini")
        #expect(unavailable.error?.code == .notMet)
        #expect(unavailable.data == nil)
        #expect(Router.reads.contains("sync-permission") == false)
        #expect(Router.acts.contains("sync-permission") == false)
    }

    /// The peer gate's own question: only a program sshd started here, for no other Mac and with no agent in it.
    @Test func onlyThePeerGateHereCanAskForTheFolders() async throws {
        let rig = try await Rig()
        defer { rig.done() }
        let args: [String: JSONValue] = ["mac": Self.args["recipient"] ?? .null]
        for (peer, via) in [(Rig.app, nil), (Rig.agent, nil), (PeerInfo(pid: 80), nil), (Rig.far, "mini"), (PeerInfo(pid: 90, agent: "claude", overSSH: true), nil)] as [(PeerInfo, String?)] {
            let a = await rig.ask(PeerScripts.gateVerb, args, as: peer, via: via)
            #expect(a.error?.code == .usage && a.data == nil)
        }
        let unavailable = await rig.ask(PeerScripts.gateVerb, args, as: Rig.far, via: nil)
        #expect(unavailable.error?.code == .notMet && unavailable.data == nil)
        #expect(!Router.reads.contains(PeerScripts.gateVerb) && !Router.acts.contains(PeerScripts.gateVerb))
    }

    @Test func liveReplyIsNeverRecordedOrReusedAfterRevocation() async throws {
        let rig = try await Rig()
        defer { rig.done() }
        let sync = PermissionSync(base: FakeSync(w: rig.w))
        var services = rig.services
        services.sync = sync
        let router = Router(hub: rig.hub, ctx: rig.ctx, services: services)
        let q = Request(verb: "sync-permission", args: Self.args, caller: Caller(agent: "agent-helper", pid: 70, viaPeer: "mini"))
        let line = try Wire.encoder().encode(q)
        let reply = await router.handle(line: line, peer: Rig.far)
        let yes = try Wire.decoder().decode(Answer.self, from: reply)
        #expect(yes.req == q.id && yes.outcome == .complete && yes.error == nil)
        #expect(yes.data == PermissionSync.grant)
        #expect(try await rig.hub.requests.find(q.id) == nil)

        await sync.revoke()
        let no = await router.answer(q, peer: Rig.far)
        #expect(no.req == q.id && no.error?.code == .notYours && no.data == nil)
        #expect(await sync.calls == [Self.args, Self.args])
        #expect(try await rig.hub.requests.find(q.id) == nil)
    }

    private actor PermissionSync: SyncService {
        static let grant = JSONValue.object([
            "source": ChatPermissionRouterTests.args["source"] ?? .null,
            "recipient": ChatPermissionRouterTests.args["recipient"] ?? .null,
            "macID": "pro", "stores": .array([.object(["id": "claude", "path": "~/synthetic-store"])])
        ])
        let base: FakeSync
        private(set) var calls: [[String: JSONValue]] = []
        private var enabled = true
        init(base: FakeSync) { self.base = base }
        func revoke() { enabled = false }
        func chatPermission(_ args: [String: JSONValue]) async throws -> JSONValue {
            calls.append(args)
            guard enabled else { throw Failure(.notYours, "Sharing is off.") }
            return Self.grant
        }

        func status() async -> SyncStatus { await base.status() }
        func snapshots(live: Bool, deadline: TimeInterval) async -> [MacSnapshot] { [] }
        func addPeer(_ p: PeerSpec, _ how: PeerAdd) async throws -> PeerCheck { try await base.addPeer(p, how) }
        func removePeer(_ id: String) async throws { try await base.removePeer(id) }
        func replacePeers(_ list: [PeerSpec]) async throws { try await base.replacePeers(list) }
        func settling(_ change: String, _ on: Bool) async { await base.settling(change, on) }
        func forgetRemoved() async throws { try await base.forgetRemoved() }
        func call(peer: String, verb: String, args: [String: JSONValue], caller: Caller, timeout: TimeInterval) async throws -> Answer {
            try await base.call(peer: peer, verb: verb, args: args, caller: caller, timeout: timeout)
        }
        func sync(force: Bool, progress: @escaping @Sendable (String) -> Void) async throws -> SyncStatus { await status() }
        func discover() async -> [PeerSpec] { [] }
    }
}
