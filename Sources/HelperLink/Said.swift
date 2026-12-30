import Foundation

/// A sentence as a code and its values, sent beside the English text. Whoever shows it makes the sentence in the reader's language.
/// A code nobody knows, or an older helper that sends none, leaves the English text. docs/CONTRACT.md, "Sentences in other languages".
public struct Said: Codable, Sendable, Hashable {
    public var code: String, values: [Value]
    public init(_ code: String, _ values: Value...) { self.code = code; self.values = values }
    public init(from d: Decoder) throws { let c = try d.container(keyedBy: CodingKeys.self); code = try c.decode(String.self, forKey: .code); values = try c.decodeIfPresent([Value].self, forKey: .values) ?? [] }

    /// What kind of value it is, so the reader's language and region can write it. `text` is a name, which no language changes.
    public enum Value: Codable, Sendable, Hashable {
        case text(String), count(Int), decimal(Double), percent(Double), bytes(Int64), seconds(Double), time(Date)
        /// From a newer helper. The whole sentence then stays in English.
        case unknown
        private enum Kind: String, CodingKey { case text, count, decimal, percent, bytes, seconds, time }
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: Kind.self)
            self = switch c.allKeys.first {
            case .text?: .text(try c.decode(String.self, forKey: .text)); case .count?: .count(try c.decode(Int.self, forKey: .count)); case .decimal?: .decimal(try c.decode(Double.self, forKey: .decimal))
            case .percent?: .percent(try c.decode(Double.self, forKey: .percent)); case .bytes?: .bytes(try c.decode(Int64.self, forKey: .bytes)); case .seconds?: .seconds(try c.decode(Double.self, forKey: .seconds))
            case .time?: .time(try c.decode(Date.self, forKey: .time)); case nil: .unknown
            }
        }
        public func encode(to e: Encoder) throws {
            var c = e.container(keyedBy: Kind.self)
            switch self {
            case .text(let v): try c.encode(v, forKey: .text); case .count(let v): try c.encode(v, forKey: .count); case .decimal(let v): try c.encode(v, forKey: .decimal); case .percent(let v): try c.encode(v, forKey: .percent)
            case .bytes(let v): try c.encode(v, forKey: .bytes); case .seconds(let v): try c.encode(v, forKey: .seconds); case .time(let v): try c.encode(v, forKey: .time); case .unknown: break
            }
        }
    }
}
