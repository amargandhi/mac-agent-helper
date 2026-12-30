import Foundation
import Testing
import HelperCore
@testable import agentbar

struct UpdateCommandTests {
    private func parse(_ s: String) throws -> UpdateCommand.Asked { try UpdateCommand.parse(Options(s.components(separatedBy: " "))) }
    @Test func theFormsAreReadAndOthersRefused() throws {
        #expect(try parse("update") == .init()); #expect(try parse("update --check --json").action == .check); #expect(try parse("update --all").on == "all"); #expect(try parse("update --on mini --up-to 5m") == .init(on: "mini", seconds: 300)); #expect(try parse("update status").action == .status); #expect(try parse("update --check --on mini").on == "mini")
        for bad in ["update --all --on mini", "update now", "update status --check", "update --check --up-to 5s", "update --up-to 2h", "update --force", "update status --all"] { #expect(throws: Failure.self, "\(bad)") { try parse(bad) } }
    }
    private func a(_ over: Bool, owner: Bool = false, _ n: Int = 0) -> Answer { Answer(req: "r", text: "\(n)", data: .object(["over": .bool(over), "waits_for_owner": .bool(owner)])) }
    @Test func itLooksAgainUntilItIsOverAlsoWhileTheHelperIsReplaced() throws {
        var asked: [String] = [], left = [a(false), .failed("r", Failure(.appDown, "gone")), a(false), .failed("r", Failure(.unconfirmed, "lost")), a(true, 9)], now = 0.0
        let end = try UpdateCommand.answer(Options(["update"]), ask: { args, _ in asked.append(args["action"]!.string!); return left.removeFirst() }, pause: { now += $0 }, clock: { now }); #expect(end.text == "9"); #expect(asked == ["install", "status", "status", "status", "status"])
    }
    /// The reply was cut off while the helper was replaced. A refusal that brings the state of the update with it is an end.
    @Test func aLostReplyIsAskedAgain() throws {
        var left = [a(false), .failed("r", Failure(.failed, "No usable answer.", retry: "safe")), a(true, 9)]
        #expect(try UpdateCommand.answer(Options(["update"]), ask: { _, _ in left.removeFirst() }, pause: { _ in }).text == "9")
        for end in [Answer.failed("r", Failure(.failed, "Broken.")), Answer(req: "r", text: "", data: .object(["over": true]), error: Failure(.failed, "Not updated.", retry: "safe"))] {
            left = [a(false), end]; #expect(try UpdateCommand.answer(Options(["update"]), ask: { _, _ in left.removeFirst() }, pause: { _ in }).error?.code == .failed)
        }
    }
    @Test func nobodyIsKeptWaitingForTheOwner() throws {
        var n = 0; let end = try UpdateCommand.answer(Options(["update"]), ask: { _, _ in n += 1; return a(false, owner: true) }, pause: { _ in }); #expect(n == 1 && end.error == nil)
        var now = 0.0; n = 0; _ = try UpdateCommand.answer(Options(["update", "--up-to", "10s"]), ask: { _, _ in n += 1; return a(false) }, pause: { now += $0 }, clock: { now }); #expect(n == 6)
    }
}
