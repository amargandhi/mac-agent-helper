import Foundation
import Testing
@testable import HelperCore

struct SameReplyTests {
    private func marked(_ d: Data) -> (mark: String, data: Data) { (SmallReply.mark(d), d) }
    private func check(_ a: String, _ b: String, _ text: String, calm: Bool = true) throws {
        let old = Data(a.utf8), new = Data(b.utf8)
        #expect(SameReply.moved(new, from: old) == text)
        let r = try #require(SameReply.apply(text, to: old)); #expect(r.data == new); #expect(r.isCalm == calm)
    }
    @Test func onlyValuesCount() throws {
        let a = #"{"a":[true,null,{"b":1}],"c":[]}"#
        try check(a, a, "")
        try check(a, #"{"a":[true,null,{"b":-2.30e+4}],"c":[]}"#, "2=-2.30e+4")
        try check("[null,1,false,3]", "[2,1,true,null]", "0=2 1=true 0=null", calm: false)
        try check("null", "0", "0=0", calm: false)
        try check(#"["before",2]"#, #"["a \"quote\" = + 0=2 🐈 \\ end",3]"#, #"0="a \"quote\" = + 0=2 🐈 \\ end" 0=3"#, calm: false)
        try check("0", #""\uD83D\uDE00\n\t\/""#, #"0="\uD83D\uDE00\n\t\/""#, calm: false)
    }
    @Test func momentsKeepTheirOwnTime() throws {
        for (a, b, n) in [("2026-12-28T20:00:00Z", "2026-12-28T20:01:00Z", 60), ("2026-01-31T23:59:59Z", "2026-02-01T00:00:00Z", 1),
                          ("2000-02-28T12:00:00Z", "2000-03-01T12:00:00Z", 172800), ("2100-02-28T12:00:00Z", "2100-03-01T12:00:00Z", 86400),
                          ("2024-02-29T23:59:30Z", "2024-03-01T00:00:30Z", 60), ("2024-12-31T23:59:45Z", "2025-01-01T00:00:15Z", 30)] {
            try check("\"\(a)\"", "\"\(b)\"", "0+\(n)"); try check("\"\(b)\"", "\"\(a)\"", "0-\(n)")
        }
        try check(#"{"at":"2026-12-28T18:00:00Z","takenAt":"2026-12-28T20:00:00Z"}"#, #"{"at":"2026-12-28T18:00:00Z","takenAt":"2026-12-28T20:01:00Z"}"#, "1+60")
        let good = #""2026-12-28T20:01:00Z""#
        for bad in ["2026-13-45T20:01:00Z", "2026-02-29T20:01:00Z", "2026-12-28T20:01:00.5Z", "2026-12-28T20:01:60Z", "2026-12-28T2a:01:00Z"] {
            try check(good, "\"\(bad)\"", "0=\"\(bad)\"", calm: false); try check("\"\(bad)\"", good, "0=" + good, calm: false)
        }
    }
    @Test func differentStructureNeedsPacking() throws {
        let old = Data(#"{"a":[1],"b":2}"#.utf8)
        for s in [#"{"a":[1],"b":2,"c":3}"#, #"{"a":[1]}"#, #"{"a":[1,2],"b":2}"#, #"{"a":[1],"c":2}"#, #"{"a":{"x":1},"b":2}"#] {
            let new = Data(s.utf8); #expect(SameReply.moved(new, from: old) == nil)
            let v = try #require(SameReply.pack(new, before: marked(old))); #expect(SmallReply.isPacked(v))
            let r = try #require(SameReply.unpack(v, before: marked(old))); #expect(r.data == new && !r.isCalm)
        }
        let first = try #require(SameReply.pack(old, before: nil)); #expect(SmallReply.isPacked(first)); #expect(SameReply.unpack(first, before: nil)?.data == old)
    }
    @Test func onlyShortChangesAreSentAsTheyStand() throws {
        let old = Wire.bytes("a")
        for n in [296, 297, 4092, 4093] {
            let new = Wire.bytes(String(repeating: "x", count: n)), text = SameReply.moved(new, from: old)
            #expect(text?.utf8.count == (n == 4093 ? nil : n + 4))
            let v = try #require(SameReply.pack(new, before: marked(old))); #expect(SameReply.isMoved(v) == (n == 296))
            #expect(SameReply.unpack(v, before: marked(old))?.data == new)
        }
    }
    @Test func madeUpPictures() throws {
        var seed: UInt64 = 0x20261228
        func pick(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1; return Int((seed >> 32) % UInt64(n)) }
        func value() -> JSONValue {
            switch pick(7) {
            case 0: return .null
            case 1: return .bool(pick(2) == 0)
            case 2: return .string("a \(pick(100)) = \" \\ 🐾\n+")
            case 3: return Wire.value(Date(timeIntervalSince1970: Double(pick(2_000_000_000))))
            default: return .number(Double(pick(1_000_000) - 500_000) / Double(pick(50) + 1))
            }
        }
        for _ in 0..<2000 {
            var a: [String: JSONValue] = [:], b: [String: JSONValue] = [:]
            for i in 0...pick(6) {
                let key = "k\"\(i):\(pick(10))", row = (0...pick(5)).map { _ in value() }
                a[key] = .array(row); b[key] = .array(row.map { pick(3) == 0 ? value() : $0 })
            }
            let old = Wire.bytes(a), new = Wire.bytes(b), text = try #require(SameReply.moved(new, from: old))
            #expect(SameReply.apply(text, to: old)?.data == new)
        }
    }
    @Test func aDamagedChangeNeverCounts() throws {
        let old = Data(#"["2026-12-28T20:00:00Z",1,false]"#.utf8), new = Data(#"["2026-12-28T20:01:00Z",23,"new text"]"#.utf8)
        let before = marked(old), v = try #require(SameReply.pack(new, before: before)), text = try #require(v["moved"]?.string)
        #expect(SameReply.unpack(v, before: nil) == nil); #expect(SameReply.unpack(.object(["moved": .string(text), "mark": "wrong"]), before: before) == nil)
        // A cut can still end on a whole number. Only the mark can tell then.
        for i in 0..<text.utf8.count {
            let cut = JSONValue.object(["moved": .string(String(text.prefix(i))), "mark": .string(SmallReply.mark(new))])
            #expect(SameReply.unpack(cut, before: before) == nil)
        }
        for s in [" ", "0", "+60", "0+", "0--1", "0-1x", "1+1", "3=1", "2=1 0=2", "00=1", "999999999999999999999999=3", "0+9223372036854775807", "0-9223372036854775808",
                  "0+319999999999", "0-319999999999", "1=", "1=01", "1=-01", "1=+1", "1=.", "1=.1", "1=1.", "1=1e", "1=0E-", "1=NaN", "1=Inf", "1=truefalse", "1=1 2", "1=1 ", "1=1  0=2",
                  "1={}", "1=[]", "1=\"unfinished", "1=\"x\\", "1=\"a\nb\"", "1=\"\u{0}\"", #"1="\q""#, #"1="\u12xx""#, #"1="\uD800""#, #"1="\uDC00""#, #"1="x":1"#, "1=" + String(repeating: "9", count: 4095)] {
            #expect(SameReply.apply(s, to: old) == nil, "\(s)")
        }
        let big = Data(("[0,\"" + String(repeating: "x", count: SmallReply.most - 6) + "\"]").utf8)
        #expect(SameReply.apply("0=10", to: big) == nil)
    }
    @Test func ordinaryFigures() {
        for s in ["999999999999999", "-999999999999999", "[-0.12345678901234567890,1]", #"{"9999999999999999":"\"1e99 1234567890123456","n":1.5}"#] { #expect(SameReply.isOrdinary(Data(s.utf8))) }
        for s in ["1000000000000000", "-1000000000000000", "1e6", "[0,-2.1E-4]", #"{"n":1000000000000000.1}"#] { #expect(!SameReply.isOrdinary(Data(s.utf8))) }
    }
    @Test func aQuietMinute() throws {
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        var m = MacSnapshot(id: "air", title: "Air", takenAt: at)
        m.agents = (0..<32).map { AgentRun(id: "run-\($0)", pid: Int32(100 + $0), tool: "codex", host: "Terminal", project: "Project \($0)", startedAt: at, cpuPercent: 2, busy: false) }
        let old = Wire.bytes(m); m.takenAt += 60; let new = Wire.bytes(m), v = try #require(SameReply.pack(new, before: marked(old)))
        #expect(old.count > 3000); #expect(SameReply.isMoved(v)); #expect(Wire.bytes(v).count < 120)
        let r = try #require(SameReply.unpack(v, before: marked(old))); #expect(r.data == new && r.isCalm)
    }
    /// Real pictures of a made-up Mac, one after another, with programs that come and go: what is put together is the full one, byte for byte, and reads the same.
    @Test func aLongRowOfPictures() throws {
        var seed: UInt64 = 7; func pick(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1; return Int((seed >> 32) % UInt64(n)) }
        let t = Date(timeIntervalSince1970: 1_798_700_000); var m = MacSnapshot(id: "air", title: "Air \"7\" 🐾", takenAt: t), here: (mark: String, data: Data)?, there: (mark: String, data: Data)?, ways: Set<String> = []
        m.host = HostStats(cpuPercent: 5, load1: 1, cores: 8, memoryUsedPercent: 30, memoryPressure: "normal", onBattery: false, batteryPercent: nil, ownerIdleSeconds: nil)
        m.drives = (0..<3).map { DriveInfo(id: "d\($0)", name: "Drive \($0)", kind: .external, mountPath: "/Volumes/Drive \($0)", totalBytes: 2_000_000_000_000, freeBytes: 700_000_000_000, keepFreeBytes: 0) }
        for i in 1...600 {
            m.takenAt = t + Double(i) * 60 - (i % 97 == 0 ? 86_400 : 0)
            if pick(2) == 0 { m.host?.cpuPercent = Double(pick(1000)) / 10 }; if pick(3) == 0 { m.host?.batteryPercent = pick(4) == 0 ? nil : pick(100) }; if pick(3) == 0 { m.drives[pick(3)].freeBytes -= Int64(pick(1_000_000_000)) }
            if pick(6) == 0 { m.agents.append(AgentRun(id: "run-\(i)", pid: Int32(i), tool: "codex", host: "Terminal", project: ["a = 1", "b \"c\"", "d\\ne", "+60 -3 🐈"][pick(4)], startedAt: m.takenAt, cpuPercent: 2, busy: pick(2) == 0)) }
            if pick(6) == 0, !m.agents.isEmpty { m.agents.remove(at: pick(m.agents.count)) }; if pick(9) == 0 { m.why = pick(2) == 0 ? nil : "Not read lately: \(i)." }
            let d = Wire.bytes(m), v = try #require(SameReply.pack(d, before: here)); ways.insert(SameReply.isMoved(v) ? "moved" : v["before"] == nil ? "whole" : "packed")
            // Over the line and back, as text.
            let far = try Wire.decoder().decode(JSONValue.self, from: Wire.bytes(v)), got = try #require(SameReply.unpack(far, before: there)); #expect(got.data == d)
            #expect(try Wire.bytes(Wire.decoder().decode(MacSnapshot.self, from: got.data)) == d)
            here = (SmallReply.mark(d), d); there = pick(40) == 0 ? nil : (got.mark, got.data); if there == nil { here = nil }          // now and then one of the two is started anew
        }
        #expect(ways == ["moved", "packed", "whole"])
    }
}
