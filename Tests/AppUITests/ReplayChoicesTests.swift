import Foundation
import ReplayKit
import Testing
@testable import AppUI

/// What Settings says about replays. No real settings are read or written.
@Suite @MainActor struct ReplayChoicesTests {
    private static func card() throws -> ReplayCard { try ReplayCard(metric: .tokens, samples: [.init(seconds: 0, tokens: 0), .init(seconds: 60, tokens: 900)], totalTokens: 900, duration: 60) }

    @Test func oneClickFollowsReduceMotionUntilSomebodyChooses() {
        for kept in [ReplayChoices.automatic, "mp4"] { #expect(ReplayChoices.usual(kept, isStill: false) == .gif && ReplayChoices.usual(kept, isStill: true) == .png) }
        for f in ReplayFormat.allCases { for isStill in [true, false] { #expect(ReplayChoices.usual(f.rawValue, isStill: isStill) == f) } }
    }
    @Test func theCharacterIsThereUntilSomebodyTurnsHimOff() throws {
        let plain = try Self.card(), with = try ReplayChoices.card(Self.card, showsMascot: true)(), without = try ReplayChoices.card(Self.card, showsMascot: false)()
        #expect(ReplayChoices.showsMascot && plain.showsMascot && with == plain)
        #expect(!without.showsMascot && without.samples == plain.samples && without.totalTokens == plain.totalTokens)
        // Why there is no card is still said.
        do { _ = try ReplayChoices.card({ throw ReplayError.noData }, showsMascot: false)(); Issue.record("made a card") } catch { #expect(error as? ReplayError == .noData) }
    }
    @Test func nothingIsReadBeforeTheClick() throws {
        final class Asked { var times = 0 }
        let asked = Asked(), read = ReplayChoices.card({ asked.times += 1; return try Self.card() }, showsMascot: false)
        #expect(asked.times == 0); _ = try read(); #expect(asked.times == 1)
    }
    @Test func theChoiceReachesWhatIsSavedAndWhatIsShared() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "replay-choice-\(UUID().uuidString)"); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for showsMascot in [true, false] { for isShared in [true, false] {
            let s = ReplaySaver(downloads: root, temporary: root, write: { c, to, _ in try Data((c.showsMascot ? "with" : "without").utf8).write(to: to) }, spoken: { _ in }), read = ReplayChoices.card(Self.card, showsMascot: showsMascot)
            if isShared { s.share(.png, read) } else { s.save(.png, read) }
            for _ in 0..<2000 where s.isMaking { try await Task.sleep(for: .milliseconds(5)) }
            let made: URL? = switch s.phase { case .ready(let u), .saved(let u): u; default: nil }
            let url = try #require(made), says = try String(contentsOf: url, encoding: .utf8); #expect(says == (showsMascot ? "with" : "without"))
        } }
    }
    /// See `ReplayChoices`.
    @Test func aKeyHasNoDot() { for k in [ReplayChoices.mascotKey, ReplayChoices.formatKey] { #expect(!k.contains(".")) } }
}
