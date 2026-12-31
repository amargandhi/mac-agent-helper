import Foundation

/// Freshness only. It never says whether something is healthy.
public enum Freshness: String, Codable, Sendable, CaseIterable { case live, lastKnown = "last_known", unknown
    /// A word from a newer version never counts as live.
    public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
/// Health only. Kept apart from freshness on purpose.
public enum Health: String, Codable, Sendable { case ok, warning, problem, unknown
    public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }

public enum JSONValue: Codable, Sendable, Hashable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral, ExpressibleByFloatLiteral {
    case string(String), number(Double), bool(Bool), array([JSONValue]), object([String: JSONValue]), null
    public init(stringLiteral v: String) { self = .string(v) }
    public init(integerLiteral v: Int) { self = .number(Double(v)) }
    public init(booleanLiteral v: Bool) { self = .bool(v) }
    public init(floatLiteral v: Double) { self = .number(v) }
    public init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if c.decodeNil() { self = .null } else if let b = try? c.decode(Bool.self) { self = .bool(b) } else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) } else if let a = try? c.decode([JSONValue].self) { self = .array(a) } else { self = .object(try c.decode([String: JSONValue].self)) }
    }
    public func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        switch self { case .null: try c.encodeNil(); case .bool(let b): try c.encode(b); case .string(let s): try c.encode(s); case .array(let a): try c.encode(a); case .object(let o): try c.encode(o)
        case .number(let n): if n == n.rounded(), abs(n) < 1e15 { try c.encode(Int64(n)) } else { try c.encode(n) } }
    }
    public var string: String? { if case .string(let s) = self { s } else { nil } }
    public var double: Double? { if case .number(let n) = self { n } else { nil } }
    public var bool: Bool? { if case .bool(let b) = self { b } else { nil } }
    public subscript(_ k: String) -> JSONValue? { if case .object(let o) = self { o[k] } else { nil } }
}
public enum Wire {
    public static let schema = "agentbar/1"
    public static func encoder(pretty: Bool = false) -> JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]; return e }
    /// A row with a word from a newer version in it (`NewerWord`) is left out, and the rest is read.
    public static func decoder() -> JSONDecoder { let d = WireDecoder(); d.dateDecodingStrategy = .iso8601; return d }
    /// Any Codable as a JSONValue, and back.
    public static func value<T: Encodable>(_ v: T) -> JSONValue { guard let d = try? encoder().encode(v) else { return .null }; return value(json: d) ?? .null }
    /// The bytes of one value for `Answer(raw:)`. Something that cannot be written is null, as in `value`.
    public static func bytes<T: Encodable>(_ v: T) -> Data { (try? encoder().encode(v)) ?? Data("null".utf8) }
    package static func value(json d: Data) -> JSONValue? { JSONValue(json: d) ?? (try? decoder().decode(JSONValue.self, from: d)) }
    public static func decode<T: Decodable>(_ t: T.Type, from v: JSONValue) throws -> T { try decoder().decode(t, from: encoder().encode(v)) }
}
public struct Caller: Codable, Sendable { // who is asking. The server overwrites pid and proof from the socket.
    public var agent: String; public var run: String?; public var pid: Int32; public var proof: String; public var cwd: String?; public var viaPeer: String?; public var isApp: Bool
    public init(agent: String, run: String? = nil, pid: Int32, proof: String = "claimed", cwd: String? = nil, viaPeer: String? = nil, isApp: Bool = false) { self.agent = agent; self.run = run; self.pid = pid; self.proof = proof; self.cwd = cwd; self.viaPeer = viaPeer; self.isApp = isApp }
}
/// One line of JSON on the socket, then one line back. `verb` is one of the verbs in docs/CONTRACT.md.
public struct Request: Codable, Sendable { public var schema: String; public var id: String; public var verb: String; public var args: [String: JSONValue]; public var caller: Caller
    /// The one rule for a request id, whichever way it comes in. It is never shortened: two long ids could become one.
    public static func isID(_ s: String) -> Bool { (1...128).contains(s.utf8.count) && s.first != "-" && s.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 46 || $0 == 95 || $0 == 45 } }
    public static func newID() -> String { "r_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased() }
    public init(id: String = Request.newID(), verb: String, args: [String: JSONValue] = [:], caller: Caller) { self.schema = Wire.schema; self.id = id; self.verb = verb; self.args = args; self.caller = caller } }
public enum Outcome: String, Codable, Sendable { case complete, partial, notDone = "not_done", unconfirmed }
public struct Fact: Codable, Sendable { public var what: String; public var id: String; public var state: Freshness; public var health: Health?; public var ageSeconds: Int?; public var src: String; public var why: String?; public var values: [String: JSONValue]
    public init(what: String, id: String, state: Freshness, health: Health? = nil, ageSeconds: Int?, src: String, why: String? = nil, values: [String: JSONValue] = [:]) { self.what = what; self.id = id; self.state = state; self.health = health; self.ageSeconds = ageSeconds; self.src = src; self.why = why; self.values = values }
    enum CodingKeys: String, CodingKey { case what, id, state, health, ageSeconds = "age_s", src, why, values } }
