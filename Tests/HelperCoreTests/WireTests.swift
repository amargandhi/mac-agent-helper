import Foundation
import Testing
@testable import HelperCore

@Suite struct WireTests {
    static let odd = "Zoë’s “drive” / 🗂 \\ \"x\"\n\t\r\u{8}\u{c}\u{1}\u{2028} e\u{301}"
    static func series() -> [Series] {
        let t = Date(timeIntervalSince1970: 1_800_000_000), v: [Double?] = [0, 1, nil, 12.5, 0.1, 1 / 3, 1e-7, 123_456_789_012, 999_999_999_999_999, 1e15, 1.5e15, 1e16, 1.2345e22, -3.75, .leastNonzeroMagnitude, .greatestFiniteMagnitude]
        return [Series(id: "disk/a/\(odd)", title: odd, unit: "GB", points: v.enumerated().map { SeriesPoint(at: t.addingTimeInterval(Double($0) * 0.7), value: $1) }), Series(id: "e", title: "", unit: "", points: [])]
    }
    static func old(_ a: Answer) throws -> Data { try Wire.encoder().encode(a) }     // through JSONValue, as it was

    /// Sent in whole seconds, the older of two readings from one second could win.
    @Test func aReadingKeepsItsFractionOfASecond() throws {
        struct Before: Codable { var value: Int?, state: String, at: Date?, source: String, why: String? }          // as the installed version reads it
        let t = 1_800_000_000.0, r = Reading(80, state: .live, at: Date(timeIntervalSince1970: t + 0.75), source: "x"), d = try Wire.encoder().encode(r)
        #expect(try Wire.decoder().decode(Reading<Int>.self, from: d).at == r.at); #expect(try Wire.decoder().decode(Before.self, from: d).at == Date(timeIntervalSince1970: t))
        func at(_ more: String, _ when: String = #""2027-01-15T08:00:00Z""#) throws -> Date? { try Wire.decoder().decode(Reading<Int>.self, from: Data(#"{"state":"live","source":"x","at":\#(when)\#(more)}"#.utf8)).at }
        for odd in ["", #","atSeconds":null"#, #","atSeconds":"soon""#, #","atSeconds":1800000001.5"#, #","atSeconds":1799999999.5"#] { #expect(try at(odd) == Date(timeIntervalSince1970: t), "\(odd)") }
        #expect(try at(#","atSeconds":1800000000.5"#) == Date(timeIntervalSince1970: t + 0.5)); #expect(try at(#","atSeconds":1800000000.5"#, "null") == nil)
        #expect(try !String(decoding: Wire.encoder().encode(Reading(1, state: .live, at: Date(timeIntervalSince1970: t), source: "x")), as: UTF8.self).contains("atSeconds"))
    }
    /// One new word used to make the whole Mac unreadable.
    @Test func aWordFromANewerVersionIsUnknown() throws {
        var m = MacSnapshot(id: "a", title: "A", takenAt: Date(timeIntervalSince1970: 1_800_000_000), state: .live); m.can = [CanCheck("tools", "git", "git", .yes, ""), CanCheck("tools", "gh", "gh", .no, "")]
        let s = String(decoding: try Wire.encoder().encode(m), as: UTF8.self); func read(_ s: String) throws -> MacSnapshot { try Wire.decoder().decode(MacSnapshot.self, from: Data(s.utf8)) }
        let n = try read(s.replacingOccurrences(of: #""answer":"yes""#, with: #""answer":"limited""#)); #expect(n.can?.map(\.answer) == [.unknown, .no] && n.state == .live)
        #expect(try read(s.replacingOccurrences(of: #""state":"live""#, with: #""state":"nearly""#)).state == .unknown)
        #expect(throws: (any Error).self) { try read(s.replacingOccurrences(of: #""answer":"yes""#, with: #""answer":1"#)) }
    }

    @Test func rawAnswersAreTheSameBytes() throws {
        let list = Self.series(), slow = try Wire.decoder().decode(JSONValue.self, from: Wire.encoder().encode(list))
        var a = Answer(req: "r_1", outcome: .partial, text: Self.odd, facts: [Fact(what: "mac", id: "a", state: .live, ageSeconds: 3, src: "x", values: ["n": 1.5, "o": .null])], data: slow, next: ["b"])
        a.at = Date(timeIntervalSince1970: 1_800_000_000); var b = Answer(req: "r_1", outcome: .partial, text: Self.odd, facts: a.facts, raw: Wire.bytes(list), next: ["b"]); b.at = a.at
        #expect(String(decoding: try b.written(), as: UTF8.self) == String(decoding: try Self.old(a), as: UTF8.self))
        #expect(b.data == slow && a.data == slow); #expect(try a.written() == Self.old(a)); #expect(try Self.old(b) == Self.old(a))
        struct Bad: Encodable { var x = Double.nan }
        #expect(Wire.value(Bad()) == .null && Answer(req: "", raw: Wire.bytes(Bad())).data == .null)
    }
    @Test func typedAndPlainReadsAgree() throws {
        let list = Self.series(), d = try Answer(req: "r_2", text: "two", raw: Wire.bytes(list)).written()
        let typed = try Answer.read(d, as: [Series].self), plain = try Answer.read(d), slow = try Wire.decoder().decode(Answer.self, from: d)
        let got = try #require(typed.data); #expect(got.map(\.points) == (try Wire.decode([Series].self, from: slow.data!)).map(\.points) && got.map(\.id) == list.map(\.id))
        #expect(typed.answer.text == "two" && typed.answer.req == "r_2" && typed.answer.at == slow.at && typed.answer.data == nil); #expect(plain.data == slow.data && plain.at == slow.at)
        // An error, a different payload and an unchanged picture come back in the answer.
        let e = Answer(req: "r", outcome: .notDone, text: "no", error: Failure(.notFound, "no", fix: "try")); let r = try Answer.read(e.written(), as: [Series].self)
        #expect(r.data == nil && r.answer.error?.code == .notFound && r.answer.outcome == .notDone)
        let failed = try Answer.read(Answer(req: "r", outcome: .notDone, data: .array([]), error: Failure(.failed, "no")).written(), as: [Series].self); #expect(failed.data == nil && failed.answer.data == .array([]) && failed.answer.error?.code == .failed)
        let none = try Answer.read(Answer(req: "r", data: .array([])).written(), as: [Series].self); #expect(none.data?.isEmpty == true)
        let far = try Answer.read(Answer(req: "r", data: .object(["x": 1])).written(), as: [Series].self); #expect(far.data == nil && far.answer.data?["x"]?.double == 1)
        let same = try Answer.read(Answer(req: "r", data: .object(["unchanged": true, "revision": "ab"])).written(), as: FleetReply.self); #expect(same.data?.fleet == nil && same.data?.revision == "ab")
        #expect(throws: (any Error).self) { try Answer.read(Data("hello".utf8)) }; #expect(throws: (any Error).self) { try Answer.read(Data(#"{"at":"x"}"#.utf8), as: [Series].self) }
    }
    @Test func theReaderAgreesWithJSONDecoder() throws {
        func slow(_ d: Data) -> JSONValue? { try? JSONDecoder().decode(JSONValue.self, from: d) }
        let good = ["0", "-0", "7", "-12", "1.5", "-0.25", "1e3", "1E-3", "2.5e+2", "0.1", "12.345678901234567", "123456789012345678", "9007199254740993", "3.141592653589793238", "true", "false", "null", "\"\"", "\"a\\n\\\"\\\\\\/\"", "\"\\u00e9\\ud83d\\ude00\"", "[]", "{}", " [ 1 , [ ] , { \"a\" : null } ] ", "{\"a\":{\"b\":[true,false,\"é🗂\"]},\"c\":-1}", "[1.0,100,1e2]"]
        for g in good { let d = Data(g.utf8), want = slow(d); #expect(want != nil, "\(g)"); #expect(Wire.value(json: d) == want, "\(g)"); if let fast = JSONValue(json: d) { #expect(fast == want, "\(g)") } }
        for b in ["", " ", "[", "]", "{", "[1,]", "[,1]", "{\"a\"}", "{\"a\":}", "{\"a\":1,}", "{a:1}", "tru", "nul", "01", "-", "1.", ".5", "+1", "1e", "1 2", "\"a", "\"\u{1}\"", "\"\\x\"", "[1}", "0x10", "inf", "nan", "1e999", "\"\\"] { #expect(JSONValue(json: Data(b.utf8)) == nil, "\(b)") }
        #expect(JSONValue(json: Data([34, 0xff, 34])) == nil); #expect(JSONValue(json: Data(String(repeating: "[", count: 5000).utf8)) == nil)
        for i in 0..<2000 { let x = Double(bitPattern: UInt64(i) &* 0x9E37_79B9_7F4A_7C15); guard x.isFinite else { continue }; let d = try JSONEncoder().encode([x, x.rounded(), Double(i) / 7]); #expect(JSONValue(json: d) == slow(d)) }
        let part = Data("xx[1,2]yy".utf8)[2..<7]; #expect(JSONValue(json: part) == .array([1, 2]))     // a slice does not start at 0
    }
    /// An older version sends neither, and a newer one may send a word this one does not know. Neither hides the drive or the Mac.
    @Test func theModelAndTheMediumTravelAndMayBeMissing() throws {
        var d = DriveInfo(id: "a", name: "A", kind: .external, mountPath: "/Volumes/A", totalBytes: 9, freeBytes: 5, keepFreeBytes: 1); d.medium = .hdd; d.readOnly = true; d.spaceKnown = true; d.label = "L"; d.purpose = "P"; d.labelBy = "owner"
        var m = MacSnapshot(id: "mini", title: "mini", drives: [d]); m.modelCode = "Mac16,10"
        let sent = String(decoding: try Wire.encoder().encode(m), as: UTF8.self), back = try Wire.decoder().decode(MacSnapshot.self, from: Data(sent.utf8))
        #expect(back.modelCode == "Mac16,10" && back.drives == [d] && back.drives[0].medium == .hdd); #expect(sent.contains(#""medium":"hdd""#) && sent.contains(#""modelCode":"Mac16,10""#))
        let new = try Wire.decoder().decode(MacSnapshot.self, from: Data(sent.replacingOccurrences(of: #""medium":"hdd""#, with: #""medium":"crystal""#).utf8)); #expect(new.drives.count == 1 && new.drives[0].medium == nil)
        let old = try Wire.decoder().decode(MacSnapshot.self, from: Data(sent.replacingOccurrences(of: #""medium":"hdd","#, with: "").replacingOccurrences(of: #""modelCode":"Mac16,10","#, with: "").utf8)); #expect(old.modelCode == nil && old.drives[0].medium == nil && old.drives[0].readOnly == true)
    }
    /// Said only while it is so. An older version says nothing, and is then taken at its word.
    @Test func notLookedForAccountsYetTravels() throws {
        var m = MacSnapshot(id: "mini", title: "mini"); #expect(!String(decoding: try Wire.encoder().encode(m), as: UTF8.self).contains("accountsUnread"))
        m.accountsUnread = true; #expect(try Wire.decoder().decode(MacSnapshot.self, from: Wire.encoder().encode(m)).accountsUnread == true)
    }
    /// The checkout stays in the helper that saw it. Every other field of an agent still travels, and an older version's agent still reads.
    @Test func anAgentsCheckoutIsNeverWritten() throws {
        var a = AgentRun(id: "a", pid: 4, tool: "claude", host: "SSH", project: "p", startedAt: Date(timeIntervalSince1970: 1_790_000_000), cpuPercent: 3, busy: true)
        a.load = AgentLoad(waiting: true, quietSeconds: 3); a.product = "Claude Code"; let plain = a; a.checkout = Checkout(device: 16_777_233, file: 987_654_321)
        let d = try Wire.encoder().encode(a), text = String(decoding: d, as: UTF8.self); #expect(!text.contains("checkout") && !text.contains("987654321") && !text.contains("16777233"))
        #expect(try Wire.decoder().decode(AgentRun.self, from: d) == plain); #expect(Mirror(reflecting: a).children.count == AgentRun.CodingKeys.allCases.count + 1)
        let old = #"{"id":"a","pid":4,"tool":"claude","host":"SSH","cpuPercent":3,"busy":true}"#; #expect(try Wire.decoder().decode(AgentRun.self, from: Data(old.utf8)).checkout == nil)
    }
}
