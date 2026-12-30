import Darwin

/// Looks at 64 bytes of a chat at a time. Most of a chat is text nobody asked for, so finding out that a line does not matter is most of the work.
enum LineSigns {
    typealias Bytes = SIMD16<UInt8>
    @inline(__always) static func bytes(_ p: UnsafePointer<UInt8>) -> Bytes { UnsafeRawPointer(p).loadUnaligned(as: Bytes.self) }
    /// Eight bytes as a number, to compare them at once.
    @inline(__always) static func word(_ p: UnsafePointer<UInt8>) -> UInt64 { UInt64(littleEndian: UnsafeRawPointer(p).loadUnaligned(as: UInt64.self)) }
    @inline(__always) static func halves(_ m: SIMDMask<SIMD16<Int8>>) -> SIMD2<UInt64> { unsafeBitCast(m, to: SIMD2<UInt64>.self) }

    /// The first place of a marker: its first byte and its last but one are looked for together, and the rest only where both fit.
    static func find(_ marker: UnsafePointer<UInt8>, _ length: Int, _ p: UnsafePointer<UInt8>, _ n: Int) -> Int? {
        guard length > 2, n >= length else { return n < length ? nil : memmem(p, n, marker, length).map { UnsafeRawPointer(p).distance(to: UnsafeRawPointer($0)) } }
        let starts = n - length + 1, far = length - 2, a = Bytes(repeating: marker[0]), b = Bytes(repeating: marker[far])
        @inline(__always) func fits(_ i: Int) -> Bool { memcmp(p + i, marker, length) == 0 }
        @inline(__always) func look(_ m: SIMD2<UInt64>, _ at: Int) -> Int? {
            var x = m[0]; while x != 0 { let k = x.trailingZeroBitCount >> 3; if fits(at + k) { return at + k }; x &= ~(0xFF &<< UInt64(truncatingIfNeeded: k * 8)) }
            x = m[1]; while x != 0 { let k = x.trailingZeroBitCount >> 3; if fits(at + 8 + k) { return at + 8 + k }; x &= ~(0xFF &<< UInt64(truncatingIfNeeded: k * 8)) }
            return nil
        }
        var i = 0
        while i + 64 <= starts {
            let q = p + i, r = q + far
            let m0 = halves((bytes(q) .== a) .& (bytes(r) .== b)), m1 = halves((bytes(q + 16) .== a) .& (bytes(r + 16) .== b))
            let m2 = halves((bytes(q + 32) .== a) .& (bytes(r + 32) .== b)), m3 = halves((bytes(q + 48) .== a) .& (bytes(r + 48) .== b))
            let all = m0 | m1 | m2 | m3
            if all[0] | all[1] != 0 {
                if let k = look(m0, i) { return k }; if let k = look(m1, i + 16) { return k }
                if let k = look(m2, i + 32) { return k }; if let k = look(m3, i + 48) { return k }
            }
            i += 64
        }
        while i + 16 <= starts { if let k = look(halves((bytes(p + i) .== a) .& (bytes(p + i + far) .== b)), i) { return k }; i += 16 }
        if i < starts, starts >= 16 { return look(halves((bytes(p + starts - 16) .== a) .& (bytes(p + starts - 16 + far) .== b)), starts - 16) }
        while i < starts { if p[i] == marker[0], fits(i) { return i }; i += 1 }
        return nil
    }

    /// The first line of Claude Code at or after `from` that may matter, and its end if it is finished. One pass finds the ends of the lines
    /// and everything that makes one matter:
    /// - tokens, a sign-in, an owner: anywhere in the line. How it was sent is in its first 200 bytes, and Claude Code's own total in its first 512.
    /// - something the person wrote. What only holds what a tool gave back matters when it failed or changed a file.
    static func claude(_ p: UnsafePointer<UInt8>, from: Int, _ n: Int, waiting: [JobState.Open]? = nil, instructions: Bool = false) -> (start: Int, end: Int?)? {
        guard from < n else { return nil }
        var l = Claude(p: p, n: n, waiting: waiting, instructions: instructions, start: from)
        let quote = Bytes(repeating: 34), line = Bytes(repeating: 10), a = Bytes(repeating: 97), letters = Bytes(repeating: 21)
        /// A line break, or a quote with one of the letters a to u after it.
        @inline(__always) func look(_ q: UnsafePointer<UInt8>) -> SIMD2<UInt64> {
            let v = bytes(q); return halves((v .== line) .| ((v .== quote) .& ((bytes(q + 1) &- a) .< letters)))
        }
        var i = from
        while i + 65 <= n {
            let q = p + i, m0 = look(q), m1 = look(q + 16), m2 = look(q + 32), m3 = look(q + 48), all = m0 | m1 | m2 | m3
            if all[0] | all[1] != 0 {
                if l.each(m0, i) || l.each(m1, i + 16) || l.each(m2, i + 32) || l.each(m3, i + 48) { return l.found }
            }
            i += 64
        }
        while i < n { if p[i] == 10 || p[i] == 34, l.meet(i) { return l.found }; i += 1 }
        return l.start < n && l.isUser && (!l.isResult || l.isEdit || l.matches(n)) ? (l.start, nil) : nil
    }
    /// What the line that is being looked at has shown so far.
    private struct Claude {
        let p: UnsafePointer<UInt8>, n: Int
        let waiting: [JobState.Open]?, instructions: Bool
        var start: Int, end: Int? = nil, isUser = false, isResult = false, isEdit = false
        func matches(_ i: Int) -> Bool {
            guard let waiting else { return false }
            return waiting.contains { call in
                var id = call.id
                return id.withUTF8 { bytes in
                    guard let q = bytes.baseAddress, !bytes.isEmpty else { return false }
                    return LineSigns.find(q, bytes.count, p + start, i - start) != nil
                }
            }
        }
        var found: (start: Int, end: Int?) { (start, end) }
        @inline(__always) func at(_ t: StaticString, _ i: Int) -> Bool { UsageBytes.at(t, p, i, n) }

