import Foundation
import HelperCore
@testable import HistoryKit

/// `Clean.masked` as it stood at 30eda116, with the byte checks that decide whether to mask. It judges the faster one: never mend or speed up this file.
enum FrozenClean {
    /// What stands where something was left out, as in the saved copies.
    static let mark = "[removed]"
    /// The text without anything that could be a login or a key, for the index. Everything else stays, so a message is found by its other words.
    /// `allowed` says no to a whole text, for names and paths. Both know every form that the other does.
    static func masked(_ s: String) -> String {
        var s = s; let look = s.withUTF8 { FrozenScan($0).look() }
        guard look.hidden else { return look.holds ? FrozenMask.hide(s) : s }
        // Characters that nobody sees could split a key in two. Where there is none, they stay: some languages need them.
        // A key may begin right after one, against a word, so it is also looked for from there.
        var seen = String.UnicodeScalarView(), cuts: [Int] = [], at = 0
        for c in s.unicodeScalars { if FrozenMask.isHidden(c) { if cuts.last != at { cuts.append(at) } } else { seen.append(c); at += c.value > 0xFFFF ? 2 : 1 } }
        let plain = String(seen), out = FrozenMask.hide(plain, cuts: cuts)
        return out == plain ? s.replacingOccurrences(of: "\0", with: " ") : out
    }
}

struct FrozenScan {
    let b: UnsafeBufferPointer<UInt8>
    init(_ bytes: UnsafeBufferPointer<UInt8>) { b = bytes }
    @inline(__always) func lower(_ c: UInt8) -> UInt8 { (65...90).contains(c) ? c + 32 : c }
    @inline(__always) func letter(_ c: UInt8) -> Bool { (97...122).contains(c | 32) }
    @inline(__always) func word(_ c: UInt8) -> Bool { letter(c) || (48...57).contains(c) }
    func space(_ c: UInt8) -> Bool { c >= 128 || (9...13).contains(c) || (28...32).contains(c) }
    func gap(_ c: UInt8) -> Bool { c == 32 || c == 9 || c == 10 || c == 12 || c == 13 }
    @inline(__always) func ends(_ i: Int, _ s: StaticString, boundary: Bool = false) -> Bool {
        let start = i - s.utf8CodeUnitCount
        guard start >= 0, !boundary || start == 0 || !word(b[start - 1]) else { return false }
        var j = s.utf8CodeUnitCount
        while j > 0 { j -= 1; if lower(b[start + j]) != s.utf8Start[j] { return false } }
        return true
    }

    // Bits 0 and 1 extend the two runs. Bit 2 marks a possible literal, separator or fold.
    static let table: [UInt8] = (0...255).map { n in
        let c = UInt8(n), l = c | 32
        var flags: UInt8 = 0
        if (48...57).contains(c) || (97...102).contains(l) { flags = 3 }
        else if (103...122).contains(l) || c == 43 { flags = 1 }
        switch c {
        case 0, 9...13, 28...32, 45, 46, 58, 61, 64, 65, 95, 97, 192...255: flags |= 4
        default: break
        }
        return flags
    }

    func mayHold() -> Bool {
        Self.table.withUnsafeBufferPointer { t in
            var run = 0, hex = 0, scheme = -2201
            for i in b.indices {
                let c = b[i], flags = t[Int(c)]
                run = flags & 1 == 0 ? 0 : run + 1
                hex = flags & 2 == 0 ? 0 : hex + 1
                if run >= 40 || hex >= 32 { return true }
                if flags & 4 == 0 { continue }
                switch c {
                case 0: return true
                case 45, 46, 65, 95, 97:
                    if key(i, lower(c)) || c == 46 && jwt(i) { return true }
                case 58, 61:
                    if c == 58 && i + 2 < b.count && b[i + 1] == 47 && b[i + 2] == 47 { scheme = i }
                    if assignment(i) { return true }
                case 64:
                    if i - scheme <= 2200 || email(i) { return true }
                default:
                    if c >= 128 {
                        switch c {
                        case 0xc5: if b[i + 1] == 0xbf { return true }
                        case 0xc3: if b[i + 1] == 0x9f && double(i, 2) { return true }
                        case 0xe2: if b[i + 1] == 0x84 && b[i + 2] == 0xaa { return true }
                        case 0xe1: if b[i + 1] == 0xba && b[i + 2] == 0x9e && double(i, 3) { return true }
                        case 0xef: if b[i + 1] == 0xac && (0x80...0x86).contains(b[i + 2]) { return true }
                        default: break
                        }
                    }
                    if separated(i) { return true }
                }
            }
            return false
        }
    }

