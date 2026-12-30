import Foundation
import Testing
@testable import HelperCore

struct SmallReplyTests {
    private func picture(_ load: Int, _ n: Int = 400) -> Data { Data(("{\"load\":\(load),\"rows\":[" + (0..<n).map { "{\"id\":\"\(Text.shortHash("row \($0)"))\",\"value\":\($0)}" }.joined(separator: ",") + "]}").utf8) }
    private func marked(_ d: Data) -> (mark: String, data: Data) { (SmallReply.mark(d), d) }

    @Test(arguments: [0, 1, 400, 4000]) func comesOutTheSame(rows: Int) throws {
        let old = picture(3, rows), new = picture(71, rows), alone = try #require(SmallReply.pack(new)), small = try #require(SmallReply.pack(new, before: marked(old)))
        #expect(SmallReply.unpack(alone)?.data == new); #expect(SmallReply.unpack(small, before: marked(old))?.data == new); #expect(SmallReply.unpack(small, before: marked(old))?.mark == SmallReply.mark(new))
        if rows == 400 { let a = try #require(alone["packed"]?.string?.count), b = try #require(small["packed"]?.string?.count); #expect(a < new.count && b < a / 10) }
    }
    @Test func nothingIsTakenThatIsNotExactlyWhatWasSent() throws {
        let old = picture(3), new = picture(71), small = try #require(SmallReply.pack(new, before: marked(old)))
        #expect(SmallReply.unpack(small) == nil); #expect(SmallReply.unpack(small, before: marked(new)) == nil)          // packed against something else
        #expect(SmallReply.unpack(small, before: (SmallReply.mark(old), new)) == nil)          // the mark is right and the bytes are not
        func with(_ k: String, _ v: JSONValue) -> JSONValue { guard case .object(var o) = small else { return .null }; o[k] = v; return .object(o) }
        for bad in [with("mark", "00"), with("size", .number(Double(new.count - 1))), with("size", .number(Double(new.count + 1))), with("size", -1), with("size", 9e15), with("packed", "not base64!"), with("packed", ""), .null, .object([:])] { #expect(SmallReply.unpack(bad, before: marked(old)) == nil) }
        let cut = Data(base64Encoded: small["packed"]!.string!)!.dropLast(4); #expect(SmallReply.unpack(with("packed", .string(cut.base64EncodedString())), before: marked(old)) == nil)
    }
    @Test func twoAreKeptForEachMac() {
        let s = SentBefore(); for i in 1...3 { s.keep("air", "m\(i)", Data([UInt8(i)])) }; s.keep("mini", "m9", Data([9]))
        #expect(s.find("air", "m1") == nil && s.find("air", "m2")?.data == Data([2]) && s.find("air", "m3")?.data == Data([3])); #expect(s.find("air", "m9") == nil && s.find("mini", "m9") != nil && s.find("air", nil) == nil)
        for i in 0..<40 { s.keep("made up \(i)", "m", Data([1])) }; #expect(s.find("made up 39", "m") != nil && s.find("air", "m3") == nil)
    }
}
