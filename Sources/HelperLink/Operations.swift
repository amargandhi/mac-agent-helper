import Foundation

/// Both the mark and the picture are fields of the same object. An old helper can send a very large fleet in place of a summary.
package struct Marked<T: Decodable & Sendable>: Decodable, Sendable {
    package let value: T?, revision: Revision?, unchanged: Bool, missing: Bool
    var liveMac: String?
    private enum Keys: String, CodingKey { case revision, unchanged, link, mac }
    package init(_ value: T) { self.value = value; revision = nil; unchanged = false; missing = false }
    package init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Keys.self)
        liveMac = try? c.decodeIfPresent(String.self, forKey: .mac)
        revision = try c.decodeIfPresent(Revision.self, forKey: .revision)
        unchanged = try c.decodeIfPresent(Bool.self, forKey: .unchanged) == true
        missing = T.self == Summary.self && !unchanged && !c.contains(.link)
        value = unchanged || missing ? nil : try T(from: d)
    }
}

package enum Pace: Sendable {
    case viewer, background, summary, icon, series, live, request
    var watches: Bool { self == .viewer || self == .background || self == .summary || self == .icon }
}

public struct Query<Value: Decodable & Sendable>: Sendable {
    package typealias Decode = @Sendable (Data) throws -> (Answer, Marked<Value>?)
    package let verb: String, args: [String: JSONValue], key: String, timeout: TimeInterval
    package let takesSince: Bool, feature: String?, pace: Pace, decode: Decode, last: TimeInterval?
    package let merge: @Sendable (Value?, Value) -> Value, cursor: @Sendable (Value) -> Double?
    package let same: @Sendable (Value, Value) -> Bool
    package let local: (@Sendable (Endpoint) throws -> Value)?
    package let lookup: (@Sendable (Answer) throws -> Value?)?

    package init(_ verb: String, _ args: [String: JSONValue], timeout: TimeInterval = 12, since: Bool = false, feature: String?, pace: Pace, last: TimeInterval? = nil,
                 decode: Decode? = nil, merge: @escaping @Sendable (Value?, Value) -> Value = { _, new in new },
                 cursor: @escaping @Sendable (Value) -> Double? = { _ in nil }, same: @escaping @Sendable (Value, Value) -> Bool,
                 local: (@Sendable (Endpoint) throws -> Value)? = nil, lookup: (@Sendable (Answer) throws -> Value?)? = nil) {
        self.verb = verb; self.args = args; key = verb + String(decoding: Wire.bytes(args), as: UTF8.self) + (last.map { " last \($0)" } ?? "")
        self.timeout = timeout; takesSince = since; self.feature = feature; self.pace = pace
        self.decode = decode ?? { bytes in
            if since || pace == .live { return try Answer.read(bytes, as: Marked<Value>.self) }
            let (a, v) = try Answer.read(bytes, as: Value.self); return (a, v.map { Marked($0) })
        }
        self.merge = merge; self.cursor = cursor; self.same = same; self.local = local; self.lookup = lookup; self.last = last
    }

