import Foundation
import HelperCore
import ReplayKit
import Testing
@testable import agentbar

/// Made-up chats only. Nothing here reaches a helper, a real home or real history.
@Suite struct ReplayCommandTests {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)
    /// A helper that answers from what it was given, and a folder of its own.
    private final class Bench: @unchecked Sendable {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ah-replay-\(UUID().uuidString)", directoryHint: .isDirectory)
        var asked: [Request] = [], cards: [ReplayCard] = [], facts: [RunFact], line: RunLine, branch: RunBranch?, periods: [LimitPeriod] = [], series: [Series] = []
        var refuse: (Request) throws -> Answer? = { _ in nil }, bytes = Data("GIF89a, not a picture".utf8), fault: Error?
        init() throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var f = RunFact(mac: "secret-mac", run: "secret-run", provider: .claude, stop: .finished)
            f.project = "Secret project"; f.account = "claude/secret"; f.started = start; f.lastRequest = start + 600; f.ended = start + 600; f.tokens = .init(input: 900, output: 100); f.usd = 2; f.subagents = 1
            facts = [f]; line = RunLine(points: [.init(at: start, tokens: 100), .init(at: start + 300, tokens: 600, subagents: 200), .init(at: start + 600, tokens: 1000, subagents: 500)])
            var root = RunBranch.Node(mac: "secret-mac", run: "secret-run", provider: .claude, own: .init(runs: 1, tokens: 1000, cost: .init(usd: 2, priced: 1000))), sub = RunBranch.Node(mac: "secret-mac", run: "secret-sub", provider: .claude, parent: "secret-mac/secret-run", own: .init(runs: 1, tokens: 500, cost: .init(usd: 1, priced: 500)))
            root.started = start; root.last = start + 600; sub.started = start + 200; sub.last = start + 500
            branch = RunBranch(nodes: [root, sub], total: .init(runs: 2, tokens: 1500, cost: .init(usd: 3, priced: 1500)))
        }
        func done() { try? FileManager.default.removeItem(at: folder) }
        func run(_ words: String..., environment: [String: String] = [:], real: Bool = false) throws -> Answer {
            let write: ReplayCommand.Write = { c, u, f in self.cards.append(c); if let e = self.fault { throw e }; if real { try ReplayFile.write(c, to: u, format: f) } else { try self.bytes.write(to: u, options: .withoutOverwriting) } }
            return try #require(try ReplayCommand.answer(["replay"] + words, environment: environment, now: start + 7200, here: folder.path, temporary: folder, send: { r, _ in
                self.asked.append(r); if let a = try self.refuse(r) { return a }
                switch r.verb {
                case "run-facts": var p = RunFactPage(runs: self.facts, titles: ["secret-run": "Secret title"]); p.branch = self.branch; return Answer(req: r.id, raw: Wire.bytes(p))
                case "run-line": return Answer(req: r.id, raw: Wire.bytes(self.line))
                case "limit-periods": return Answer(req: r.id, raw: Wire.bytes(LimitPeriodsPage(periods: self.periods, names: ["claude/secret": "Secret account"])))
                case "series": return Answer(req: r.id, raw: Wire.bytes(self.series))
                default: Issue.record("asked \(r.verb)"); return Answer(req: r.id)
                }
            }, write: write))
        }
        func code(_ words: String..., environment: [String: String] = [:]) -> ErrorCode? {
            do { var all = words; if all.isEmpty { all = ["this"] }; _ = try all.count == 1 ? run(all[0], environment: environment) : run(all[0], all[1], environment: environment); return nil } catch { return (error as? Failure)?.code }
        }
        var left: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
        func limit() {
            periods = [.init(account: "claude/secret", window: "week", from: start, resetsAt: start + 3600), .init(account: "claude/secret", window: "week", from: start + 3600, resetsAt: nil), .init(account: "claude/secret", window: "5h", from: start, resetsAt: nil)]
            var s = Series(id: "usage/claude/secret/week", title: "Secret title", unit: "%", points: [.init(at: start, value: 40), .init(at: start + 1800, value: 90), .init(at: start + 3700, value: 5), .init(at: start + 5000, value: nil), .init(at: start + 7000, value: 20)])
            s.gaps = [.init(from: start + 2000, to: start + 3000, why: .sleep)]; series = [s]
        }
    }

    @Test func theChatTheAgentIsInNeedsNoWords() throws {
        for env in [["CLAUDE_CODE_SESSION_ID": "secret-run"], ["CODEX_THREAD_ID": "secret-run"]] {
            for words in [[], ["this"]] as [[String]] {
                let b = try Bench(); defer { b.done() }; let a = words.isEmpty ? try b.run(environment: env) : try b.run(words[0], environment: env)
                #expect(a.error == nil && b.asked.map(\.verb) == ["run-facts", "run-line"] && b.asked[0].args["runs"] == .array(["secret-run"]) && b.asked[1].args["id"] == "secret-mac/secret-run")
                #expect(b.asked[0].args["titles"] == nil && b.asked.allSatisfy { Verbs.reads.contains($0.verb) }, "only reads, and no titles")
            }
        }
        // Outside a chat, and where one tool started the other, nothing is guessed.
        let b = try Bench(); defer { b.done() }; #expect(b.code() == .usage && b.code("this", environment: ["CLAUDE_CODE_SESSION_ID": "a", "CODEX_THREAD_ID": "b"]) == .usage && b.asked.isEmpty)
        #expect(try ReplayCommand.answer(["runs"], send: { _, _ in Issue.record("asked"); return Answer(req: "") }) == nil)
    }
    @Test func theAnswerIsReadyToShowAndNamesNobody() throws {
        let b = try Bench(); defer { b.done() }; let a = try b.run("secret-mac/secret-run", "--json"), d = try #require(a.data), path = try #require(d["path"]?.string)
        #expect(path.hasSuffix("/replay-tokens.gif") && d["markdown"]?.string == "![Tokens over time](\(path))" && d["metric"] == "tokens" && d["format"] == "gif" && d["temporary"] == true && d["bytes"] == .number(Double(b.bytes.count)))
        #expect(a.text.components(separatedBy: "\n").contains("![Tokens over time](\(path))"), "the line stands alone")
        let all = String(decoding: try Wire.encoder().encode(a), as: UTF8.self).lowercased(), card = "\(b.cards)".lowercased(); #expect(!all.contains("secret") && !card.contains("secret"))
        let made = URL(fileURLWithPath: path).deletingLastPathComponent(), mode = try FileManager.default.attributesOfItem(atPath: made.path)[.posixPermissions] as? Int; #expect(mode == 0o700)
        #expect(try b.run("secret-run").data?["path"]?.string != path && FileManager.default.fileExists(atPath: path), "each one has a place of its own")
    }
    @Test func eachMetricAsksOnlyForWhatItNeeds() throws {
        let b = try Bench(); defer { b.done() }
        _ = try b.run("secret-run", "--metric", "branches"); #expect(b.asked.map(\.verb) == ["run-facts"] && b.asked[0].args["branch"] == true && b.cards.last?.metric == .branches && b.cards.last?.branches.count == 2)
        _ = try b.run("secret-run", "--metric", "spend"); #expect(b.cards.last?.metric == .spend && b.cards.last?.estimatedUSD == 3)
        b.branch?.nodes.removeLast(); #expect(throws: Failure.self) { try b.run("secret-run", "--metric", "branches") }
        b.branch = nil; #expect { try b.run("secret-run", "--metric", "branches") } throws: { ($0 as? Failure)?.message == ReplayCommand.old.message }
    }
    @Test func theCharacterCanBeLeftOut() throws {
        let b = try Bench(); defer { b.done() }
        _ = try b.run("secret-run"); #expect(b.cards.last?.showsMascot == true)
        let moving = b.bytes; b.bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        _ = try b.run("secret-run", "--no-mascot", "--format", "png"); #expect(b.cards.last?.showsMascot == false); b.bytes = moving
        _ = try b.run("--no-mascot", "secret-run", "--metric", "branches"); #expect(b.cards.last?.showsMascot == false && b.cards.last?.metric == .branches)
        b.limit(); _ = try b.run("--account", "Secret account", "--no-mascot"); #expect(b.cards.last?.showsMascot == false && b.cards.last?.metric == .usage)
        #expect(replayHelp.contains("--no-mascot") && replayHelp.contains("Mac Agent Helper at the bottom"))
    }
    @Test func anExplicitFileIsNewAndNothingIsReplaced() throws {
        let b = try Bench(); defer { b.done() }
        let a = try b.run("secret-run", "--output", "my (first) replay.GIF"); #expect(a.data?["markdown"]?.string == "![Tokens over time](<\(b.folder.path)/my (first) replay.GIF>)" && a.data?["temporary"] == false && b.left == ["my (first) replay.GIF"])
        let kept = b.folder.appending(path: "kept.gif"), link = b.folder.appending(path: "link.gif"); try Data("mine".utf8).write(to: kept); try FileManager.default.createSymbolicLink(at: link, withDestinationURL: b.folder.appending(path: "nowhere.gif")); b.asked = []
        for name in ["kept.gif", "link.gif"] { #expect { try b.run("secret-run", "--output", name) } throws: { ($0 as? Failure)?.code == .notMet } }
        for name in ["none/replay.gif", "replay", "replay.jpg", "a\nb.gif"] { #expect(throws: Failure.self, "\(name)") { try b.run("secret-run", "--output", name) } }
        #expect(throws: Failure.self) { try b.run("secret-run", "--output", "x.gif", "--format", "png") }
        #expect(b.asked.isEmpty, "said before anything is asked"); #expect(try Data(contentsOf: kept) == Data("mine".utf8) && !FileManager.default.fileExists(atPath: b.folder.appending(path: "nowhere.gif").path))
        // Taken while it was drawn.
        b.fault = ReplayError.fileExists; #expect { try b.run("secret-run", "--output", "late.gif") } throws: { ($0 as? Failure)?.message.contains("Nothing was replaced") == true }
    }
    @Test func aPictureThatFailedIsNeverCalledMade() throws {
        let b = try Bench(); defer { b.done() }
        for e in [ReplayError.noData, ReplayError.tooLarge, ReplayError.encodingFailed, CancellationError(), POSIXError(.ENOSPC)] as [Error] { b.fault = e; #expect(throws: Failure.self, "\(e)") { try b.run("secret-run") } }
        b.fault = nil; b.bytes = Data(); #expect(throws: Failure.self) { try b.run("secret-run") }
        b.bytes = Data("words".utf8); #expect(throws: Failure.self) { try b.run("secret-run") }
        #expect(b.left.isEmpty, "no empty folders either")
    }
    @Test func anAwayOlderOrRefusingHelperIsSaidWithItsOwnCode() throws {
        let b = try Bench(); defer { b.done() }
        for code in [ErrorCode.appDown, .sandboxed] {
            b.refuse = { _ in throw Failure(code, "No helper.") }; #expect(b.code("secret-run") == code)
            b.refuse = { Answer(req: $0.id, outcome: .notDone, error: Failure(code, "No helper.")) }; #expect(b.code("secret-run") == code)
        }
        b.refuse = { $0.verb == "run-line" ? Answer(req: $0.id, outcome: .notDone, error: Failure(.usage, "There is no command called \"run-line\". Nothing was done.")) : nil }; #expect(b.code("secret-run") == .notMet)
        b.refuse = { Answer(req: $0.id, outcome: .notDone, error: Failure(.notYours, "Agents may not read here.")) }; #expect(b.code("secret-run") == .notYours)
        b.refuse = { Answer(req: $0.id, text: "Nothing in it") }; #expect(b.code("secret-run") == .failed)
        b.refuse = { _ in nil }; let one = b.facts[0]; b.facts = []; #expect(b.code("secret-run") == .notFound)
        var two = one; two.mac = "other"; b.facts = [one, two]; #expect(b.code("secret-run") == .ambiguous); b.facts = [one]; b.line = RunLine(); #expect(b.code("secret-run") == .notMet)
        #expect(b.left.isEmpty && b.cards.isEmpty)
    }
    @Test func missingNumbersAndAnOpenChatAreSaid() throws {
        let b = try Bench(); defer { b.done() }; b.facts[0].stop = .open; b.facts[0].usdPartial = true; b.branch?.total.notCounted = 1; b.branch?.total.cost.incomplete = true
        let a = try b.run("secret-run", "--metric", "spend"); #expect(a.outcome == .partial && a.data?["partial"] == true && a.data?["open"] == true && a.text.contains("Tell the user") && a.text.contains("no recorded end") && a.text.contains("an estimate and not a bill"))
    }
    @Test func aLimitHasItsGapsAndItsResets() throws {
        let b = try Bench(); defer { b.done() }; b.limit(); let a = try b.run("--account", "Secret account"), c = try #require(b.cards.last)
        #expect(b.asked.map(\.verb) == ["limit-periods", "series"] && b.asked[1].args["names"] == .array(["usage/claude/secret/week"]) && c.metric == .usage && c.duration == 7000)
        #expect(c.samples.map(\.used) == [40, 90, nil, 5, nil, 20] && c.samples.map(\.reset) == [false, false, false, true, false, false] && c.partial && a.outcome == .partial)
        #expect(!String(decoding: try Wire.encoder().encode(a), as: UTF8.self).lowercased().contains("secret"))
        #expect { try b.run("--account", "x", "--window", "month") } throws: { ($0 as? Failure)?.fix?.contains("\"5h\"") == true }
        // One reading is no line, and a fall that the helper did not note as a reset is not called one.
        b.series[0].points = [.init(at: Self.start, value: 4)]; #expect(b.code("--account", "x") == .notMet)
        let plain = try ReplayCommand.card(Series(id: "s", title: "", unit: "%", points: [.init(at: Self.start, value: 50), .init(at: Self.start + 60, value: 48)]), began: [Self.start]); #expect(!plain.samples.contains(where: \.reset) && !plain.partial)
    }
    @Test func wrongWordsAreRefusedBeforeAnythingIsAsked() throws {
        let b = try Bench(); defer { b.done() }
        for words in [["r", "s"], ["r", "--metric", "cost"], ["r", "--metric", "usage"], ["r", "--format", "mp4"], ["r", "--window", "5h"], ["r", "--range", "7d"], ["r", "--account", "a"], ["--account", "a", "--range", "90d"], ["--account", "a", "--metric", "spend"], ["/etc"], ["r", "--on", "mini"], ["r", "--owner"]] {
            #expect(throws: Failure.self, "\(words)") { try ReplayCommand.answer(["replay"] + words, environment: [:], here: b.folder.path, temporary: b.folder, send: { _, _ in Issue.record("asked"); return Answer(req: "") }) }
        }
        #expect(!Command.verbs.contains("replay") && isRefused(["raw"]), "the helper and other Macs have no such command")
    }
    private func isRefused(_ argv: [String]) -> Bool { (try? Command.parse(argv, environment: [:], input: { Data(#"{"schema":"agentbar/1","id":"r_1","verb":"replay","args":{}}"#.utf8) })) == nil }
    @Test func theHelpSaysHowToShowIt() {
        for w in ["--output", "data.markdown", "T3 Code", "space bar", "never replaced", "sent nowhere"] { #expect(replayHelp.contains(w), "\(w)") }
        #expect(verbPage("replay") == replayHelp && firstPage.contains("\n  replay ") && ReplayCommand.markdown("/a b/<c>.gif", .usage) == "![Limit used over time](</a b/\\<c\\>.gif>)")
    }
    @Test func aRealFileIsMadeFromMadeUpNumbers() throws {
        let b = try Bench(); defer { b.done() }
        let still = try b.run("secret-run", "--format", "png", real: true), path = try #require(still.data?["path"]?.string); #expect(path.hasSuffix(".png") && still.data?["format"] == "png")
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)).starts(with: [0x89, 0x50, 0x4E, 0x47])); let moving = try b.run("secret-run", "--output", "one.gif", real: true); #expect(moving.error == nil && b.left.contains("one.gif"))
        #expect { try b.run("secret-run", "--output", "one.gif", real: true) } throws: { ($0 as? Failure)?.code == .notMet }
    }
}
