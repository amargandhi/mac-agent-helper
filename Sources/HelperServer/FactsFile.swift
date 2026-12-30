import CryptoKit
import Foundation
import HelperCore

extension Scheduler {
    /// Rewritten when something changed, and at least once a minute without, so its age can be trusted. Times and small moves of a figure are no change:
    /// they came with every beat, and the whole file went to the disk each time. True when it was written.
    /// `clean`: takes out of `f` what the file must not have. Asked only when the file is worked out, which it is not while `FactsLook` finds nothing new.
    @discardableResult static func writeFacts(_ f: FleetSnapshot, links: JSONValue? = nil, to url: URL, now: ContinuousClock.Instant = .now, wall: Date = Date(), clean: @Sendable (FleetSnapshot) -> FleetSnapshot = { $0 }) async -> Bool {
        do {
            let rawTimes = FactsLook.times(f.macs.first { $0.id == f.me })
            let pre = await FactsMark.shared.check(f, times: rawTimes, url, now, wall)
            if pre.skip { return false }
            let cleaned = clean(f)
            let cleanTimes = FactsLook.times(cleaned.macs.first { $0.id == cleaned.me })
            guard let built = try await FactsMark.shared.prepare(cleaned, times: cleanTimes, url, now, wall) else { return false }
            let tmp = url.deletingLastPathComponent().appending(path: ".facts.\(UUID().uuidString)")
            defer { _ = unlink(tmp.path) }
            try PlainFile.write(withLinks(built.data, links), to: tmp.path)
            try Task.checkCancellation()
            guard rename(tmp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            await FactsMark.shared.wrote(raw: f, fleet: cleaned, file: built.data, times: rawTimes, look: pre.look, word: built.word, url, now); return true
        } catch { FileHandle.standardError.write(Data("Could not write facts.json: \(error)\n".utf8)); return false }
    }
}

/// What a reader of facts.json would act on, apart from when it was read.
struct FactsWord: Sendable, Equatable {
    /// All of the file except its times and the figures below, and the words that are made from those figures.
    let mark: Data
    /// The figures that never stand still, in the order they are in the file.
    let figures: [Double], steps: [Double]

    /// How far one of these may be from what is in the file before a reader has to know at once. Infinite: up to a minute old is soon enough.
    /// Load, room, heat and space below the floor count through the words made from them. Measured on three Macs, these figures moved in nearly every beat.
    private static let kinds: [(key: StaticString, step: Double)] = [
        ("cpuPercent", 25), ("performanceCorePercent", 25), ("efficiencyCorePercent", .infinity), ("gpuPercent", 25), ("memoryUsedPercent", 10), ("memoryFreePercent", 10),
        ("openFilesPercent", 10), ("processesPercent", 10), ("temperatureC", 10), ("freeBytes", 1e9), ("swapUsedBytes", 1e9), ("memoryBytes", 4e9),
        ("gpuMemoryBytes", .infinity), ("memoryAvailableBytes", .infinity), ("everySeconds", .infinity), ("compressedBytes", .infinity), ("load1", .infinity), ("processes", .infinity), ("diskWaitMS", .infinity), ("diskBytesPerSecond", .infinity), ("swapBytesPerSecond", .infinity),
        ("ownerIdleSeconds", .infinity), ("quietSeconds", .infinity), ("linkMbps", .infinity), ("bytes", .infinity), ("files", .infinity), ("count", .infinity),      // how much went through the VPN or lies in a store
        ("decimal", .infinity), ("percent", .infinity),      // inside the reasons for a room answer, whose words count
    ]
    /// Left out whole: when something was read, which of an agent's programs uses most just now, and three times that are worked out anew at every look. That there is one still counts.
    private static let passing: [StaticString] = ["at", "takenAt", "permissionAt", "mostly", "earliest", "latest", "diskFullAt"]
    /// Sentences with figures in them, such as "41.2 GB free". They count without their digits.
    private static let sentences: [StaticString] = ["why", "text"]

