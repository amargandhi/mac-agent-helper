import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// One short line with values inside values used up the stack of the thread that read it, which ended the helper. Requests are read on threads with half a megabyte of it.
@Suite struct DeepRequestTests {
    static func line(_ d: Int, _ a: String, _ b: String) -> Data {
        Data(("{\"schema\":\"agentbar/1\",\"id\":\"r_1\",\"verb\":\"show\",\"args\":{\"topic\":\"macs\",\"x\":" + String(repeating: a, count: d) + "1" + String(repeating: b, count: d) + "},\"caller\":{\"agent\":\"a\",\"pid\":1,\"proof\":\"claimed\",\"isApp\":false}}").utf8)
    }
    @Test func aVeryDeepRequestIsRefusedAndTheHelperLives() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        for d in [150, 199, 201, 400, 511, 600, 5000, 300_000] { for (a, b) in [("[", "]"), ("{\"a\":", "}"), ("[[],", "]")] {
            let got = try Wire.decoder().decode(Answer.self, from: await r.server.router.handle(line: Self.line(d, a, b), peer: Rig.agent)); #expect(got.error?.code == .usage && got.outcome == .notDone, "\(d) \(a): \(got.text)")
        } }
    }
    /// Brackets in a text are text, whatever stands before a quotation mark.
    @Test func bracketsInWordsAreWords() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill(); let many = String(repeating: "[{", count: 500)
        let q = Request(id: "r_2", verb: "show", args: ["topic": .string("\\\"" + many + "\\")], caller: Caller(agent: "claude", pid: 1))
        let got = try Wire.decoder().decode(Answer.self, from: await r.server.router.handle(line: try Wire.encoder().encode(q), peer: Rig.agent)); #expect(got.error?.message.hasPrefix("There is no topic called") == true, "\(got.text)")
        let fine = try Wire.decoder().decode(Answer.self, from: await r.server.router.handle(line: Self.line(20, "[", "]"), peer: Rig.agent)); #expect(fine.error?.message.hasPrefix("That was not a request") != true, "\(fine.text)")
    }
}
