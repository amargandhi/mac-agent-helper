import Foundation
import HelperCore

/// What another Mac answered, as it is true for whoever asked here.
extension Router {
    /// The other helper does not know what this Mac calls it. A command it suggests would change this Mac, so each one gets `--on`.
    /// `lookups`: the question was about a request of that Mac itself. Otherwise a request is looked up here, where it was sent from.
    /// `data`: whether what it sent is a page of commands too. Large figures are passed on as they came.
    func fromFar(_ a: Answer, _ id: String, _ who: Who, lookups: Bool = false, data: Bool = true) async throws -> Answer {
        var a = a; let here = try await hub.setupStore.access(), read = data && a.data != nil
        // The words of a Mac whose helper is not running say "this Mac". Here that would be read as the Mac that was asked from.
        let title = await ctx.config.value.peers.first(where: { $0.id == id })?.title
        // Our own sentences only: what an agent or a chat wrote stays as it was written.
        if let m = title.map({ Text.safe($0, max: 30) }) { for (its, ours) in [("needs the live helper.", "needs the live helper on \(m)."), (Say.stillReading, Say.stillReading.replacingOccurrences(of: "This Mac is", with: "\(m) is")), ("being stopped on this Mac in that time.", "being stopped on \(m) in that time."), ("Notes agents left on this Mac.", "Notes agents left on \(m).")] where a.text.contains(its) { a.text = a.text.replacingOccurrences(of: its, with: ours) } }
        if a.error?.code == .appDown, let m = title { a.error?.message.replace("on this Mac", with: "on \(m)"); a.error?.fix?.replace("Open Mac Agent Helper.", with: "Open Mac Agent Helper on \(m).") }
        a.next = a.next.compactMap { Self.aimed($0, id, lookups) }; if let f = a.error?.fix { a.error?.fix = Self.prose(Self.plain(f), id, lookups) }; if let m = a.error?.message { a.error?.message = Self.prose(Self.plain(m), id, lookups) }; a.text = Self.prose(Self.plain(a.text), id, lookups); guard read else { return a }
        var low = false; a.data = a.data.map { Self.walk($0, id, who.owner ? nil : here, &low) }
        // An agent has the lower of both Macs' levels.
        if low { a.text += "\nAgents on this Mac have \(here.title.lowercased()), so not all of this can be changed from here." }
        return a
    }
    private static func walk(_ v: JSONValue, _ id: String, _ here: AgentAccess?, _ low: inout Bool) -> JSONValue {
        switch v {
        case .array(let l): return .array(l.map { walk($0, id, here, &low) })
        case .object(var o):
            for (k, x) in o { if let s = x.string { if ["next", "how", "undo"].contains(k) { o[k] = CommandName.starts(s) ? aimed(s, id).map(JSONValue.string) : .string(plain(s)) } } else { o[k] = walk(x, id, here, &low) } }
            if o["mayChange"] == true, let here, let need = o["level"]?.string.flatMap(AgentAccess.init) { if need > here { o["mayChange"] = false; low = true } else if o["needsWords"] == true { o["mayChange"] = false } }
            return .object(o)
        default: return v
        }
    }
    private static let takesOn = "setup|access|activity|undo|awake|catalogue|vpn|label|history|backup|show|wait|can|sync|hold|release|restore|runs|usage|github|speed"
    /// Words from another Mac as they may stand here: without the characters that steer a terminal or turn the direction of the text.
    static func plain(_ s: String) -> String {
        func steers(_ c: Unicode.Scalar) -> Bool { c != "\n" && c.properties.generalCategory == .control || (0x202A...0x202E).contains(c.value) || (0x2066...0x2069).contains(c.value) }
        return s.unicodeScalars.contains(where: steers) ? String(String.UnicodeScalarView(s.unicodeScalars.map { steers($0) ? " " : $0 })) : s
    }
    /// An agent may run a next step as it stands. So it is one command of ours, in which a shell finds nothing else to run: outside quotes only plain characters, and nothing handed on to another program.
    static func isOurs(_ s: String) -> Bool {
        let b = Array(s.utf8); guard CommandName.starts(s), b.count <= 1000, !s.contains("\n"), plain(s) == s, !(s + " ").contains(" -- ") else { return false }
        func isWord(_ c: UInt8) -> Bool { (97...122).contains(c | 32) || (48...57).contains(c) }
        var i = 0
        while i < b.count {
            switch b[i] {
            case UInt8(ascii: "'"): guard let e = b[(i + 1)...].firstIndex(of: b[i]) else { return false }; i = e
            case UInt8(ascii: "\""): guard let e = b[(i + 1)...].firstIndex(of: b[i]), !b[i..<e].contains(where: { "$`\\!".utf8.contains($0) }) else { return false }; i = e
            case UInt8(ascii: "\\"): guard i + 1 < b.count, b[i + 1] == UInt8(ascii: "'") else { return false }; i += 1
            case UInt8(ascii: "<"): return i + 2 < b.count && b.last == UInt8(ascii: ">") && b[(i + 1)..<(b.count - 1)].allSatisfy(isWord)       // a place to fill in, last
            default: guard isWord(b[i]) || b[i] >= 128 || " _.,:/@=+%-".utf8.contains(b[i]) else { return false }
            }
            i += 1
        }
        return true
    }
    private static let again = "Repeat the same command with --after "
    /// One whole command. Nil: it is none of ours, or it cannot be sent to another Mac, so it is not suggested.
    static func aimed(_ s: String, _ id: String, _ lookups: Bool = false) -> String? {
        if s.hasPrefix(again) { return s.utf8.count <= 1000 && s.dropFirst(again.count).utf8.allSatisfy { (97...122).contains($0 | 32) || (48...57).contains($0) || "-._/:".utf8.contains($0) } ? s : nil }
        guard isOurs(s) else { return nil }
        let words = s.split(separator: " "); if words.count == 3, words[2] == "--help" { return s }
        guard words.count > 1, takesOn.split(separator: "|").contains(words[1]) else { return nil }
        return s.contains(" --on ") || s.contains("--help") || !lookups && CommandName.starts(s, " show request ") ? s : "\(s) --on \(id)"
    }
    /// Commands inside a sentence. The Mac goes straight after the verb, because where a command ends there is not known.
    static func prose(_ s: String, _ id: String, _ lookups: Bool = false) -> String { s.replacing(try! Regex<(Substring, Substring)>("((?:\(CommandName.all.joined(separator: "|"))) (?:\(takesOn)))(?= (?!--help|--on \(lookups ? "" : "|request "))|$|[.,;\\n])")) { "\($0.1) --on \(id)" } }
}
