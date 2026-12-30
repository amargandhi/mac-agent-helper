import Foundation

/// Takes a few named values out of a settings file and passes over everything else as it goes, so logins and server settings are never decoded, kept or compared.
enum Picker {
    struct Found: Sendable, Equatable { var path: [String], value: String, line: Int }
    struct Broken: Error {}
    indirect enum Want: Sendable { case text, inside([String: Want]) }      // "*" is any name

    // MARK: JSON
    static func json(_ d: [UInt8], _ want: [String: Want]) throws -> [Found] {
        var w = JSON(b: d); try w.value(.inside(want), [], 0); w.space(); guard w.i == d.count else { throw Broken() }
        return w.out
    }
    private struct JSON {
        let b: [UInt8]; var i = 0, line = 1, out: [Found] = []
        init(b: [UInt8]) { self.b = b; if b.starts(with: [0xEF, 0xBB, 0xBF]) { i = 3 } }
        mutating func space() { while i < b.count, [32, 9, 10, 13].contains(b[i]) { if b[i] == 10 { line += 1 }; i += 1 } }
        /// The text between the quotes, or nil when it was not wanted or has an escape in it, which no name or model here has.
        mutating func text(_ keep: Bool) throws -> String? {
            guard i < b.count, b[i] == 34 else { throw Broken() }; i += 1; let start = i; var plain = true
            while i < b.count, b[i] != 34 { if b[i] < 32 { throw Broken() }; if b[i] == 92 { plain = false; i += 1 }; i += 1 }
            guard i < b.count else { throw Broken() }; defer { i += 1 }
            return keep && plain && i - start <= 200 ? String(decoding: b[start..<i], as: UTF8.self) : nil
        }
        mutating func value(_ want: Want?, _ path: [String], _ deep: Int) throws {
            guard deep < 200 else { throw Broken() }; space(); guard i < b.count else { throw Broken() }
            switch b[i] {
            case 34:
                let at = line, keep = if case .text? = want { true } else { false }
                if let t = try text(keep) { out.removeAll { $0.path == path }; out.append(Found(path: path, value: t, line: at)) }
            case 123:
                i += 1; space(); if i < b.count, b[i] == 125 { i += 1; return }
                let inside: [String: Want]? = if case .inside(let w)? = want { w } else { nil }
                while true {
                    space(); let key = try text(inside != nil); space(); guard i < b.count, b[i] == 58 else { throw Broken() }; i += 1
                    try value(key.flatMap { inside?[$0] ?? inside?["*"] }, path + [key ?? ""], deep + 1); space()
                    guard i < b.count else { throw Broken() }; if b[i] == 44 { i += 1; continue }; guard b[i] == 125 else { throw Broken() }; i += 1; return
                }
            case 91:
                i += 1; space(); if i < b.count, b[i] == 93 { i += 1; return }
                while true { try value(nil, path, deep + 1); space(); guard i < b.count else { throw Broken() }; if b[i] == 44 { i += 1; continue }; guard b[i] == 93 else { throw Broken() }; i += 1; return }
            default:
                let start = i; while i < b.count, ![44, 93, 125, 32, 9, 10, 13].contains(b[i]) { i += 1 }
                let word = b[start..<i]; guard word.elementsEqual("true".utf8) || word.elementsEqual("false".utf8) || word.elementsEqual("null".utf8) || !word.isEmpty && word.allSatisfy({ (48...57).contains($0) || "+-.eE".utf8.contains($0) }) else { throw Broken() }
            }
        }
    }