    /// `d` comes from `Wire.encoder()`. Inside a string every quote has a backslash, so a colon after a plain quote can only follow a field's name.
    init(_ f: FleetSnapshot, _ d: Data) {
        var h = SHA256(), figures: [Double] = [], steps: [Double] = [], scratch: [UInt8] = []
        d.withUnsafeBytes { b in
            guard let p = b.baseAddress else { return }; var from = 0, i = 0
            func named(_ end: Int, _ w: StaticString) -> Bool {       // end: the closing quote of the name
                let n = w.utf8CodeUnitCount, s = end - n; return s > 0 && b[s - 1] == 34 && memcmp(p + s, w.utf8Start, n) == 0
            }
            func feed(_ start: Int, _ end: Int) {
                if start < end { h.update(bufferPointer: UnsafeRawBufferPointer(rebasing: b[start..<end])) }
            }
            while i < b.count, let hit = memchr(p + i, 58, b.count - i) {
                let c = p.distance(to: UnsafeRawPointer(hit)); i = c + 1
                guard c > 2, i < b.count, b[c - 1] == 34, b[c - 2] != 92 else { continue }
                if b[i] == 34 {
                    let isNote = named(c - 1, "note"), isSentence = Self.sentences.contains { named(c - 1, $0) }; guard isNote || isSentence || Self.passing.contains(where: { named(c - 1, $0) }) else { continue }
                    var end = i + 1; while end < b.count, b[end] != 34 { end += b[end] == 92 ? 2 : 1 }
                    // Only the note of a forecast says "40% of the time gone". The name of its limit comes next.
                    if isNote, !Self.follows(b, end + 1, ",\"windowID\":") { i = min(end + 1, b.count); continue }
                    feed(from, i)
                    let limit = min(end, b.count)
                    if isSentence || isNote {
                        scratch.removeAll(keepingCapacity: true)
                        for k in i..<limit { let byte = b[k]; if !(48...57).contains(byte), byte != 46 { scratch.append(byte) } }
                        if !scratch.isEmpty { scratch.withUnsafeBytes { h.update(bufferPointer: $0) } }
                    }
                    from = limit; i = from
                } else if b[i] == 45 || (48...57).contains(b[i]) {
                    let kind = Self.kinds.first { named(c - 1, $0.key) }; guard kind != nil || named(c - 1, "atSeconds") else { continue }
                    var end = i; while end < b.count, b[end] != 44, b[end] != 125, b[end] != 93 { end += 1 }
                    // What one agent uses jumps all the time. Whether it works has a word of its own, which the encoder's order puts just before.
                    let isAgent = c > 18 && b[c - 14] == 101 && named(c - 1, "cpuPercent")
                    if let kind, let v = Double(String(decoding: b[i..<end], as: UTF8.self)) { figures.append(v); steps.append(isAgent ? .infinity : kind.step) }
                    feed(from, i); from = end; i = end
                } else if b[i] == 91, named(c - 1, "others") {
                    // Other programs that keep a Mac awake come and go by the minute. They have no name here, so whether there are any is what counts, and that is added below.
                    var end = i, deep = 0
                    while end < b.count {
                        if b[end] == 34 { end += 1; while end < b.count, b[end] != 34 { end += b[end] == 92 ? 2 : 1 } }
                        else if b[end] == 91 { deep += 1 } else if b[end] == 93 { deep -= 1; if deep == 0 { break } }
                        end += 1
                    }
                    feed(from, i); from = min(end, b.count); i = from
                }
            }
            feed(from, b.count)
        }
        // Exactly at the floor, the start line warns but the drive is not yet below its minimum.
        for m in f.macs {
            let low: [String] = m.drives.map { d in d.knownSpare.map { $0 < 0 ? "low" : $0 == 0 ? "floor" : "ok" } ?? "unknown" }, all: [AwakeOther]? = m.awake?.report?.others
            let others = all.map { $0.isEmpty ? "none" : $0.contains { $0.display } ? "display" : "mac" } ?? "unknown"
            var tail = "\(m.host?.busyWord ?? "")/\(low.joined(separator: ","))/\(others);"
            tail.withUTF8 { h.update(bufferPointer: UnsafeRawBufferPointer($0)) }
        }
        mark = Data(h.finalize()); self.figures = figures; self.steps = steps
    }
    private static func follows(_ b: UnsafeRawBufferPointer, _ at: Int, _ w: StaticString) -> Bool { at + w.utf8CodeUnitCount <= b.count && memcmp(b.baseAddress! + at, w.utf8Start, w.utf8CodeUnitCount) == 0 }
    /// Nothing in `new` that somebody who reads this one would have to know at once.
    func covers(_ new: FactsWord) -> Bool { mark == new.mark && figures.count == new.figures.count && zip(zip(figures, new.figures), steps).allSatisfy { abs($0.0 - $0.1) < $1 } }
}

actor FactsMark {
    static let shared = FactsMark()
    private struct Entry {
        let raw: FleetSnapshot
        let fleet: FleetSnapshot
        let file: Data
        let times: [Date]
        let at: ContinuousClock.Instant
        var look: FactsLook?
        var word: FactsWord?
    }
    private var last: [URL: Entry] = [:]
    private(set) var workedOut: [URL: Int] = [:]      // how often a file was encoded to see whether it is news
    private(set) var looksBuilt: [URL: Int] = [:]     // how often FactsLook was constructed to compare a young beat
    private(set) var wordsBuilt: [URL: Int] = [:]     // how often FactsWord was constructed to compare a young beat
    private var parts: [URL: FactsParts] = [:]
    func reused(_ u: URL) -> Int { parts[u]?.reused ?? 0 }
    /// The file as `Wire.encoder()` writes it.
    func bytes(_ f: FleetSnapshot, _ u: URL) throws -> Data { var p = parts.removeValue(forKey: u) ?? FactsParts(); defer { parts[u] = p }; return try p.bytes(f) }
    /// While somebody works beats come 13 to 17 seconds apart, and a look can take a few more. What waits here waits for the next one, so a file is replaced from its 38th second, and is
    /// never a minute old. An answer counts for 70 seconds from when it was read (`CanCheck.counts`), so allow for the next beat, the look and the fraction of a second lost on the wire.
    /// A file that is due in any case is not compared at all — avoiding `FactsLook` construction completely on resting beats.
    func check(_ raw: FleetSnapshot, times: [Date], _ u: URL, _ now: ContinuousClock.Instant, _ wall: Date) -> (skip: Bool, look: FactsLook?) {
        guard var l = last[u], isYoung(l.at, l.times, times, u, now, wall) else { return (false, nil) }
        if l.look == nil { l.look = FactsLook(l.raw); looksBuilt[u, default: 0] += 1; last[u] = l }
        let new = FactsLook(raw); looksBuilt[u, default: 0] += 1
        return (l.look!.covers(new), new)
    }
    /// Encodes `f` (reusing unchanged Macs and fields) and compares `FactsWord` only when the existing file is still young.
    func prepare(_ f: FleetSnapshot, times: [Date], _ u: URL, _ now: ContinuousClock.Instant, _ wall: Date) throws -> (data: Data, word: FactsWord?)? {
        let d = try bytes(f, u)
        workedOut[u, default: 0] += 1
        guard var l = last[u], isYoung(l.at, l.times, times, u, now, wall) else { return (d, nil) }
        if d == l.file, f == l.fleet { return nil }
        if l.word == nil { l.word = FactsWord(l.fleet, l.file); wordsBuilt[u, default: 0] += 1; last[u] = l }
        let new = FactsWord(f, d); wordsBuilt[u, default: 0] += 1
        return l.word!.covers(new) ? nil : (d, new)
    }
    private func isYoung(_ at: ContinuousClock.Instant, _ had: [Date], _ has: [Date], _ u: URL, _ now: ContinuousClock.Instant, _ wall: Date) -> Bool {
        guard (.zero ..< .seconds(38)).contains(now - at), access(u.path, F_OK) == 0 else { return false }
        return zip(had, has).allSatisfy { had, has in had == has || (0..<48).contains(wall.timeIntervalSince(had)) }
    }
    /// Only once the file is in place, so a write that failed is tried again on the next beat.
    func wrote(raw: FleetSnapshot, fleet: FleetSnapshot, file: Data, times: [Date], look: FactsLook?, word: FactsWord?, _ u: URL, _ now: ContinuousClock.Instant) {
        last[u] = Entry(raw: raw, fleet: fleet, file: file, times: times, at: now, look: look, word: word)
    }
}

/// facts.json and fleet snapshots, Mac by Mac and field by field. What is as it was in the last snapshot is not written out again:
/// with three Macs the file has 55 to 120 KB, and in a quiet minute little of it is new.
struct FactsParts {
    enum Variant: Hashable { case plain, pace }
    private struct Part { var value: any Encodable; var json: Data }
    private struct MacCache { var value: MacSnapshot; var json: Data; var fields: [String: Part] }
    private struct Whole { var value: FleetSnapshot; var json: Data; var rev: String? }
    private var kept: [String: Part] = [:]
    private var macs: [String: MacCache] = [:]
    private var last: [Variant: Whole] = [:]
    private var isChecked = false, isTrusted = true
    /// Bytes of the fields that were written out for the last file, and of those that were taken from the one before.
    private(set) var written = 0, reused = 0