    /// A German ß stands for two s. They are only in "password" and its like, in "access" and in front of "ssh-": in any other word it hides nothing.
    func double(_ i: Int, _ n: Int) -> Bool {
        ends(i, "pa") || ends(i, "acce") || i + n + 1 < b.count && lower(b[i + n]) == 104 && b[i + n + 1] == 45
    }

    func payload(_ start: Int, _ n: Int) -> Bool {
        for j in start..<(start + n) {
            if j >= b.count { return false }
            let c = b[j]
            if c >= 128 { return true }
            if !word(c) && c != 95 && c != 46 && c != 47 && c != 43 && c != 61 && c != 45 { return false }
        }
        return true
    }

    func key(_ i: Int, _ c: UInt8) -> Bool {
        func prefix(_ s: StaticString) -> Bool { ends(i + 1, s, boundary: true) }
        guard i + 1 < b.count else { return false }
        switch c {
        case 45:
            guard prefix("sk-") || prefix("xoxb-") || prefix("xoxa-") || prefix("xoxp-") || prefix("xoxr-") ||
                prefix("xoxs-") || prefix("glpat-") || prefix("xai-") || prefix("pypi-") else { return false }
        case 95:
            guard prefix("ghp_") || prefix("gho_") || prefix("ghu_") || prefix("ghs_") || prefix("ghr_") ||
                prefix("github_pat_") || prefix("rk_live_") || prefix("sk_live_") || prefix("sk_test_") ||
                prefix("pk_live_") || prefix("whsec_") || prefix("gsk_") || prefix("pat_v1_") ||
                prefix("github_oauth_") || prefix("hf_") || prefix("npm_") else { return false }
        case 46: guard prefix("ya29.") else { return false }
        default: guard prefix("aiza") || prefix("akia") || prefix("asia") else { return false }
        }
        return payload(i + 1, 8)
    }

    func assignment(_ i: Int) -> Bool {
        var j = i + 1
        while j < b.count && gap(b[j]) { j += 1; if j > i + 17 { return false } }
        guard j < b.count else { return false }
        j = i
        var spaces = 0
        while j > 0 && space(b[j - 1]) {
            j -= 1
            if b[j] & 0xc0 != 0x80 { spaces += 1; if spaces > 16 { return false } }
        }
        if j > 0 && (b[j - 1] == 34 || b[j - 1] == 39) { j -= 1 }
        if ends(j, "key") {
            j -= 3
            if j > 0 && (b[j - 1] == 95 || b[j - 1] == 32 || b[j - 1] == 45) { j -= 1 }
            return ends(j, "api") || ends(j, "private") || ends(j, "public") || ends(j, "access") ||
                ends(j, "secret") || ends(j, "client")
        }
        return ends(j, "password") || ends(j, "passwd") || ends(j, "passphrase") || ends(j, "secret") ||
            ends(j, "authorization") || ends(j, "credential") || ends(j, "credentials") ||
            ends(j, "cookie") || ends(j, "token") || ends(j, "login")
    }

    func separated(_ i: Int) -> Bool {
        guard i > 0 else { return false }
        let last = lower(b[i - 1])
        if last == 110 && b[i] == 32 && ends(i, "-----begin") { return true }
        let auth: Bool
        switch last {
        case 97: auth = ends(i, "ssh-rsa")
        case 57: auth = ends(i, "ssh-ed25519")
        case 114: auth = ends(i, "bearer")
        case 99: auth = ends(i, "basic")
        default: auth = false
        }
        if !auth {
            switch last {
            case 100: guard ends(i, "password") else { return false }
            case 101: guard ends(i, "passphrase") else { return false }
            case 116: guard ends(i, "secret") else { return false }
            case 110: guard ends(i, "token") else { return false }
            case 121: guard ends(i, "api key") || ends(i, "--api-key") else { return false }
            default: return false
            }
        }
        var j = i + 1
        while j < b.count && gap(b[j]) { j += 1 }
        if j < b.count && space(b[j]) { return true }  // could be separator or payload
        if auth { return payload(j, 6) }
        if j + 2 < b.count && ends(j + 2, "is") && space(b[j + 2]) {
            if !gap(b[j + 2]) { return true }
            j += 3
            while j < b.count && gap(b[j]) { j += 1 }
            if j < b.count && space(b[j]) { return true }
        }
        guard j + 8 <= b.count else { return false }
        for k in j..<(j + 8) where gap(b[k]) { return false }
        return true
    }

