import Foundation
import HelperCore
import ReplayKit
import Testing
@testable import AppUI

/// Saving a replay from the page: made-up cards, folders of the test alone and a stand-in for the encoder.
@Suite @MainActor struct ReplaySaveTests {
    /// Its own Downloads and its own temporary folder.
    private final class Place { let root: URL, downloads: URL, temporary: URL
        init() throws { root = FileManager.default.temporaryDirectory.appending(path: "replay-test-\(UUID().uuidString)"); downloads = root.appending(path: "Downloads"); temporary = root.appending(path: "tmp"); for d in [downloads, temporary] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) } }
        deinit { try? FileManager.default.removeItem(at: root) }
        func names(_ d: URL) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: d.path).sorted()) ?? [] }
    }
    private final class Heard { var words: [String] = [] }
    nonisolated private static func card() throws -> ReplayCard { try ReplayCard(metric: .tokens, samples: [.init(seconds: 0, tokens: 0), .init(seconds: 60, tokens: 900)], totalTokens: 900, duration: 60) }
    nonisolated private static let bytes: ReplaySaver.Write = { _, to, f in try Data(f.rawValue.utf8).write(to: to) }
    private func saver(_ p: Place, heard: Heard = Heard(), _ write: @escaping ReplaySaver.Write = bytes) -> ReplaySaver { ReplaySaver(downloads: p.downloads, temporary: p.temporary, write: write) { heard.words.append($0) } }
    private func done(_ s: ReplaySaver) async throws { for _ in 0..<2000 where s.isMaking { try await Task.sleep(for: .milliseconds(5)) }; try #require(!s.isMaking) }

    @Test func oneClickSavesOneFileAndSaysSo() async throws {
        let p = try Place(), h = Heard(), s = saver(p, heard: h); s.save(.gif) { try Self.card() }
        #expect(s.isMaking && p.names(p.downloads).isEmpty); try await done(s)
        let url = try #require(s.last); #expect(s.phase == .saved(url) && url.pathExtension == "gif" && p.names(p.downloads) == [url.lastPathComponent])
        #expect(p.names(p.temporary).isEmpty && h.words == [ReplaySaveWords.making, ReplaySaveWords.saved])
        s.settle(); #expect(s.phase == .idle && s.last == url, "the menu still leads to it")
    }
    @Test func aTakenNameIsNeverWrittenOver() async throws {
        let p = try Place(), s = saver(p), theirs = p.downloads.appending(path: ReplaySaveWords.file + ".gif"); try Data("theirs".utf8).write(to: theirs)
        for _ in 0..<2 { s.save(.gif) { try Self.card() }; try await done(s) }
        #expect(try String(contentsOf: theirs, encoding: .utf8) == "theirs"); #expect(p.names(p.downloads).count == 3 && s.last?.lastPathComponent == ReplaySaveWords.file + " 3.gif")
        // The other way of putting it there, for a disk of its own.
        let made = p.temporary.appending(path: "made.gif"); try Data("new".utf8).write(to: made)
        #expect(try !ReplaySaver.copy(made, to: theirs)); #expect(try String(contentsOf: theirs, encoding: .utf8) == "theirs")
        let free = p.downloads.appending(path: "free.gif"); #expect(try ReplaySaver.copy(made, to: free)); #expect(try String(contentsOf: free, encoding: .utf8) == "new")
    }
    @Test func theWorkIsOffTheMainThreadAndOnlyOnce() async throws {
        let p = try Place(), s = saver(p) { _, to, _ in #expect(!Thread.isMainThread); Thread.sleep(forTimeInterval: 0.05); try Data().write(to: to) }; var asked = 0
        s.save(.gif) { asked += 1; return try Self.card() }; s.save(.gif) { asked += 1; return try Self.card() }; s.share(.png) { asked += 1; return try Self.card() }
        try await done(s); #expect(asked == 1 && p.names(p.downloads).count == 1)
    }
    @Test func cancellingLeavesNothingBehind() async throws {
        let p = try Place(), s = saver(p) { _, to, _ in try Data().write(to: to); while !Task.isCancelled { Thread.sleep(forTimeInterval: 0.002) }; throw CancellationError() }
        s.save(.gif) { try Self.card() }; s.cancel(byClick: 60); #expect(s.isMaking, "the second half of a double-click does not take it back")
        s.cancel(); #expect(s.phase == .idle)
        for _ in 0..<2000 where !p.names(p.temporary).isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(p.names(p.temporary).isEmpty && p.names(p.downloads).isEmpty && s.phase == .idle && s.last == nil)
    }
    @Test func everyFailureHasItsWordsAndCanBeTriedAgain() async throws {
        let p = try Place(), h = Heard()
        for (e, problem) in [(ReplayError.tooLarge, ReplaySaver.Problem.size), (ReplayError.encodingFailed, .other), (ReplayError.noData, .data), (POSIXError(.ENOSPC), .place)] as [(any Error & Sendable, ReplaySaver.Problem)] {
            let s = saver(p, heard: h) { _, _, _ in throw e }; s.save(.gif) { try Self.card() }; try await done(s); #expect(s.phase == .failed(problem) && h.words.last == ReplaySaveWords.problem(problem))
        }
        let s = saver(p); s.save(.gif) { throw ReplayError.noData }; #expect(s.phase == .failed(.data)); s.save(.png) { try Self.card() }; try await done(s); #expect(s.last?.pathExtension == "png")
        let gone = ReplaySaver(downloads: p.root.appending(path: "none"), temporary: p.temporary, write: Self.bytes) { _ in }; gone.save(.gif) { try Self.card() }; try await done(gone); #expect(gone.phase == .failed(.place))
        #expect(p.names(p.temporary).isEmpty)
    }
    @Test func aSharedOneNeverTouchesDownloads() async throws {
        let p = try Place(), s = saver(p); s.share(.gif) { try Self.card() }; try await done(s)
        guard case .ready(let url) = s.phase else { Issue.record("not ready"); return }
        #expect(FileManager.default.fileExists(atPath: url.path) && p.names(p.downloads).isEmpty && s.last == nil)
        s.dropReady(); #expect(s.phase == .idle && p.names(p.temporary).isEmpty, "closed without a choice")
        s.share(.gif) { try Self.card() }; try await done(s); s.handedOver(); s.left(); #expect(s.phase == .idle && p.names(p.temporary).count == 1, "a service may still be reading it")
    }
    @Test func leavingThePlaceStopsTheSheetButNotTheSaving() async throws {
        let p = try Place(), slow: ReplaySaver.Write = { _, to, _ in Thread.sleep(forTimeInterval: 0.05); try Data().write(to: to) }
        let s = saver(p, slow); s.save(.gif) { try Self.card() }; s.left(); try await done(s); #expect(p.names(p.downloads).count == 1)
        let t = saver(p, slow); t.share(.gif) { try Self.card() }; t.left(); #expect(t.phase == .idle)
        for _ in 0..<2000 where !p.names(p.temporary).isEmpty { try await Task.sleep(for: .milliseconds(5)) }; #expect(p.names(p.temporary).isEmpty && t.phase == .idle)
    }
    /// The real renderer and encoder, with what they are given on the page.
    @Test func aRealOneIsAPictureThatMovesOrStands() async throws {
        let p = try Place(), s = ReplaySaver(downloads: p.downloads, temporary: p.temporary, spoken: { _ in })
        for (f, start) in [(ReplayFormat.gif, Data("GIF89a".utf8)), (.png, Data([0x89, 0x50, 0x4E, 0x47]))] {
            s.save(f) { try Self.card() }; for _ in 0..<12_000 where s.isMaking { try await Task.sleep(for: .milliseconds(10)) }
            guard case .saved(let url) = s.phase else { Issue.record("\(f): \(s.phase)"); continue }; let made = try Data(contentsOf: url); #expect(made.starts(with: start) && made.count < 5_000_000)
        }
        #expect(p.names(p.temporary).isEmpty)
    }
    @Test func theMenuHasOnlyWhatIsKnownAndThePageComesFirst() {
        let at = Date(timeIntervalSince1970: 1_798_300_800); var f = RunFact(mac: "pro", run: "r", provider: .claude); let line = RunLine(points: [.init(at: at, tokens: 1), .init(at: at + 60, tokens: 9, subagents: 4)])
        let node = { RunBranch.Node(mac: "pro", run: $0, provider: .claude) }, branch = RunBranch(nodes: [node("r"), node("s")], total: .init(runs: 2, tokens: 13, cost: .init(usd: 0.6, priced: 13)))
        #expect(ChatReplay.metrics(f, line: nil, branch: nil, isFlow: false).isEmpty); #expect(ChatReplay.metrics(f, line: line, branch: nil, isFlow: false) == [.tokens])
        #expect(ChatReplay.metrics(f, line: nil, branch: RunBranch(nodes: [node("r")], total: .init(runs: 1)), isFlow: false).isEmpty, "one alone has no flow")
        f.usd = 0.4; #expect(ChatReplay.metrics(f, line: line, branch: nil, isFlow: false) == [.tokens], "its own price does not stand for its sub-agents")
        #expect(ChatReplay.metrics(f, line: line, branch: branch, isFlow: false) == [.tokens, .branches, .spend]); #expect(ChatReplay.metrics(f, line: line, branch: branch, isFlow: true) == [.branches, .tokens, .spend])
        #expect(ChatReplay.metrics(f, line: nil, branch: nil, isFlow: false).isEmpty, "a price alone is no replay")
    }
}
