import Foundation
import HelperCore

/// Keeping, backing up, moving and clearing saved chats in the reader's language. The texts are Neon's and stand in Languages under `Kept.` and the key in `KeptWords`.
enum KeptSaid {
    /// One text, with its values by name: `t("clearedHeld", ["place": …, "date": …], count: 3)`. The count is the number that English has a form for one of. nil: there is no such text, or a value is missing.
    static func t(_ key: String, _ values: [String: String] = [:], count: Int? = nil, in l: Language = .current) -> String? {
        guard let line = byKey[key] else { return nil }; var out: [any Sayable] = []
        for (i, n) in line.values.enumerated() { if i == 0, line.one != nil { guard let c = count ?? values[n].flatMap({ Int($0) }) else { return nil }; out.append(c) } else { guard let v = values[n] else { return nil }; out.append(v) } }
        return l.text("Kept.\(key)", out)
    }
    /// What the helper said, line by line. A line that is none of these stays as it was sent.
    static func words(_ s: String, in l: Language = .current) -> String {
        guard !l.code.hasPrefix("en") else { return s }
        return s.components(separatedBy: "\n").map { line in let t = line.drop { $0 == " " }; return t.isEmpty ? line : line.prefix(line.count - t.count) + (one(String(t), l) ?? String(t)) }.joined(separator: "\n")
    }

    private static let byKey = Dictionary(uniqueKeysWithValues: KeptWords.all.map { ($0.key, $0) })
    private struct Form: @unchecked Sendable { var key: String, names: [String], isOne: Bool, sample: NSRegularExpression }
    /// The longest first, so that a text with more words of its own is asked before a shorter one.
    private static let forms: [Form] = KeptWords.all.flatMap { x in ([(x.text, false)] + (x.one.map { [($0, true)] } ?? [])).compactMap { form(x.key, $0.0, $0.1) } }.sorted { $0.sample.pattern.count > $1.sample.pattern.count }
    private static func form(_ key: String, _ text: String, _ isOne: Bool) -> Form? {
        var names: [String] = [], p = "^", rest = text[...]
        while let m = rest.firstMatch(of: #/\{(\w+)\}/#) { p += NSRegularExpression.escapedPattern(for: String(rest[..<m.range.lowerBound])) + "(.+?)"; names.append(String(m.1)); rest = rest[m.range.upperBound...] }
        return (try? NSRegularExpression(pattern: p + NSRegularExpression.escapedPattern(for: String(rest)) + "$")).map { Form(key: key, names: names, isOne: isOne, sample: $0) }
    }
    private static func one(_ s: String, _ l: Language) -> String? {
        guard s.utf16.count < 600 else { return nil }; let all = NSRange(s.startIndex..., in: s)
        for f in forms { if let m = f.sample.firstMatch(in: s, range: all) {
            var v: [String: String] = [:]; for (i, n) in f.names.enumerated() { if let r = Range(m.range(at: i + 1), in: s) { v[n] = value(String(s[r]), l) } }
            if let t = t(f.key, v, count: f.isOne ? 1 : nil, in: l) { return t }
        } }
        return nil
    }
    /// A day, a length of time, a name in quotes or the title of a group, as the helper writes them in English.
    private static func value(_ s: String, _ l: Language) -> String {
        if let m = s.wholeMatch(of: #/"(.*)"/#) { return PanelWords.quote(m.1 == "This Mac" ? l.text("Settings.thisMac", []) ?? String(m.1) : String(m.1)) }
        if s.wholeMatch(of: #/\d{1,2} [A-Z][a-z]{2,4} \d{4}/#) != nil, let d = day.date(from: s) { return d.formatted(Date.FormatStyle(locale: l.locale).day().month(.abbreviated).year()) }
        if let m = s.wholeMatch(of: #/([\d.]+) (s|min|h)/#), let n = Double(m.1) {
            let seconds = n * (m.2 == "h" ? 3600 : m.2 == "min" ? 60 : 1); return Beside.length(Duration.seconds(seconds).formatted(Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2).locale(l.locale)), in: l)
        }
        for k in ["recordsTokens", "recordsLimits", "recordsChats"] where byKey[k]?.text == s { return l.text("Kept.\(k)", []) ?? s }
        return s
    }
    private static let day: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.dateFormat = "d MMM yyyy"; return f }()
}
