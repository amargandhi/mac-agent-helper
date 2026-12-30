import Foundation
import Testing
import HelperCore
@testable import SyncKit

/// The list of chats another Mac sends is added up here.
@Suite struct FarListTests {
    @Test func aSizeThatCannotBeTrueIsNotAddedUp() async throws {
        let b = try await Bench(); defer { b.done() }
        let long = "\(Int64.max)\t1700000000.5\t1700000000.5\t"
        b.link.beforeRun = { _, c in c.contains(Copier.listScript) ? .init(status: 0, out: "ROOT\t/odd\nLINKS\t\(Int.max)\nLINKS\t\(Int.max)\nSHUT\t\(Int.max)\nSHUT\t\(Int.max)\n\(long)1\t./a.jsonl\n\(long)2\t./b.jsonl\nEND\n", err: "", timedOut: false) : nil }
        let s = try await b.engine.sync(force: true) { _ in }
        #expect(s.perPeer.contains { $0.error?.contains("could not be read") == true }, "\(s.perPeer.map { $0.error ?? "-" })")
    }
}
