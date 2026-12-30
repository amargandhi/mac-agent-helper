import Foundation
import Testing
import HelperCore
@testable import SyncKit

/// Names of accounts and drives that another Mac shares are kept in this Mac's settings.
@Suite struct FarNamesTests {
    @Test func namesFromAnotherMacCannotFillTheSettings() async throws {
        let b = try await Bench(); defer { b.done() }; let at = Date()
        try b.share { f in
            for i in 0..<20_000 { f.names["claude/x\(i)"] = .init(name: "Name \(i)", at: at); f.labels["drive-\(i)"] = .init(label: "Label \(i)", purpose: nil, keepFreeGB: nil, by: String(repeating: "b", count: 5000), at: at) }
        }
        _ = try await b.engine.sync(force: true) { _ in }
        let c = await b.context.config.value; #expect((1...1000).contains(c.accountNames.count) && (1...1000).contains(c.driveLabels.count), "\(c.accountNames.count) \(c.driveLabels.count)")
        #expect(c.driveLabels.values.allSatisfy { $0.by.count <= 60 })
    }
    @Test func anIDThatIsNoIDIsLeftOut() async throws {
        let b = try await Bench(); defer { b.done() }; let at = Date()
        try b.share { f in
            for id in ["claude/ok", "claude/a\nb", String(repeating: "x", count: 3000)] { f.names[id] = .init(name: "N\(id.count)", at: at); f.labels[id] = .init(label: "L", purpose: nil, keepFreeGB: nil, by: "me", at: at) }
        }
        _ = try await b.engine.sync(force: true) { _ in }
        let c = await b.context.config.value; #expect(Array(c.accountNames.keys) == ["claude/ok"] && Array(c.driveLabels.keys) == ["claude/ok"], "\(c.accountNames.keys.map(\.count))")
    }
}