    func jwt(_ i: Int) -> Bool {
        var j = i
        while j > 0 {
            let c = b[j - 1]
            if !word(c) && c != 95 && c != 45 { break }
            j -= 1
            if i - j >= 8 && lower(c) == 101 && ends(j + 3, "eyj") { return true }
        }
        return false
    }

    func email(_ i: Int) -> Bool {
        guard i > 0, i + 1 < b.count else { return false }
        let c = b[i - 1]
        guard word(c) || c >= 128 || c == 46 || c == 95 || c == 37 || c == 43 || c == 45 else { return false }
        for j in (i + 1)..<b.count {
            let d = b[j]
            if d >= 128 { return true }
            if d == 46 && j > i + 1 && j + 2 < b.count && letter(b[j + 1]) && letter(b[j + 2]) { return true }
            if !word(d) && d != 46 && d != 45 { break }
        }
        return false
    }

    // MARK: Masking

    /// Could `Mask` find anything? It may say yes for nothing, never no wrongly.
    func look() -> (holds: Bool, hidden: Bool) {
        var holds = mayHold(), hidden = false, run = 0
        for i in b.indices {
            let c = b[i]
            switch c {
            case 0: hidden = true
            case 0xC2: if i + 1 < b.count, b[i + 1] == 0xAD { hidden = true }
            case 0xE2: if i + 2 < b.count, b[i + 1] == 0x80 && (0x8B...0x8F).contains(b[i + 2]) || b[i + 1] == 0x81 && (0xA0...0xA4).contains(b[i + 2]) { hidden = true }
            case 0xEF: if i + 2 < b.count, b[i + 1] == 0xBB && b[i + 2] == 0xBF { hidden = true }
            default: break
            }
            if holds { if hidden { return (true, true) }; continue }
            if word(c) || c == 43 { run += 1; if run >= 32 { holds = true }; if lower(c) == 106, ends(i + 1, "eyj") { holds = true }; continue }
            run = 0
            switch c {
            case 95: holds = ends(i + 1, "dop_v1_") || ends(i + 1, "shpat_") || ends(i + 1, "sbp_") || ends(i + 1, "lin_api_") || ends(i + 1, "op_") || ends(i + 1, "_live_") || ends(i + 1, "_test_")
            case 46: holds = ends(i + 1, "sg.")
            case 45: holds = i >= 4 && ends(i - 1, "xox") || ends(i + 1, "age-secret-key-")
            case 58, 61: holds = named(i, wide: true)
            case 9, 10, 13, 32: holds = named(i, wide: false)
            default: break
            }
        }
        return (holds, hidden)
    }
    /// One of the names that a value follows ends here. `wide`: marks and spaces may stand between.
    private func named(_ i: Int, wide: Bool) -> Bool {
        var j = i
        if wide { while j > 0, i - j < 24, !word(b[j - 1]), b[j - 1] < 128 { j -= 1 } }
        guard j > 2, letter(b[j - 1]) else { return false }
        let isName: Bool
        switch lower(b[j - 1]) {
        case 100: isName = ends(j, "password") || ends(j, "passwd") || ends(j, "pwd")
        case 101: isName = ends(j, "passphrase") || ends(j, "passcode") || ends(j, "cookie")
        case 107: isName = ends(j, "psk")
        case 108, 115: isName = ends(j, "credential") || ends(j, "credentials")
        case 110: isName = ends(j, "token") || ends(j, "authorization") || ends(j, "login")
        case 116: isName = ends(j, "secret")
        case 121: isName = ends(j, "key")
        default: isName = false
        }
        guard isName, !wide else { return isName }
        // "the password is x", "--token x"
        if ends(j, "passcode") || ends(j, "passwd") { return true }
        var a = i + 1; while a < b.count, gap(b[a]) { a += 1 }
        if a + 2 < b.count, ends(a + 2, "is") || a + 3 < b.count && ends(a + 3, "was") { return true }
        var s = j; while s > 0, letter(b[s - 1]) || b[s - 1] == 45 || b[s - 1] == 95 { s -= 1; if b[s] == 45 { return true } }
        return false
    }
}