    // MARK: TOML
    /// Text values of these keys, only from tables that `tables` lets in. Both kinds of long string are passed over as one value, so an example inside one is never a setting.
    static func toml(_ d: [UInt8], _ keys: Set<String>, tables: ([String]) -> Bool) throws -> [Found] {
        var w = TOML(b: d); var out: [Found] = [], table: [String] = []
        while w.next() {
            if w.b[w.i] == 91 {
                w.i += 1; let many = w.i < w.b.count && w.b[w.i] == 91; if many { w.i += 1 }
                table = try w.name(); try w.take(93); if many { try w.take(93) }; try w.end(); continue
            }
            let at = w.line, name = try w.name(); try w.take(61); let path = table + name
            let v = try w.value(name.last.map(keys.contains) == true && tables(Array(path.dropLast()))); try w.end()
            if let v { out.append(Found(path: path, value: v, line: at)) }
        }
        return out
    }
    private struct TOML {
        let b: [UInt8]; var i = 0, line = 1
        init(b: [UInt8]) { self.b = b; if b.starts(with: [0xEF, 0xBB, 0xBF]) { i = 3 } }
        mutating func space(_ lines: Bool = false) {
            while i < b.count {
                if b[i] == 35 { while i < b.count, b[i] != 10 { i += 1 }; continue }
                if b[i] == 32 || b[i] == 9 || b[i] == 13 { i += 1 } else if lines, b[i] == 10 { line += 1; i += 1 } else { return }
            }
        }
        mutating func next() -> Bool { space(true); return i < b.count }
        mutating func take(_ c: UInt8) throws { space(); guard i < b.count, b[i] == c else { throw Broken() }; i += 1 }
        mutating func end() throws { space(); guard i == b.count || b[i] == 10 else { throw Broken() } }
        mutating func name() throws -> [String] {
            var o: [String] = []
            while true {
                space(); guard i < b.count else { throw Broken() }
                if b[i] == 34 || b[i] == 39 { o.append(try string(true) ?? "") } else {
                    let s = i; while i < b.count, (48...57).contains(b[i]) || (65...90).contains(b[i]) || (97...122).contains(b[i]) || b[i] == 95 || b[i] == 45 { i += 1 }
                    guard i > s else { throw Broken() }; o.append(String(decoding: b[s..<i], as: UTF8.self))
                }
                space(); if i < b.count, b[i] == 46 { i += 1; continue }; return o
            }
        }
        /// Any of the four kinds of string. Only a short one on one line, with no escape in it, is ever handed back.
        mutating func string(_ keep: Bool) throws -> String? {
            let q = b[i], long = i + 2 < b.count && b[i + 1] == q && b[i + 2] == q; i += long ? 3 : 1; let s = i; var plain = true
            while i < b.count {
                if q == 34, b[i] == 92 { plain = false; if i + 1 < b.count, b[i + 1] == 10 { line += 1 }; i += 2; continue }
                if b[i] == 10 { guard long else { throw Broken() }; line += 1 }
                if b[i] == q {
                    if !long { defer { i += 1 }; return keep && plain && i - s <= 200 ? String(decoding: b[s..<i], as: UTF8.self) : nil }
                    var n = 0; while i + n < b.count, b[i + n] == q { n += 1 }; i += n; if n >= 3 { return nil }; continue      // up to two quotes may stand before the closing three
                }
                i += 1
            }
            throw Broken()
        }
        mutating func value(_ keep: Bool, _ deep: Int = 0) throws -> String? {
            guard deep < 100 else { throw Broken() }; space(deep > 0); guard i < b.count else { throw Broken() }
            switch b[i] {
            case 34, 39: return try string(keep)
            case 91:
                i += 1; while true { space(true); guard i < b.count else { throw Broken() }; if b[i] == 93 { i += 1; return nil }; if b[i] == 44 { i += 1; continue }; _ = try value(false, deep + 1) }
            case 123:
                i += 1; while true { space(true); guard i < b.count else { throw Broken() }; if b[i] == 125 { i += 1; return nil }; if b[i] == 44 { i += 1; continue }; _ = try name(); try take(61); _ = try value(false, deep + 1) }
            default:
                let s = i; while i < b.count, ![44, 93, 125, 10, 35].contains(b[i]) { i += 1 }; guard i > s else { throw Broken() }; return nil
            }
        }
    }
}