public struct Failure: Codable, Sendable, Error { public var code: ErrorCode; public var message: String; public var fix: String?; public var retry: String // safe, look_up_first, no
    public var retryAfter: Int?     // remaining seconds from this answer, when a retry is scheduled
    /// The message as a sentence code, so the reader's language can show it. nil: English only.
    public var said: Said?
    public init(_ code: ErrorCode, _ message: String, fix: String? = nil, retry: String = "no", said: Said? = nil) { self.code = code; self.message = message; self.fix = fix; self.retry = retry; self.said = said } }
public enum ErrorCode: String, Codable, Sendable {
    case usage = "E_USAGE", ambiguous = "E_AMBIGUOUS", notFound = "E_NOT_FOUND", ownerOnly = "E_OWNER_ONLY", notYours = "E_NOT_YOURS", limit = "E_LIMIT", notMet = "E_NOT_MET", stale = "E_STALE", sandboxed = "E_SANDBOXED", appDown = "E_APP_DOWN", peerDown = "E_PEER_DOWN", unconfirmed = "E_UNCONFIRMED", failed = "E_FAILED"
    public var exit: Int32 { switch self { case .usage, .ambiguous, .notFound: 2; case .ownerOnly, .notYours, .limit: 3; case .notMet, .stale: 4; case .sandboxed, .appDown, .peerDown, .failed: 5; case .unconfirmed: 6 } }
}
public struct Answer: Codable, Sendable { public var schema: String; public var req: String; public var at: Date; public var outcome: Outcome; public var text: String  // plain English lines, already short
    public var facts: [Fact]
    /// Typed payload for the app: FleetSnapshot, [Series], ... Kept as bytes when it was made with `raw`, and only read from them if somebody asks here.
    public var data: JSONValue? { get { switch body { case .json(let v): v; case .raw(let d): Wire.value(json: d); case nil: nil } } set { body = newValue.map { .json($0) } } }
    public var next: [String]; public var error: Failure?
    private enum Body: Sendable { case json(JSONValue), raw(Data) }
    private var body: Body?
    public init(req: String, outcome: Outcome = .complete, text: String = "", facts: [Fact] = [], data: JSONValue? = nil, next: [String] = [], error: Failure? = nil) { self.schema = Wire.schema; self.req = req; self.at = Date(); self.outcome = outcome; self.text = text; self.facts = facts; self.next = next; self.error = error; self.data = data }
    /// `raw` is one value written by `Wire.encoder()`. It goes out as it is.
    public init(req: String, outcome: Outcome = .complete, text: String = "", facts: [Fact] = [], raw: Data, next: [String] = []) { self.init(req: req, outcome: outcome, text: text, facts: facts, next: next); body = .raw(raw) }

    private enum CodingKeys: String, CodingKey { case schema, req, at, outcome, text, facts, data, next, error }
    public init(from d: Decoder) throws { let c = try d.container(keyedBy: CodingKeys.self); try self.init(c); data = try c.decodeIfPresent(JSONValue.self, forKey: .data) }
    private init(_ c: KeyedDecodingContainer<CodingKeys>) throws {
        schema = try c.decode(String.self, forKey: .schema); req = try c.decode(String.self, forKey: .req); at = try c.decode(Date.self, forKey: .at); outcome = try c.decode(Outcome.self, forKey: .outcome); text = try c.decode(String.self, forKey: .text)
        facts = try c.decode([Fact].self, forKey: .facts); next = try c.decode([String].self, forKey: .next); error = try c.decodeIfPresent(Failure.self, forKey: .error)
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(schema, forKey: .schema); try c.encode(req, forKey: .req); try c.encode(at, forKey: .at); try c.encode(outcome, forKey: .outcome); try c.encode(text, forKey: .text)
        try c.encode(facts, forKey: .facts); try c.encodeIfPresent(data, forKey: .data); try c.encode(next, forKey: .next); try c.encodeIfPresent(error, forKey: .error)
    }
    /// The same bytes as `Wire.encoder().encode(self)`, without taking a raw payload apart. Keys are in order, so `data` comes straight after `at`.
    public func written() throws -> Data {
        guard case .raw(let d) = body else { return try Wire.encoder().encode(self) }
        var bare = self; bare.body = nil; let w = try Wire.encoder().encode(bare)
        guard let i = w.firstIndex(of: 44) else { return try Wire.encoder().encode(self) }
        var out = Data(capacity: w.count + d.count + 8); out.append(w[...i]); out.append(contentsOf: Array("\"data\":".utf8)); out.append(d); out.append(w[i...]); return out
    }
    /// An answer from the socket. Same result as JSONDecoder, much sooner when `data` is large.
    public static func read(_ d: Data) throws -> Answer {
        guard case .object(var o)? = JSONValue(json: d) else { return try Wire.decoder().decode(Answer.self, from: d) }
        let v = o.removeValue(forKey: "data"); var a = try Wire.decode(Answer.self, from: .object(o)); a.data = v == .null ? nil : v; return a
    }
    /// With `data` read straight into `T`, and left out of the answer. nil when it is something else, and then it is in the answer.
    public static func read<T: Decodable>(_ d: Data, as t: T.Type) throws -> (answer: Answer, data: T?) {
        if let x = try? Wire.decoder().decode(Typed<T>.self, from: d), x.answer.error == nil { return (x.answer, x.data) }; return (try read(d), nil)
    }
    private struct Typed<T: Decodable>: Decodable { var answer: Answer, data: T
        init(from d: Decoder) throws { let c = try d.container(keyedBy: CodingKeys.self); data = try c.decode(T.self, forKey: .data); answer = try Answer(c) } }
}
