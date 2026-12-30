import Foundation
import HelperCore

extension HistoryEngine: RunWording {
    public func runWords(_ run: String) async throws -> RunWords {
        try await prepare()
        return try await context.db.reading { d in
            // One whose words are not kept is still the first or the last, and then nothing is said: another one would pass for it.
            func text(_ d: isolated Database, _ kind: String, _ order: String) throws -> String? {
                try d.run("SELECT substr(f.body,1,6000) t FROM history_messages m LEFT JOIN history_fts f ON f.rowid=m.seq WHERE m.run=? AND m.kind=? ORDER BY m.at \(order),m.seq \(order) LIMIT 1", [.text(run), .text(kind)]).first?["t"]?.string.flatMap(Self.plain)
            }
            return RunWords(first: try text(d, "prompt", "ASC"), last: try text(d, "answer", "DESC"))
        }
    }
    /// One paragraph without the marks of a list, a heading or code. nil when it could hold a secret: the whole of what was read is looked at, also what is cut.
    static func plain(_ s: String) -> String? {
        guard Clean.allowed(s) else { return nil }
        let lines = s.split(whereSeparator: \.isNewline).map { l in l.drop { $0 == "#" || $0 == ">" || $0.isWhitespace }.replacing("**", with: "").replacing("`", with: "") }.filter { $0.contains { $0.isLetter || $0.isNumber } }
        let t = Text.safe(lines.joined(separator: " "), max: RunWords.most); return t.isEmpty ? nil : t
    }
}