        /// True when the line matters whatever else is in it. `i` is a quote.
        @inline(__always) mutating func sign(_ i: Int) -> Bool {
            guard i + 8 <= n else { return at(#""usage""#, i) }
            let w = LineSigns.word(p + i)
            if w & 0x00FF_FFFF_FFFF_FFFF == 0x0022_6567_6173_7522 { return true }                                    // "usage"
            switch w {
            case 0x223A_2265_7079_7422:                                                                      // "type":"
                if !isUser, i - start + 13 <= 512, at(#""type":"user""#, i) { isUser = true }
                if instructions, i - start < 512, at(#""type":"instructions""#, i) { return true }
            case 0x7165_722D_6970_6122: return at(#""api-request""#, i) || i - start + 19 <= 200 && at(#""api-request-route""#, i)      // "api-req
            case 0x6E6F_6973_7365_7322: return at(#""session-owner""#, i) || at(#""session_context""#, i)                // "session
            case 0x746E_6564_6572_6322: return at(#""credential_org""#, i)                                              // "credent
            case 0x7473_2D74_736F_6322: return i - start + 12 <= 512 && at(#""cost-state""#, i)                           // "cost-st
            case 0x6572_5F6C_6F6F_7422: if at(#""tool_result""#, i) { isResult = true }                                   // "tool_re
            case 0x6F72_7265_5F73_6922: if at(#""is_error":true"#, i) { isEdit = true }                                   // "is_erro
            case 0x7574_6375_7274_7322: if at(#""structuredPatch""#, i) { isEdit = true }                                 // "structu
            default: break
            }
            return false
        }
        /// True: this line matters, and `found` says where it is.
        @inline(__always) mutating func meet(_ i: Int) -> Bool {
            if p[i] == 10 {
                if isUser, !isResult || isEdit || matches(i) { end = i; return true }
                start = i + 1; isUser = false; isResult = false; isEdit = false; return false
            }
            guard sign(i) else { return false }
            end = memchr(p + i, 10, n - i).map { UnsafeRawPointer(p).distance(to: UnsafeRawPointer($0)) }; return true
        }
        @inline(__always) mutating func each(_ m: SIMD2<UInt64>, _ at: Int) -> Bool {
            var x = m[0]; while x != 0 { let k = x.trailingZeroBitCount >> 3; if meet(at + k) { return true }; x &= ~(0xFF &<< UInt64(truncatingIfNeeded: k * 8)) }
            x = m[1]; while x != 0 { let k = x.trailingZeroBitCount >> 3; if meet(at + 8 + k) { return true }; x &= ~(0xFF &<< UInt64(truncatingIfNeeded: k * 8)) }
            return false
        }
    }

    /// The quote that ends a text, at or after `from`. Most quotes in what a tool gave back have one backslash before them, and none of those is looked at.
    /// Two bytes before `from` can be read, and the one just before it is no backslash.
    @inline(__always) static func quote(_ p: UnsafePointer<UInt8>, _ from: Int, _ end: Int) -> Int? {
        @inline(__always) func closes(_ at: Int) -> Bool { var back = at - 1; while back >= from, p[back] == 92 { back -= 1 }; return (at - back) & 1 == 1 }      // an even number of backslashes before it
        let quote = Bytes(repeating: 34), slash = Bytes(repeating: 92); var i = from
        while i + 16 <= end {
            let q = p + i, m = halves((bytes(q) .== quote) .& ((bytes(q - 1) .!= slash) .| (bytes(q - 2) .== slash)))
            var x = m[0]; while x != 0 { let k = x.trailingZeroBitCount >> 3; if closes(i + k) { return i + k }; x &= ~(0xFF &<< UInt64(truncatingIfNeeded: k * 8)) }
            x = m[1]; while x != 0 { let k = x.trailingZeroBitCount >> 3; if closes(i + 8 + k) { return i + 8 + k }; x &= ~(0xFF &<< UInt64(truncatingIfNeeded: k * 8)) }
            i += 16
        }
        while i < end { if p[i] == 34, closes(i) { return i }; i += 1 }
        return nil
    }
}

extension UsageBytes {
    /// Whether a marker is just here.
    @inline(__always) static func at(_ t: StaticString, _ p: UnsafePointer<UInt8>, _ i: Int, _ n: Int) -> Bool { i + t.utf8CodeUnitCount <= n && memcmp(p + i, t.utf8Start, t.utf8CodeUnitCount) == 0 }
}
