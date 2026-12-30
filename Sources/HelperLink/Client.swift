import Darwin
import Foundation

public struct Client: Sendable {
    package let hub: ChangeHub

    public init() { self.init(endpoint: .standard) }
    public init(endpoint: Endpoint) { self.init(endpoint: endpoint, caller: Caller(agent: "unknown", pid: getpid())) }
    package init(endpoint: Endpoint, caller: Caller) { self.init(endpoint: endpoint, caller: caller, reader: nil) }
    package init(endpoint: Endpoint, caller: Caller = Caller(agent: "unknown", pid: getpid()), reader: Transport.Reader?,
                 now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                 sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        hub = ChangeHub(LinkSession(endpoint: endpoint, caller: caller, reader: reader), now: now, sleep: sleep)
    }

    public static func newID() -> String { Request.newID() }
    public func capabilities() async throws -> Capabilities { try await hub.capabilities() }

    public func read<T: Decodable & Sendable>(_ query: Query<T>) async throws -> Reply<T> {
        do {
            let reply = try await hub.session.read(query, since: nil, after: nil)
            if reply.problem != nil { await hub.forget() }
            return reply
        } catch { await hub.forget(); throw error }
    }
    public func perform<T: Decodable & Sendable>(_ action: Action<T>, id: String) async throws -> Reply<T> {
        guard Request.isID(id) else { throw Problem(.usage, .badID) }
        if let feature = action.feature {
            let supported = try await capabilities()
            guard supported.has(feature) else { throw Problem.missing(feature) }
        }
        let session = hub.session, r = Request(id: id, verb: action.verb, args: action.args, caller: session.caller)
        let (a, value) = try await session.exchange(r, action.timeout, act: true) { try Answer.read($0, as: T.self) }
        var reply = Reply(a, value: value ?? a.data.flatMap { try? Wire.decode(T.self, from: $0) })
        if a.outcome == .unconfirmed { reply.problem = .unconfirmed(id) }
        else if reply.value == nil && a.error == nil { throw Problem.unconfirmed(id) }
        return reply
    }

    public func changes<T: Decodable & Sendable>(_ query: Query<T>, since: Revision? = nil) -> AsyncThrowingStream<Reply<T>, Error> {
        hub.stream(query, since: since)
    }
}

/// A single exchange has no reference back to its feed. A late answer can outlive the client.
struct LinkSession: Sendable {
    let endpoint: Endpoint, caller: Caller, reader: Transport.Reader?
    func exchange<T: Sendable>(_ r: Request, _ timeout: TimeInterval, act: Bool = false,
                               decode: @escaping @Sendable (Data) throws -> (Answer, T?)) async throws -> (Answer, T?) {
        let transport = Transport(socket: endpoint.socket.path, isAct: { _ in act })
        do { return try await transport.receive(r, timeout: timeout, reader: reader, decode: decode) }
        catch let f as Failure { throw Problem(f, request: r.verb == "show" ? r.args["id"]?.string : r.id, fromHelper: false) }
        catch let p as Problem { throw p }
        catch { throw act ? Problem.unconfirmed(r.id) : Problem(.failed, .replyLost, remedy: .tryAgain, retry: .safe) }
    }

    private struct Features: Decodable, Sendable { let link: Capabilities? }
    func features() async throws -> Capabilities {
        let r = Request(verb: "snapshot", args: ["scope": "fleet", "link": "features"], caller: caller)
        let (a, box) = try await exchange(r, 12) { try Answer.read($0, as: Features.self) }
        if let f = a.error { throw Problem(f, request: r.id, fromHelper: true) }
        guard let box else { throw Problem.unreadable }
        return box.link ?? .older
    }

    func read<T>(_ q: Query<T>, since: Revision?, after: Double?, id: String = Request.newID()) async throws -> Reply<T> {
        let r = q.request(caller, since: since, after: after, id: id)
        if let local = q.local {
            let value = try await Transport.offMain { try local(endpoint) }
            return Reply(Answer(req: r.id), value: value)
        }
        let (a, box) = try await exchange(r, q.timeout, decode: q.decode)
        if let lookup = q.lookup {
            let state = try lookup(a)
            var reply = Reply(a, value: state)
            if state != nil { reply.problem = nil }
            return reply
        }
        if a.error != nil { return Reply(a, value: a.data.flatMap { try? Wire.decode(T.self, from: $0) }) }
        guard let box else { throw Problem.unreadable }
        if box.missing { throw Problem.missing(Capabilities.summary) }
        if box.unchanged, since == nil || since != box.revision { throw Problem.unreadable }
        var reply = Reply(a, value: box.value, revision: box.revision, unchanged: box.unchanged)
        reply.liveMac = box.liveMac
        return reply
    }
}
