import Foundation

/// Inside a `DecodingError`: a word that a newer version added, such as a provider this one does not know yet.
/// Whatever reads it with `Wire.decoder()` loses only the row of a list that holds it, never the whole answer.
public struct NewerWord: Error, Sendable, Equatable {
    public let word: String
    public init(_ word: String) { self.word = word }
}

/// `Wire.decoder()`. The same as JSONDecoder, except that a row with a newer word in it is left out and the rest is read.
/// Only a row of a list goes: an object in an array that holds the word somewhere inside it. A word that is itself the item of a list,
/// or that is not in a list at all, still fails the whole thing, because leaving it out could change what the rest means.
final class WireDecoder: JSONDecoder, @unchecked Sendable {
    static let most = 1000

    override func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try super.decode(type, from: data) }
        catch let first as DecodingError {
            guard Self.row(first) != nil, var json = JSONValue(json: data) ?? (try? super.decode(JSONValue.self, from: data)) else { throw first }
            var error = first
            for _ in 0..<Self.most {
                guard let path = Self.row(error), json.remove(at: path) else { throw first }
                do { return try super.decode(type, from: try Wire.encoder().encode(json)) }
                catch let e as DecodingError { error = e }
                catch { throw first }
            }
            throw first
        }
    }

    /// Where the row that holds a newer word is: the path up to the last array index that has more after it. nil: anything else that went wrong.
    static func row(_ e: DecodingError) -> [any CodingKey]? {
        guard case .dataCorrupted(let c) = e, c.underlyingError is NewerWord else { return nil }
        let path = c.codingPath
        guard let i = path.indices.dropLast().last(where: { path[$0].intValue != nil }) else { return nil }
        return Array(path[...i])
    }
}

extension JSONValue {
    /// Takes out the array item at the end of `path`. false: the path does not lead to one.
    mutating func remove(at path: [any CodingKey]) -> Bool {
        guard let k = path.first else { return false }
        switch self {
        case .array(var a):
            guard let i = k.intValue, a.indices.contains(i) else { return false }
            if path.count == 1 { a.remove(at: i); self = .array(a); return true }
            guard a[i].remove(at: Array(path.dropFirst())) else { return false }
            self = .array(a); return true
        case .object(var o):
            guard path.count > 1, var v = o[k.stringValue], v.remove(at: Array(path.dropFirst())) else { return false }
            o[k.stringValue] = v; self = .object(o); return true
        default: return false
        }
    }
}
