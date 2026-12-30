import Foundation
import HelperCore
import os

/// The words of the app. Each language is one file in Languages, a String Catalog named after it, and nothing else: the build finds it by its name.
/// macOS chooses the language, for the Mac or for this app alone, so the app has no setting of its own.
public struct Language: Sendable {
    public let code: String
    /// Numbers, dates and lists. In the app this is the person's own region, clock and calendar.
    public let locale: Locale
    private let tables: [Table]                     // this language, then the nearest ones, then English
    private struct Table: @unchecked Sendable { var code: String, bundle: Bundle }
    /// A page says hundreds of texts at every reading, nearly all of them only words with other words put in. Those are taken apart once and kept, so they need neither the bundle nor `String(format:)` again.
    private enum Ready { case whole(String), parts([Part]), other }
    private enum Part { case words(String), value(Int) }
    private let ready = OSAllocatedUnfairLock(initialState: [String: Ready]())

    public static let english = "en-GB"
    public static let current = Language(chosen)
    /// The app has the languages in its own bundle, where macOS looks for them. A plain Swift build has them beside it, and is in English unless told otherwise.
    static let home: Bundle = Bundle.main.url(forResource: english, withExtension: "lproj").map { _ in .main } ?? .module
    static let chosen: String = home == .main ? home.preferredLocalizations.first ?? english : ProcessInfo.processInfo.environment["AGENTHELPER_LANGUAGE"] ?? english
    static var all: [String] { home.localizations.filter { $0 != "Base" }.sorted() }

    public init(_ code: String, in home: Bundle? = nil, locale: Locale? = nil) {
        let home = home ?? Self.home
        self.code = code; isRightToLeft = Locale.Language(identifier: code).characterDirection == .rightToLeft; self.locale = locale ?? (home == .main ? .current : Locale(identifier: code))
        tables = Self.nearest(code).compactMap { c in (home.url(forResource: c, withExtension: "lproj") ?? Self.home.url(forResource: c, withExtension: "lproj")).flatMap(Bundle.init(url:)).map { Table(code: c, bundle: $0) } }
    }
    /// zh-Hant-HK, zh-Hant, zh, en-GB: a text that one has not got comes from the next.
    static func nearest(_ code: String) -> [String] {
        guard code != english else { return [english] }
        var out = [code], c = code
        while let i = c.lastIndex(of: "-") { c = String(c[..<i]); out.append(c) }
        return out.contains(english) ? out : out + [english]
    }
    let isRightToLeft: Bool