    /// The same bytes as `Wire.encoder().encode(f)`. The first file is also written whole. Should the two differ, every later file is as well.
    mutating func bytes(_ f: FleetSnapshot, variant: Variant = .plain) throws -> Data {
        try encoded(f, variant: variant).data
    }
    mutating func encoded(_ f: FleetSnapshot, variant: Variant = .plain) throws -> (data: Data, unchanged: Bool) {
        guard isTrusted else { return (try Wire.encoder().encode(f), false) }
        if isChecked, let w = last[variant], w.value == f { written = 0; reused = w.json.count; return (w.json, true) }
        let made = try joined(f, variant: variant)
        if isChecked, let made {
            let same = last[variant]?.json == made
            last[variant] = Whole(value: f, json: made, rev: same ? last[variant]?.rev : nil)
            return (made, same)
        }
        let whole = try Wire.encoder().encode(f); isChecked = true; isTrusted = made == whole
        if isTrusted { last[variant] = Whole(value: f, json: whole, rev: nil) }
        return (whole, false)
    }
    mutating func bytesWithRevision(_ f: FleetSnapshot, variant: Variant = .plain) throws -> (data: Data, rev: String, hashed: Bool) {
        let (data, unchanged) = try encoded(f, variant: variant)
        if isTrusted, unchanged, let rev = last[variant]?.rev { return (data, rev, false) }
        let rev = Revision.of(data)
        if isTrusted { last[variant]?.rev = rev }
        return (data, rev, true)
    }
    /// nil: something in it is not a plain struct with fields.
    private mutating func joined(_ f: FleetSnapshot, variant: Variant) throws -> Data? {
        let encoder = Wire.encoder(), old = kept, oldMacs = macs
        var next = old, nextMacs: [String: MacCache] = [:], out = Data(), new = 0, same = 0
        nextMacs.reserveCapacity(f.macs.count)
        out.reserveCapacity(max(last[variant]?.json.count ?? 0, written + reused) + 2048)
        func appendKey(_ k: String, first: Bool, to buf: inout Data) {
            buf.append(first ? 123 : 44); buf.append(34); buf.append(contentsOf: k.utf8); buf.append(34); buf.append(58)
        }
        func write(_ v: any Encodable, _ at: String, from prev: [String: Part], into dst: inout [String: Part], to buf: inout Data) throws {
            let p: Part
            if let o = prev[at], Self.isSame(o.value, v) { p = o; same += p.json.count }
            else { p = Part(value: v, json: try encoder.encode(v)); new += p.json.count }
            dst[at] = p; buf.append(p.json)
        }
        guard let all = Apart.fields(of: f) else { return nil }
        if all.isEmpty { out.append(123) }
        for (i, x) in all.sorted(by: { $0.key < $1.key }).enumerated() {
            appendKey(x.key, first: i == 0, to: &out)
            guard x.key == "macs", let list = x.value as? [MacSnapshot] else {
                let slot = variant == .pace && (x.key == "accounts" || x.key == "cases") ? "pace/" + x.key : x.key
                try write(x.value, slot, from: old, into: &next, to: &out); continue
            }
            out.append(91)
            for (n, m) in list.enumerated() {
                if n > 0 { out.append(44) }
                if let cached = oldMacs[m.id], cached.value == m {
                    nextMacs[m.id] = cached; out.append(cached.json); same += cached.json.count; continue
                }
                guard let mine = Apart.fields(of: m) else { return nil }
                let prevFields = oldMacs[m.id]?.fields ?? [:]
                var macFields: [String: Part] = [:]; macFields.reserveCapacity(mine.count)
                var macOut = Data(); macOut.reserveCapacity((oldMacs[m.id]?.json.count ?? 4096) + 512)
                if mine.isEmpty { macOut.append(123) }
                for (j, y) in mine.sorted(by: { $0.key < $1.key }).enumerated() {
                    appendKey(y.key, first: j == 0, to: &macOut)
                    try write(y.value, y.key, from: prevFields, into: &macFields, to: &macOut)
                }
                macOut.append(125)
                nextMacs[m.id] = MacCache(value: m, json: macOut, fields: macFields)
                out.append(macOut)
            }
            out.append(93)
        }
        out.append(125); kept = next; macs = nextMacs; written = new; reused = same; return out
    }
    fileprivate static func isSame(_ a: any Encodable, _ b: any Encodable) -> Bool {
        func same<T: Equatable>(_ x: T) -> Bool { (b as? T) == x }
        return (a as? any Equatable).map { same($0) } ?? false
    }
}

/// One Mac's snapshot, field by field. Reuses cached JSON bytes for unchanged fields (tools, spec, storage, accounts, etc.).
struct MacParts {
    private struct Part { var value: any Encodable; var json: Data }
    private struct Whole { var value: MacSnapshot; var json: Data; var rev: String? }
    private var kept: [String: Part] = [:]
    private var last: Whole?
    private var isChecked = false, isTrusted = true
    private(set) var written = 0, reused = 0

