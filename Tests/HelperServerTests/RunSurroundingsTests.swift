import Foundation
import HelperCore
import HelperIntelligence
import Testing
@testable import HelperServer

@Suite struct RunSurroundingsTests {
    /// Before the first reading nothing is looked for. From then on each kind of reading alone says what it said when all of them were always asked for.
    @Test func oneQuestionSaysThatNothingWasWrittenDownYet() async throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000); #expect(Set(RunSurroundings.read).count == 8)
        for name in RunSurroundings.read {
            let db = try Database(path: ":memory:"), r = RunSurroundings(db: db, mac: "pro"), f = FactReadings(db: db)
            try await db.record("\(name)/pro", 2, at: start); try await db.record("\(name)/attic", 2, at: start - 86400)
            #expect(await r.macDuring(from: start - 7200, to: start - 60) == nil, "\(name)")
            for (a, b) in [(-60.0, 0.0), (0, 0), (-60, 60), (60, 120)] {
                let all = try await f.macDuring(mac: "pro", from: start + a, to: start + b), now = await r.macDuring(from: start + a, to: start + b)
                #expect(now == (all == RunMac() ? nil : all), "\(name) \(a) \(b)"); if a == -60, b == 60 { #expect(now != nil, "\(name) is one of them") }
            }
        }
    }
    /// A kind of reading that `FactReadings` begins to look at has to be in the list, or old chats would go without it.
    @Test func everyKindIsInTheList() async throws {
        let source = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources/HelperIntelligence/FactReadings.swift"), encoding: .utf8)
        let asked = Set(source.matches(of: #/spans\("([a-z]+)"/#).map { String($0.output.1) }); #expect(asked == Set(RunSurroundings.read))
    }
}
