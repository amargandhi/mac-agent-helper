import CryptoKit
import Foundation
import Synchronization
import zlib

/// A large payload on its way to another Mac, packed against the one that Mac was sent before. Two pictures of one Mac a minute apart are nearly the same,
/// so about 20 KB of JSON becomes well under 1 KB. What comes out is the very same bytes, checked by their mark, or nothing.
/// Only between two helpers that both know it: `small` in the arguments asks for it and an older helper sends the whole thing.
public enum SmallReply {
    /// The largest payload that is taken in, so a damaged length cannot fill the memory.
    static let most = 8_000_000

    public static func mark(_ d: Data) -> String { SHA256.hash(data: d).prefix(12).map { String(format: "%02x", $0) }.joined() }

    /// `before`: what the other side has already, with its mark. nil: it has nothing, and this is only compressed.
    public static func pack(_ d: Data, before: (mark: String, data: Data)? = nil) -> JSONValue? {
        guard d.count <= most, let z = deflated(d, before?.data) else { return nil }
        var o: [String: JSONValue] = ["packed": .string(z.base64EncodedString()), "size": .number(Double(d.count)), "mark": .string(mark(d))]
        if let before { o["before"] = .string(before.mark) }
        return .object(o)
    }
    public static func isPacked(_ v: JSONValue) -> Bool { v["packed"]?.string != nil }
    /// nil: it was packed against something this side does not have, or it did not arrive whole. Then it is asked for again in full.
    public static func unpack(_ v: JSONValue, before: (mark: String, data: Data)? = nil) -> (mark: String, data: Data)? {
        guard let z = v["packed"]?.string.flatMap({ Data(base64Encoded: $0) }), let n = v["size"]?.double, n >= 0, n <= Double(most), let m = v["mark"]?.string else { return nil }
        var old: Data?
        if let wanted = v["before"]?.string { guard let before, before.mark == wanted else { return nil }; old = before.data }
        guard let d = inflated(z, Int(n), old), mark(d) == m else { return nil }
        return (m, d)
    }

    /// zlib looks back 32 KB at most, so only the end of what was sent before can help.
    private static func looksBack(_ d: Data) -> [UInt8] { Array(d.suffix(32_768)) }
    private static func deflated(_ d: Data, _ before: Data?) -> Data? {
        let s = stream(); defer { s.deallocate() }
        guard deflateInit2_(s, 6, Z_DEFLATED, -15, 9, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { deflateEnd(s) }
        if let before, !before.isEmpty { let b = looksBack(before); guard deflateSetDictionary(s, b, uInt(b.count)) == Z_OK else { return nil } }
        var out = [UInt8](repeating: 0, count: Int(deflateBound(s, uLong(d.count))))
        return run(s, d, &out) { deflate(s, Z_FINISH) } == Z_STREAM_END ? Data(out.prefix(Int(s.pointee.total_out))) : nil
    }
    private static func inflated(_ z: Data, _ size: Int, _ before: Data?) -> Data? {
        let s = stream(); defer { s.deallocate() }
        guard inflateInit2_(s, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(s) }
        if let before, !before.isEmpty { let b = looksBack(before); guard inflateSetDictionary(s, b, uInt(b.count)) == Z_OK else { return nil } }
        var out = [UInt8](repeating: 0, count: size + 1)          // one more, so that something longer than it says is noticed
        return run(s, z, &out) { inflate(s, Z_FINISH) } == Z_STREAM_END && Int(s.pointee.total_out) == size && s.pointee.avail_in == 0 ? Data(out.prefix(size)) : nil
    }
    /// zlib keeps the address of this, so it may not move while it is in use.
    private static func stream() -> UnsafeMutablePointer<z_stream> { let s = UnsafeMutablePointer<z_stream>.allocate(capacity: 1); s.initialize(to: z_stream()); return s }
    private static func run(_ s: UnsafeMutablePointer<z_stream>, _ d: Data, _ out: inout [UInt8], _ step: () -> Int32) -> Int32 {
        var input = Array(d)
        return input.withUnsafeMutableBufferPointer { i in
            out.withUnsafeMutableBufferPointer { o in
                s.pointee.next_in = i.baseAddress; s.pointee.avail_in = uInt(i.count); s.pointee.next_out = o.baseAddress; s.pointee.avail_out = uInt(o.count)
                return step()
            }
        }
    }
}

/// What each other Mac was sent last. Two of each: a question can be asked twice when a connection is slow, and either answer may be the one that counted.
/// Only in memory. After a restart the next answer is whole again.
public final class SentBefore: Sendable {
    private struct Sent { var mark: String, data: Data }
    private let sent = Mutex<[String: [Sent]]>([:])
    public init() {}
    public func find(_ to: String, _ mark: String?) -> (mark: String, data: Data)? {
        guard let mark else { return nil }
        return sent.withLock { $0[to]?.first { $0.mark == mark } }.map { ($0.mark, $0.data) }
    }
    public func keep(_ to: String, _ mark: String, _ data: Data) {
        guard data.count <= 262_144 else { return }
        sent.withLock { all in
            if all[to] == nil, all.count >= 16 { all.removeAll() }          // nobody has this many Macs, so somebody is making names up
            all[to] = Array(([Sent(mark: mark, data: data)] + (all[to] ?? []).filter { $0.mark != mark }).prefix(2))
        }
    }
}
