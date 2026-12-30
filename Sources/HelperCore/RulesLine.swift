import Foundation

/// Where the one line for agents goes in a rules file, and how to tell it is already there.
/// Works on whole lines and gives every other byte back as it was.
package enum RulesLine {
    package enum Found: Equatable { case none, exact, misplaced, old, own }
    /// Wordings this app has installed before, the longest first because one may start with another. Add the old one here when packaging/agent/rules-line.md changes.
    package static let earlier = ["For Mac load, usage limits, disk space, drives or keeping awake during long jobs, start with `agentbar show`. To set up this Mac or change a setting, start with `agentbar setup`. For what works on this Mac, run `agentbar can`. When a Mac command fails, run `agentbar guide 'the error'`.",
                          "For Mac load, usage limits, disk space, drives or keeping awake during long jobs, start with `agentbar show`. For what works on this Mac, run `agentbar can`. When a Mac command fails, run `agentbar guide 'the error'`.",
                          "Before you work something out, run `agentbar history before 'a few words'`: it may be solved already on one of these Macs. For token use, account limits or which Mac has room, start with `agentbar show`.",
                          "For Mac load, usage limits, disk space, drives or keeping awake during long jobs, start with `agentbar show`."]
    private struct Page {
        var lines: [String]                       // without "\n". A "\r" stays at the end of its line
        init(_ text: String) { lines = text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) } }
        var text: String { lines.joined(separator: "\n") }
        var end: String { lines.count > 1 && lines[0].utf8.last == 13 ? "\r" : "" }
    }
    private static func plain(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func isBlank(_ s: String) -> Bool { plain(s).isEmpty }
    /// "- " or "3. " before the words, kept when the words are replaced.
    private static func marker(_ s: String) -> Substring { s.prefixMatch(of: #/\s*([-*+]|\d+[.)])\s+/#)?.output.0 ?? "" }

    package static func find(_ line: String, in text: String) -> Found {
        let p = Page(text)
        // An older wording is replaced or taken out, also when it starts with today's line or stands beside it.
        if oldIndex(line, in: p) == nil, let i = p.lines.firstIndex(where: { $0.contains(line) }) { return isAstray(i, in: p) ? .misplaced : .exact }
        return oldIndex(line, in: p) != nil ? .old : CommandName.has(text, " show") ? .own : .none
    }
    /// Adds the line, or puts right an older wording or a line that landed in the file's last section.
    package static func adding(_ line: String, to text: String) -> String {
        switch find(line, in: text) {
        case .exact, .own: return text
        case .none: return placed(line, in: text)
        case .misplaced: return placed(line, in: removing(line, from: text))
        case .old:
            var p = Page(text); let i = oldIndex(line, in: p)!, old = oldWords(p.lines[i])
            if p.lines.indices.contains(where: { $0 != i && p.lines[$0].contains(line) }) { return removing(old, from: text) }   // today's line is there too: once is enough
            if isAstray(i, in: p) { return placed(line, in: removing(old, from: text)) }
            p.lines[i] = p.lines[i].replacingOccurrences(of: old, with: line); return p.text
        }
    }
    /// Takes out only our words. A line with anything else on it keeps the rest.
    package static func removing(_ line: String, from text: String) -> String {
        var p = Page(text)
        while let i = p.lines.firstIndex(where: { $0.contains(line) }) {
            let rest = p.lines[i].replacingOccurrences(of: line, with: "")
            guard isBlank(rest) || rest.wholeMatch(of: #/\s*([-*+]|\d+[.)])\s*/#) != nil else { p.lines[i] = rest; continue }
            p.lines.remove(at: i)
            if i > 0, i < p.lines.count, isBlank(p.lines[i - 1]), isBlank(p.lines[i]) { p.lines.remove(at: i) }
        }
        return p.text
    }

    /// An earlier wording of ours, word for word. A line that only sounds like it is the owner's own: one "never" turns it round.
    private static func oldIndex(_ line: String, in p: Page) -> Int? {
        p.lines.firstIndex { l in
            if l.contains(line) { return earlier.contains { $0.count > line.count && l.contains($0) } }       // today's own words, unless it is an older line that starts with them
            return earlier.contains(where: l.contains)
        }
    }
    /// Only our part of the line, the longest wording first.
    private static func oldWords(_ l: String) -> String { earlier.first(where: l.contains) ?? l }
    package static func older(_ line: String, in text: String) -> String? { let p = Page(text); return oldIndex(line, in: p).map { oldWords(p.lines[$0]) } }
    /// The last line of a file that has sections: the first version put it there, where it reads as part of that section.
    private static func isAstray(_ i: Int, in p: Page) -> Bool { i >= opening(p).end && p.lines[(i + 1)...].allSatisfy(isBlank) }

    private static func placed(_ line: String, in text: String) -> String {
        guard !isBlank(text) else { return line + "\n" }
        var p = Page(text); let (start, end) = opening(p), r = p.end
        guard let last = p.lines[start..<end].lastIndex(where: { !isBlank($0) }) else {   // the first section starts at once
            p.lines.insert(contentsOf: [line + r, r], at: start); return p.text
        }
        let blank = needsGap(plain(p.lines[last])) ? [r] : []
        if last == p.lines.count - 1 { p.lines[last] += r; p.lines += blank + [line + r, ""]; return p.text }
        let gap = isBlank(p.lines[last + 1]) ? [] : [r]
        p.lines.insert(contentsOf: blank + [line + r] + gap, at: last + 1); return p.text
    }
    /// Text right under one of these would become part of it.
    private static func needsGap(_ s: String) -> Bool { ["#", ">", "|", "@", "```", "~~~", "---", "<"].contains { s.hasPrefix($0) } || !marker(s + " ").isEmpty }
    /// The lines before the first section. A title at the very top does not start a section.
    private static func opening(_ p: Page) -> (start: Int, end: Int) {
        var start = 0, fence: String?, isTop = true
        if plain(p.lines[0]) == "---", let close = p.lines.dropFirst().firstIndex(where: { plain($0) == "---" }) { start = close + 1 }
        for i in start..<p.lines.count {
            let s = plain(p.lines[i])
            if let f = fence { if s.hasPrefix(f) { fence = nil }; continue }
            if s.hasPrefix("```") || s.hasPrefix("~~~") { fence = String(s.prefix(3)); isTop = false; continue }
            if s.firstMatch(of: #/^#{1,6}(\s|$)/#) != nil {
                if isTop, s.hasPrefix("# ") { isTop = false; continue }
                return (start, i)
            }
            if !s.isEmpty, !s.hasPrefix("@") { isTop = false }
        }
        return (start, p.lines.count)
    }
}
