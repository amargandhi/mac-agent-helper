import Foundation

/// Reads a few named choices out of a tool's settings, and nothing else. Every other value, `env` and `mcpServers` among them,
/// is stepped over byte by byte: it is never kept, decoded or compared.
enum CopySettings {
    static let names: Set<String> = ["model", "effortLevel", "theme", "language", "outputStyle", "alwaysThinkingEnabled", "cleanupPeriodDays", "verbose", "autoUpdatesChannel",
                                     "model_reasoning_effort", "model_reasoning_summary", "model_verbosity", "personality", "approval_policy", "sandbox_mode", "web_search"]
    struct Unreadable: Error {}

    private struct Bytes {
        let file: FileHandle; var chunk = [UInt8](), at = 0, taken = 0; let size: Int
        init(_ f: FileHandle, _ n: Int) { file = f; size = n }
        mutating func next() throws -> UInt8? {
            if at == chunk.count { chunk = [UInt8](try file.read(upToCount: size) ?? Data()); at = 0; taken += chunk.count; guard taken <= 8 * 1024 * 1024 else { throw Unreadable() } }
            guard at < chunk.count else { return nil }; defer { at += 1 }; return chunk[at]
        }
        mutating func afterSpace() throws -> UInt8? { while let b = try next() { if ![32, 9, 10, 13].contains(b) { return b } }; return nil }
        /// After the opening quote. Nil when it is not wanted, or longer than any choice.
        mutating func string(keep: Bool) throws -> String? {
            var out = [UInt8](), long = false
            while let b = try next() {
                if b == 34 { return keep && !long ? String(bytes: out, encoding: .utf8) : nil }
                if b == 92 { _ = try next(); long = true; continue }                     // no choice here needs an escape
                if keep { if out.count < 80 { out.append(b) } else { long = true; out = [] } }
            }
            throw Unreadable()
        }
    }
    static func read(_ url: URL) throws -> Data {
        let f = try openReader(url); defer { try? f.close() }
        return url.pathExtension == "toml" ? try toml(f) : try json(f)
    }
    private static func json(_ f: FileHandle) throws -> Data {
        var b = Bytes(f, 4096), out: [String: Any] = [:]; guard try b.afterSpace() == 123 else { throw Unreadable() }
        var c = try b.afterSpace()
        while c == 34 {
            let key = try b.string(keep: true); guard try b.afterSpace() == 58, let v = try b.afterSpace() else { throw Unreadable() }
            let wanted = key.map(names.contains) ?? false; var end: UInt8?
            if v == 34 { if let s = try b.string(keep: wanted), let key, Setup.safeScalar(s) { out[key] = s }; end = try b.afterSpace() }
            else if v == 123 || v == 91 { var depth = 1; while depth > 0 { guard let x = try b.next() else { throw Unreadable() }; if x == 34 { _ = try b.string(keep: false) } else if x == 123 || x == 91 { depth += 1 } else if x == 125 || x == 93 { depth -= 1 } }; end = try b.afterSpace() }
            else { var word = wanted ? [v] : []; end = try b.next(); while let x = end, x != 44, x != 125 { if wanted, word.count < 20 { word.append(x) }; end = try b.next() }
                if let key, wanted { switch String(bytes: word, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) { case "true"?: out[key] = true; case "false"?: out[key] = false; case let s?: if let n = Int(s) { out[key] = n }; default: break } } }
            if end == 125 { c = 125; break }; guard end == 44 else { throw Unreadable() }; c = try b.afterSpace()
        }
        guard c == 125 else { throw Unreadable() }; return try JSONSerialization.data(withJSONObject: out, options: .sortedKeys)
    }
    /// The first table ends it, so what is under `[mcp_servers]` or an environment is not even looked for.
    private static func toml(_ f: FileHandle) throws -> Data {
        var b = Bytes(f, 256), out: [String] = []
        while var c = try b.afterSpace() {
            if c == 91 { break }; var key = [UInt8](); while c != 61, c != 10, c != 35 { if key.count < 60 { key.append(c) }; guard let n = try b.next() else { break }; c = n }
            let name = String(bytes: key, encoding: .utf8)?.trimmingCharacters(in: .whitespaces) ?? "", wanted = c == 61 && names.contains(name); var value = [UInt8](), quotes = 0, last: UInt8 = 0
            while c != 10, let n = try b.next() { c = n; if c == 34 || c == 39 { quotes = c == last ? quotes + 1 : 1; if quotes == 3 { return Data((out.joined(separator: "\n") + "\n").utf8) } } else { quotes = 0 }; last = c; if wanted, c != 10, value.count < 90 { value.append(c) } }
            guard wanted, let v = String(bytes: value, encoding: .utf8)?.trimmingCharacters(in: .whitespaces) else { continue }
            if v == "true" || v == "false" || Int(v) != nil || v.count > 2 && v.hasPrefix("\"") && v.hasSuffix("\"") && Setup.safeScalar(String(v.dropFirst().dropLast())) { out.append("\(name) = \(v)") }
        }
        return Data((out.joined(separator: "\n") + "\n").utf8)
    }
}