    /// nil: no language has it.
    public func text(_ key: String, _ values: [any Sayable]) -> String? {
        let form: Ready
        if let r = ready.withLock({ $0[key] }) { form = r } else {
            form = tables.lazy.map { $0.bundle.localizedString(forKey: key, value: "\u{0}", table: $0.code) }.first { $0 != "\u{0}" && $0 != key }.map(Self.apart) ?? .other
            ready.withLock { $0[key] = form }
        }
        switch form {
        case .whole(let s): return s
        case .parts(let all) where !values.isEmpty && all.allSatisfy({ if case .value(let n) = $0 { n < values.count } else { true } }):
            var out = ""
            for p in all { switch p { case .words(let w): out += w; case .value(let n): let v = values[n]; if isRightToLeft, v is String || v is Substring { out += "\u{2068}\(v)\u{2069}" } else { out += "\(v)" } } }
            return out
        default: return formatted(key, values)
        }
    }
    /// Only words, or words with values that are put in as they are. Anything with a number, a plural or a mark of its own is for `formatted`.
    private static func apart(_ s: String) -> Ready {
        guard s.utf8.contains(0x25) else { return .whole(s) }
        var out: [Part] = [], words = "", rest = Substring(s)
        while let c = rest.first {
            guard c == "%" else { words.append(c); rest.removeFirst(); continue }
            guard let end = rest.firstIndex(of: "@"), let n = Int(rest[rest.index(after: rest.startIndex)..<end].dropLast()), n >= 1, rest[rest.index(before: end)] == "$" else { return .other }
            if !words.isEmpty { out.append(.words(words)); words = "" }; out.append(.value(n - 1)); rest = rest[rest.index(after: end)...]
        }
        if !words.isEmpty { out.append(.words(words)) }; return .parts(out)
    }
    /// The long way, which knows plurals and digits.
    func formatted(_ key: String, _ values: [any Sayable]) -> String? {
        for t in tables {
            let s = t.bundle.localizedString(forKey: key, value: "\u{0}", table: t.code)
            guard s != "\u{0}", s != key else { continue }
            guard !values.isEmpty else { return s }
            guard let ready = arguments(s, values) else { continue }
            return String(format: s, locale: locale, arguments: ready)
        }
        return nil
    }
    /// Each value as the text asks for it. A mistake in a language file must never stop the app: a text that cannot be filled in is not used.
    private func arguments(_ s: String, _ values: [any Sayable]) -> [CVarArg]? {
        var asked: [Int: Character] = [:], hidden = false; let u = Array(s.utf8); var i = 0
        while i < u.count {
            guard u[i] == 0x25 else { i += 1; continue }                                  // %
            if i + 1 < u.count, u[i + 1] == 0x25 { i += 2; continue }                     // %%
            if i + 1 < u.count, u[i + 1] == 0x23 { asked[1] = "d"; hidden = true; i += 2; while i < u.count, u[i] != 0x40 { i += 1 }; i += 1; while i < u.count, u[i] != 0x40 { i += 1 }; i += 1; continue }      // %#@value@: the plural's own forms are in the table
            var j = i + 1, n = 0
            while j < u.count, u[j] >= 0x30, u[j] <= 0x39 { n = n * 10 + Int(u[j] - 0x30); j += 1 }
            guard n >= 1, n <= values.count, j + 1 < u.count, u[j] == 0x24 else { return nil }      // $
            asked[n] = u[j + 1] == 0x40 ? "@" : "d"; i = j + 1                            // %1$@, or %1$lld and %1$#@plural@
        }
        var out: [CVarArg] = []
        for (k, v) in values.enumerated() {
            switch (asked[k + 1] ?? "?", v) {
            case ("d", let n as Int): out.append(n)
            case ("d", let n as Int32): out.append(Int(n))
            case ("d", let n as Int64): out.append(Int(n))
            case ("d", _): return nil
            // A name in Latin letters must not turn the sentence around it, nor the other way.
            case (_, let t) where t is String || t is Substring: out.append((isRightToLeft ? "\u{2068}\(t)\u{2069}" : "\(t)") as NSString)
            case ("?", let n as Int) where hidden: out.append(n)
            case ("?", let n as Int64) where hidden: out.append(Int(n))
            default: out.append("\(v)" as NSString)
            }
        }
        return out
    }
}

/// What can stand in a sentence. A number is passed as a number, so the language can choose its plural and its digits.
public protocol Sayable: Sendable {}
extension String: Sayable {}
extension Substring: Sayable {}
extension Int: Sayable {}
extension Int32: Sayable {}
extension Int64: Sayable {}

/// One text, whole, with its values. The key is where it lives in the code: "Panel.helperDown".
public func say(_ key: String, _ values: any Sayable...) -> String { Language.current.text(key, values) ?? key }

/// How whole texts stand beside each other. Only the marks, never the words: Chinese and Japanese have a full stop with its own room and a wide colon.
enum Beside {
    static func isWide(_ l: Language = .current) -> Bool { let c = l.code.prefix(2); return c == "zh" || c == "ja" }
    /// Sentences one after another.
    static func sentences(_ all: [String?]) -> String {
        all.compactMap(\.self).filter { !$0.isEmpty }.reduce(into: "") { t, s in if let end = t.last, !"。！？".contains(end) { t += " " }; t += s }
    }
    /// What it is and what is true of it: Pro: 412 chats.
    static func label(_ name: String, _ value: String, in language: Language = .current) -> String { name + (isWide(language) ? "：" : ": ") + value }
    /// After a text that already ends with its colon.
    static func after(_ name: String, _ value: String) -> String { name.hasSuffix("：") ? name + value : name + " " + value }
    /// macOS writes 1小时12分钟, 1時間 51分 and 12 分前. The app's own texts have a space beside a number in Chinese and none in Japanese, so its lengths of time do too.
    static func length(_ s: String, in language: Language = .current) -> String {
        switch language.code.prefix(2) {
        case "zh": s.replacing(#/([0-9])([\u{4E00}-\u{9FFF}])/#) { "\($0.1) \($0.2)" }.replacing(#/([\u{4E00}-\u{9FFF}])([0-9])/#) { "\($0.1) \($0.2)" }
        case "ja": s.replacing(" ", with: "")
        default: s
        }
    }
    /// macOS joins names as mini和Air. A name in Latin letters has a space beside it everywhere else in the app.
    static func names(_ s: String, in language: Language = .current) -> String { language.code.hasPrefix("zh") ? s.replacing(#/([A-Za-z0-9])和([A-Za-z0-9])/#) { "\($0.1) 和 \($0.2)" } : s }
}
