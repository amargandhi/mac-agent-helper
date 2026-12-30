import Foundation
@_exported import HelperLink

/// Blocking one-shot client for the helper socket. Used by MacAgentHelper, the app and tests.
public enum HelperClient {
    public static func send(_ r: Request, socket: String = Paths.socket.path, timeout: TimeInterval = 10) throws -> Answer { try Transport(socket: socket, isAct: { AccessTable.verbs.contains($0.verb) }).send(r, timeout: timeout) }
    /// For a large payload of a known kind: `send(r, as: [Series].self)`. See `Answer.read(_:as:)`.
    public static func send<T: Decodable>(_ r: Request, as t: T.Type, socket: String = Paths.socket.path, timeout: TimeInterval = 10) throws -> (answer: Answer, data: T?) {
        try Transport(socket: socket, isAct: { AccessTable.verbs.contains($0.verb) }).send(r, as: t, timeout: timeout)
    }
}

extension Transport {
    package init(socket: String = Paths.socket.path) { self.init(socket: socket, isAct: { AccessTable.verbs.contains($0.verb) }) }
}

extension Client {
    package static func app(_ socket: String) -> Client {
        Client(endpoint: Endpoint(socket: socket), caller: Caller(agent: "owner", pid: getpid(), proof: "owner", isApp: true))
    }
}
extension Query where Value == FleetSnapshot {
    package static func fleet(pace: Bool, background: Bool) -> Self {
        var args: [String: JSONValue] = ["scope": "fleet"]
        if pace { args["pace"] = true }; if background { args["background"] = true }
        return Self("snapshot", args, since: true, feature: Capabilities.revisions, pace: background ? .background : .viewer, same: { Wire.bytes($0) == Wire.bytes($1) })
    }
}
extension Query where Value == [Series] {
    package static func series(names: [String], from: Date, to: Date) -> Self { history("names", .array(names.map(JSONValue.string)), from, to, same: { Wire.bytes($0) == Wire.bytes($1) }) }
    package static func series(prefix: String, from: Date, to: Date) -> Self { history("prefix", .string(prefix), from, to, same: { Wire.bytes($0) == Wire.bytes($1) }) }
}
extension Query where Value == LiveWindow {
    package static func live(mac: String? = nil) -> Self {
        readings(mac, merge: { old, part in var next = old ?? LiveWindow(mac: part.mac); next.merge(part); return next }, cursor: { $0.cursor }, same: { $0 == $1 })
    }
}