    mutating func bytes(_ m: MacSnapshot) throws -> Data { try encoded(m).data }
    mutating func encoded(_ m: MacSnapshot) throws -> (data: Data, unchanged: Bool) {
        guard isTrusted else { return (try Wire.encoder().encode(m), false) }
        if isChecked, let last, last.value == m { written = 0; reused = last.json.count; return (last.json, true) }
        let made = try joined(m)
        if isChecked, let made {
            let same = last?.json == made
            last = Whole(value: m, json: made, rev: same ? last?.rev : nil)
            return (made, same)
        }
        let whole = try Wire.encoder().encode(m); isChecked = true; isTrusted = made == whole
        if isTrusted { last = Whole(value: m, json: whole, rev: nil) }
        return (whole, false)
    }
    mutating func bytesWithRevision(_ m: MacSnapshot) throws -> (data: Data, rev: String, hashed: Bool) {
        let (data, unchanged) = try encoded(m)
        if isTrusted, unchanged, let rev = last?.rev { return (data, rev, false) }
        let rev = Revision.of(data)
        if isTrusted { last?.rev = rev }
        return (data, rev, true)
    }
    private mutating func joined(_ m: MacSnapshot) throws -> Data? {
        let encoder = Wire.encoder(), old = kept
        guard let mine = Apart.fields(of: m) else { return nil }
        var next: [String: Part] = [:], out = Data(), new = 0, same = 0
        next.reserveCapacity(mine.count); out.reserveCapacity(max(last?.json.count ?? 4096, written + reused) + 512)
        if mine.isEmpty { out.append(123) }
        for (j, y) in mine.sorted(by: { $0.key < $1.key }).enumerated() {
            out.append(j == 0 ? 123 : 44); out.append(34); out.append(contentsOf: y.key.utf8); out.append(34); out.append(58)
            let p: Part
            if let o = old[y.key], FactsParts.isSame(o.value, y.value) { p = o; same += p.json.count }
            else { p = Part(value: y.value, json: try encoder.encode(y.value)); new += p.json.count }
            next[y.key] = p; out.append(p.json)
        }
        out.append(125); kept = next; written = new; reused = same; return out
    }
}

/// Per-router incremental JSON encoder and revision cache for live `snapshot` RPCs (`scope: me` and `scope: fleet`, with or without `pace`).
actor SnapshotCache {
    private var meParts = MacParts()
    private var fleetParts = FactsParts()
    private(set) var meWritten = 0, meReused = 0, meRevs = 0
    private(set) var fleetWritten = 0, fleetReused = 0, fleetRevs = 0

    func me(_ m: MacSnapshot) -> Data {
        let d = (try? meParts.bytes(m)) ?? Wire.bytes(m)
        meWritten = meParts.written; meReused = meParts.reused
        return d
    }
    func meWithRevision(_ m: MacSnapshot) -> (data: Data, rev: String) {
        if let r = try? meParts.bytesWithRevision(m) {
            meWritten = meParts.written; meReused = meParts.reused
            if r.hashed { meRevs += 1 }
            return (r.data, r.rev)
        }
        let d = Wire.bytes(m); meRevs += 1; return (d, Revision.of(d))
    }
    func fleet(_ f: FleetSnapshot, pace: Bool) -> Data {
        let d = (try? fleetParts.bytes(f, variant: pace ? .pace : .plain)) ?? Wire.bytes(f)
        fleetWritten = fleetParts.written; fleetReused = fleetParts.reused
        return d
    }
    func fleetWithRevision(_ f: FleetSnapshot, pace: Bool) -> (data: Data, rev: String) {
        if let r = try? fleetParts.bytesWithRevision(f, variant: pace ? .pace : .plain) {
            fleetWritten = fleetParts.written; fleetReused = fleetParts.reused
            if r.hashed { fleetRevs += 1 }
            return (r.data, r.rev)
        }
        let d = Wire.bytes(f); fleetRevs += 1; return (d, Revision.of(d))
    }
}

/// Takes a struct apart into its fields, as the coding that Swift makes for it goes through them.
private struct Apart: Encoder {
    final class Found { var fields: [(key: String, value: any Encodable)] = [], isPlain = true }
    let found: Found, codingPath: [any CodingKey] = [], userInfo: [CodingUserInfoKey: Any] = [:]
    /// nil: it is coded in another way than field by field.
    static func fields(of v: any Encodable) -> [(key: String, value: any Encodable)]? {
        let f = Found(); do { try v.encode(to: Apart(found: f)) } catch { return nil }; return f.isPlain ? f.fields : nil
    }
    func container<K: CodingKey>(keyedBy type: K.Type) -> KeyedEncodingContainer<K> { KeyedEncodingContainer(Keyed<K>(found: found)) }
    func unkeyedContainer() -> any UnkeyedEncodingContainer { found.isPlain = false; return Other(found: found) }
    func singleValueContainer() -> any SingleValueEncodingContainer { found.isPlain = false; return Other(found: found) }

