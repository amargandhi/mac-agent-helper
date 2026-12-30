import Foundation

/// Adds or takes out one start-up hook in a settings file without touching anything else in it, not even spacing or order.
package enum SettingsJSON {
    package static func addingSessionStart(_ entry: String, to text: String) throws -> String {
        let source = text.allSatisfy(\.isWhitespace) ? "{}\n" : text
        guard var expected = object(source) else { throw AgentFileFault(kind: .badJSON) }
        guard let added = try? JSONSerialization.jsonObject(with: Data(entry.utf8)) as? [String: Any] else { throw AgentFileFault(kind: .badSnippet) }
        if let hooks = expected["hooks"], !(hooks is [String: Any]) { throw unexpected }
        var hooks = expected["hooks"] as? [String: Any] ?? [:]
        if let list = hooks["SessionStart"], !(list is [Any]) { throw unexpected }
        hooks["SessionStart"] = [added] + (hooks["SessionStart"] as? [Any] ?? [])
        expected["hooks"] = hooks

        let result = try insert(entry, into: source)
        // The edit is made on the text, so prove it means exactly what was intended before it is saved.
        guard let actual = object(result), NSDictionary(dictionary: actual).isEqual(to: expected) else { throw unexpected }
        return result
    }

    /// Takes out every start-up group that only runs ours. One that also runs something else is refused, because it is no longer just ours.
    package static func removingSessionStart(where isOurs: (String) -> Bool, from text: String) throws -> String {
        guard var expected = object(text), var hooks = expected["hooks"] as? [String: Any], let groups = hooks["SessionStart"] as? [[String: Any]] else { throw unexpected }
        func runs(_ g: [String: Any]) -> [Bool] { (g["hooks"] as? [[String: Any]] ?? []).map { ($0["command"] as? String).map(isOurs) == true } }
        let mine = groups.indices.filter { runs(groups[$0]).contains(true) }
        guard !mine.isEmpty else { return text }
        guard mine.allSatisfy({ !runs(groups[$0]).contains(false) }) else { throw unexpected }
        let left = groups.indices.filter { !mine.contains($0) }.map { groups[$0] }
        hooks["SessionStart"] = left.isEmpty ? nil : left; expected["hooks"] = hooks.isEmpty ? nil : hooks

        var bytes = Array(text.utf8)
        func cut(_ find: (JSONScan, Int) -> Range<Int>?) throws {
            let scan = JSONScan(bytes: bytes); guard let r = find(scan, scan.skipSpace(from: 0)) else { throw unexpected }
            bytes.removeSubrange(scan.withComma(r))
        }
        for i in mine.reversed() { try cut { s, root in s.value(of: "hooks", inObjectAt: root).flatMap { s.value(of: "SessionStart", inObjectAt: $0) }.flatMap { s.item(i, inArrayAt: $0) } } }
        if left.isEmpty { try cut { s, root in s.value(of: "hooks", inObjectAt: root).flatMap { s.member("SessionStart", inObjectAt: $0) } } }
        if hooks.isEmpty { try cut { s, root in s.member("hooks", inObjectAt: root) } }
        let result = String(decoding: bytes, as: UTF8.self)
        guard let actual = object(result), NSDictionary(dictionary: actual).isEqual(to: expected) else { throw unexpected }
        return result
    }

    /// The one entry inside a settings snippet that ships with the app.
    package static func sessionStartEntry(in snippet: String) throws -> String {
        guard let hooks = object(snippet)?["hooks"] as? [String: Any], let list = hooks["SessionStart"] as? [[String: Any]], list.count == 1,
              let data = try? JSONSerialization.data(withJSONObject: list[0], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            throw AgentFileFault(kind: .badSnippet)
        }
        return String(decoding: data, as: UTF8.self)
    }

    package static func hasSessionStart(_ text: String, where isOurs: (String) -> Bool) -> Bool {
        guard let hooks = object(text)?["hooks"] as? [String: Any], let groups = hooks["SessionStart"] as? [[String: Any]] else { return false }
        return groups.contains { ($0["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String).map(isOurs) == true } }
    }

    /// Whether the start-up hooks run exactly what this entry runs.
    package static func runs(_ entry: String, in text: String) -> Bool {
        func commands(_ g: [String: Any]?) -> [String] { (g?["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String } }
        guard let command = commands(object(entry)).first else { return false }
        return ((object(text)?["hooks"] as? [String: Any])?["SessionStart"] as? [[String: Any]] ?? []).contains { commands($0).contains(command) }
    }

    private static let unexpected = AgentFileFault(kind: .oddHooks)
    private static func object(_ text: String) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] }

    private static func insert(_ entry: String, into text: String) throws -> String {
        let bytes = Array(text.utf8), scan = JSONScan(bytes: bytes)
        let root = scan.skipSpace(from: 0)
        let position: Int, addition: String, container: Int
        if let hooks = scan.value(of: "hooks", inObjectAt: root) {
            if let list = scan.value(of: "SessionStart", inObjectAt: hooks) { container = list; addition = "\n      \(entry)" }
            else { container = hooks; addition = "\n    \"SessionStart\": [\(entry)]" }
        } else { container = root; addition = "\n  \"hooks\": {\"SessionStart\": [\(entry)]}" }
        guard container < bytes.count else { throw unexpected }
        position = container + 1
        let next = scan.skipSpace(from: position)
        let isEmpty = next < bytes.count && (bytes[next] == UInt8(ascii: "}") || bytes[next] == UInt8(ascii: "]"))
        return String(decoding: bytes[..<position], as: UTF8.self) + addition + (isEmpty ? "\n" : ",") + String(decoding: bytes[position...], as: UTF8.self)
    }
}

/// Finds where a value starts in JSON text that is already known to be valid.
private struct JSONScan {
    let bytes: [UInt8]

    func skipSpace(from start: Int) -> Int {
        var i = start
        while i < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 }
        return i
    }

    func value(of key: String, inObjectAt start: Int) -> Int? { find(key, inObjectAt: start)?.value }
    func member(_ key: String, inObjectAt start: Int) -> Range<Int>? { find(key, inObjectAt: start).map { $0.name..<endOfValue(from: $0.value) } }
    private func find(_ key: String, inObjectAt start: Int) -> (name: Int, value: Int)? {
        guard start < bytes.count, bytes[start] == UInt8(ascii: "{") else { return nil }
        var i = skipSpace(from: start + 1)
        while i < bytes.count, bytes[i] == UInt8(ascii: "\"") {
            let end = endOfString(from: i), name = bytes[(i + 1)..<(end - 1)]
            let value = skipSpace(from: skipSpace(from: end) + 1)   // past the colon
            if name.elementsEqual(key.utf8) { return (i, value) }
            i = skipSpace(from: endOfValue(from: value))
            guard i < bytes.count, bytes[i] == UInt8(ascii: ",") else { return nil }
            i = skipSpace(from: i + 1)
        }
        return nil
    }
    func item(_ n: Int, inArrayAt start: Int) -> Range<Int>? {
        guard start < bytes.count, bytes[start] == UInt8(ascii: "[") else { return nil }
        var i = skipSpace(from: start + 1)
        for _ in 0..<n { i = skipSpace(from: endOfValue(from: i)); guard i < bytes.count, bytes[i] == UInt8(ascii: ",") else { return nil }; i = skipSpace(from: i + 1) }
        let end = endOfValue(from: i); return end > i ? i..<end : nil
    }
    /// The item with the space before it and one comma, so what is left is still a list.
    func withComma(_ r: Range<Int>) -> Range<Int> {
        var from = r.lowerBound
        while from > 0, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[from - 1]) { from -= 1 }
        let next = skipSpace(from: r.upperBound)
        if next < bytes.count, bytes[next] == UInt8(ascii: ",") { return from..<(next + 1) }
        return (from > 0 && bytes[from - 1] == UInt8(ascii: ",") ? from - 1 : from)..<(from > 0 && bytes[from - 1] == UInt8(ascii: ",") ? r.upperBound : next)
    }

    private func endOfString(from start: Int) -> Int {
        var i = start + 1
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "\\") { i += 2; continue }
            if bytes[i] == UInt8(ascii: "\"") { return i + 1 }
            i += 1
        }
        return bytes.count
    }

    private func endOfValue(from start: Int) -> Int {
        guard start < bytes.count else { return start }
        if bytes[start] == UInt8(ascii: "\"") { return endOfString(from: start) }
        var i = start, depth = 0
        while i < bytes.count {
            switch bytes[i] {
            case UInt8(ascii: "\""): i = endOfString(from: i); continue
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if depth == 0 { return i }
                depth -= 1
                if depth == 0 { return i + 1 }
            case UInt8(ascii: ","): if depth == 0 { return i }
            default: break
            }
            i += 1
        }
        return i
    }
}