    package func request(_ caller: Caller, since: Revision?, after: Double?, id: String = Request.newID()) -> Request {
        var a = args
        if takesSince { a["since"] = .string(since?.text ?? "none") }
        if let last { let to = Date(); a["from"] = Wire.value(to.addingTimeInterval(-last)); a["to"] = Wire.value(to) }
        if pace == .live { a["wait"] = .bool(after != nil); a["after"] = after.map(JSONValue.number) }
        return Request(id: id, verb: verb, args: a, caller: caller)
    }
    package static func history(_ field: String, _ selection: JSONValue, _ from: Date, _ to: Date, same: @escaping @Sendable (Value, Value) -> Bool) -> Self {
        Self("series", [field: selection, "from": Wire.value(from), "to": Wire.value(to)], feature: Capabilities.series, pace: .series, same: same)
    }
    /// The span ends at the moment of each read, so a graph that is followed moves on.
    package static func history(_ field: String, _ selection: JSONValue, last: TimeInterval, same: @escaping @Sendable (Value, Value) -> Bool) -> Self {
        Self("series", [field: selection], feature: Capabilities.series, pace: .series, last: last, same: same)
    }
    package static func readings(_ mac: String?, merge: @escaping @Sendable (Value?, Value) -> Value,
                                 cursor: @escaping @Sendable (Value) -> Double?, same: @escaping @Sendable (Value, Value) -> Bool) -> Self {
        var a: [String: JSONValue] = ["wait": false]; a["on"] = mac.map(JSONValue.string)
        return Self("live", a, timeout: 9, feature: Capabilities.live, pace: .live, merge: merge, cursor: cursor, same: same)
    }
}
extension Query where Value == Summary {
    public static var summary: Self { Self("snapshot", ["scope": "fleet", "link": "summary", "background": true], since: true, feature: Capabilities.summary, pace: .summary, same: { $0 == $1 }) }
}
extension Query where Value == Icon {
    public static var icon: Self {
        Self("icon", [:], feature: Capabilities.icon, pace: .icon, same: { $0 == $1 }, local: { endpoint in
            guard Transport.pid(of: endpoint.socket.path) != nil else { throw Problem(.appDown, .helperMissing, remedy: .openHelper, retry: .safe) }
            do { return try Wire.decoder().decode(Icon.self, from: Data(contentsOf: endpoint.signal)) }
            catch CocoaError.fileReadNoSuchFile { throw Problem.missing(Capabilities.icon) }
            catch { throw Problem.unreadable }
        })
    }
}
extension Query where Value == [Recording] {
    public static func series(names: [String], from: Date, to: Date) -> Self { history("names", .array(names.map(JSONValue.string)), from, to, same: { $0 == $1 }) }
    public static func series(prefix: String, from: Date, to: Date) -> Self { history("prefix", .string(prefix), from, to, same: { $0 == $1 }) }
    public static func series(names: [String], last seconds: TimeInterval) -> Self { history("names", .array(names.map(JSONValue.string)), last: seconds, same: { $0 == $1 }) }
    public static func series(prefix: String, last seconds: TimeInterval) -> Self { history("prefix", .string(prefix), last: seconds, same: { $0 == $1 }) }
}
extension Query where Value == LiveReadings {
    public static func live(mac: String? = nil) -> Self {
        readings(mac, merge: { old, part in var next = old ?? LiveReadings(mac: part.mac); next.merge(part); return next }, cursor: { $0.cursor }, same: { $0 == $1 })
    }
}
private struct ReceiptData: Decodable {
    // A receipt can include the result of any act. Its contents do not tell us whether the act succeeded.
    init(from d: Decoder) throws {}
}
extension Query where Value == RequestState {
    public static func request(_ id: String) -> Self {
        Self("show", ["topic": "request", "id": .string(id)], feature: Capabilities.request, pace: .request,
             decode: { (try Answer.read($0, as: ReceiptData.self).answer, nil) }, same: { $0 == $1 }, lookup: { try requestState($0, id) })
    }
}

/// agentbar/1 has no receipt flag. Only Lookup.what's prefix distinguishes a stored refusal from a refusal to look it up.
package func requestState(_ a: Answer, _ id: String) throws -> RequestState? {
    if a.error?.code == .unconfirmed || a.outcome == .unconfirmed { return RequestState(id: id, state: .unknown) }
    if a.text.hasPrefix("Request \(id) (") {
        let p = a.error.map { Problem($0, request: id, fromHelper: true) }
        return RequestState(id: id, state: p == nil ? .done : .refused, problem: p)
    }
    if a.error?.code == .notFound { return RequestState(id: id, state: .noRecord) }
    if a.error == nil { throw Problem.unreadable }
    return nil
}

public struct Action<Value: Decodable & Sendable>: Sendable {
    package let verb: String, args: [String: JSONValue], feature: String?, timeout: TimeInterval
    package init(_ verb: String, _ args: [String: JSONValue], feature: String?, timeout: TimeInterval = 20) {
        self.verb = verb; self.args = args; self.feature = feature; self.timeout = timeout
    }
}
extension Action where Value == Snoozed {
    public static func snooze(need id: String, text: String?, on mac: String? = nil, minutes: Int) -> Self {
        var args: [String: JSONValue] = ["id": .string(id), "minutes": .number(Double(minutes))]
        args["text"] = text.map(JSONValue.string); args["on"] = mac.map(JSONValue.string)
        if let mac, mac != "all" { args["on_exact"] = true }
        return Self("snooze-need", args, feature: nil)     // every helper of agentbar/1 has this verb, so nothing is asked first
    }
}