    private struct Keyed<Key: CodingKey>: KeyedEncodingContainerProtocol {
        let found: Found, codingPath: [any CodingKey] = []
        mutating func encodeNil(forKey key: Key) throws { found.isPlain = false }
        mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws { found.fields.append((key.stringValue, value)) }
        mutating func nestedContainer<N: CodingKey>(keyedBy type: N.Type, forKey key: Key) -> KeyedEncodingContainer<N> { found.isPlain = false; return KeyedEncodingContainer(Keyed<N>(found: found)) }
        mutating func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer { Apart(found: found).unkeyedContainer() }
        mutating func superEncoder() -> any Encoder { found.isPlain = false; return Apart(found: found) }
        mutating func superEncoder(forKey key: Key) -> any Encoder { superEncoder() }
    }
    private struct Other: UnkeyedEncodingContainer, SingleValueEncodingContainer {
        let found: Found, codingPath: [any CodingKey] = []; var count: Int { 0 }
        mutating func encodeNil() throws {}
        mutating func encode<T: Encodable>(_ value: T) throws {}
        mutating func nestedContainer<N: CodingKey>(keyedBy type: N.Type) -> KeyedEncodingContainer<N> { KeyedEncodingContainer(Keyed<N>(found: found)) }
        mutating func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer { self }
        mutating func superEncoder() -> any Encoder { Apart(found: found) }
    }
}
