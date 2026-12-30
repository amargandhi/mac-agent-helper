import Foundation
import HelperCore

/// The helper, as the sender needs it: one Mac's list straight from that Mac, and the sender's own notes. nil: no answer that can be trusted.
@MainActor public protocol NoticeSource {
    func list(of mac: String?) async -> NoticeList?          // nil: this Mac
    func ledger(_ action: String, _ l: NoticeLedger?) async -> (ledger: NoticeLedger, did: Bool)?
}
public struct NoticeList: Sendable { public var needs: [NeedItem], desk: NeedDesk; public init(needs: [NeedItem], desk: NeedDesk) { self.needs = needs; self.desk = desk } }

extension NeedItem {
    static let settings = "setup/"
    /// Choices an agent here asks the owner for. They are kept with the settings, and notify like any other request.
    static func settings(_ id: String, at: Date, desk: NeedDesk, mac: String) -> NeedItem { var n = NeedItem(id: settings + id, mac: mac, text: "", by: "", ref: nil, createdAt: at); n.kind = asked; n.source = desk.source; n.to = desk.sendsTo; return n }
}

/// macOS, as the sender needs it.
@MainActor public protocol NoticeCentre {
    func access() async -> NoticeAccess
    func add(_ id: String, _ text: NoticeText) async throws
    func remove(_ ids: [String])
}
@MainActor public struct NoticeClock {
    var now: () -> Date, sleep: (TimeInterval) async throws -> Void
    public init(now: @escaping () -> Date = { Date() }, sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0), tolerance: .milliseconds(200)) }) { self.now = now; self.sleep = sleep }
}

/// Its own line to the helper, so a check made here never replaces the result of something the owner just did.
public struct HelperNotices: NoticeSource {
    let socket: String
    public init(socket: String? = nil) { self.socket = socket ?? LocalFiles.socket }
    func ask(_ verb: String, _ args: [String: JSONValue]) async -> JSONValue? {
        let r = Request(verb: verb, args: args, caller: Caller(agent: "owner", pid: getpid(), proof: "owner", isApp: true))
        guard let a = try? await Transport(socket: socket).asyncSend(r, timeout: 20), a.schema == Wire.schema, a.req == r.id, a.error == nil, a.outcome == .complete else { return nil }
        return a.data
    }
    public func list(of mac: String?) async -> NoticeList? {
        var args: [String: JSONValue] = ["topic": "needs", "direct": true]; args["mac"] = mac.map(JSONValue.string)
        guard let d = await ask("show", args), d["direct"]?.bool == true, let desk = try? Wire.decode(NeedDesk.self, from: d["desk"] ?? .null), desk.state == .live,
              let p = try? Wire.decode([NeedItem].self, from: d["pending"] ?? .null), let s = try? Wire.decode([NeedItem].self, from: d["snoozed"] ?? .null) else { return nil }
        struct Ask: Decodable { let id: String, at: Date }
        let ask = mac == nil ? try? Wire.decode(Ask.self, from: d["settings"] ?? .null) : nil
        return NoticeList(needs: p + s + (ask.map { [.settings($0.id, at: $0.at, desk: desk, mac: "")] } ?? []), desk: desk)
    }
    public func ledger(_ action: String, _ l: NoticeLedger?) async -> (ledger: NoticeLedger, did: Bool)? {
        var args: [String: JSONValue] = ["action": .string(action)]; if let l { args["ledger"] = Wire.value(l) }
        guard let d = await ask("notices", args), let kept = try? Wire.decode(NoticeLedger.self, from: d["ledger"] ?? .null), let did = d["did"]?.bool else { return nil }
        return (kept, did)
    }
}
