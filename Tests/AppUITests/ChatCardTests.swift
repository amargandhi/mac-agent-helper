import Foundation
import Testing
@testable import AppUI
import HelperCore

@Suite @MainActor struct ChatCardTests {
    private func reads(_ path: String) -> ChatReads {
        let m = AppModel(socket: path); m.fleet = FleetSnapshot(me: "pro", macs: [], accounts: [], needs: [], events: [])
        return ChatReads(model: m)
    }

    @Test func anOlderHelperIsTriedOncePerVisit() async throws {
        let path = NSTemporaryDirectory() + "old-card-\(getpid()).s", seen = Seen()
        let server = try TinyHelper(path) { r in
            seen.add(r)
            if r.verb == "job-card" { return Answer(req: r.id, outcome: .notDone, error: Failure(.usage, "There is no command called “job-card”.")) }
            return Answer(req: r.id, data: Wire.value(RunWords(first: "Find it", last: "Found it")))
        }
        defer { server.stop() }
        let r = reads(path), first = RunFact(mac: "pro", run: "a", provider: .codex)
        #expect(await r.loadWords(of: first, now: Date()))
        #expect(await r.loadWords(of: RunFact(mac: "pro", run: "b", provider: .claude), now: Date()))
        #expect(r.words[first.id]?.value.first == "Find it" && r.cards.isEmpty)
        #expect(seen.count("job-card") == 1 && seen.count("run-words") == 2)
        r.rest()
        #expect(await r.loadWords(of: first, now: Date()))
        #expect(seen.count("job-card") == 2)
    }

    @Test func justOneLocalQuestionAndAtMostTwelveAnswers() async throws {
        let path = NSTemporaryDirectory() + "new-card-\(getpid()).s", seen = Seen()
        let server = try TinyHelper(path) { r in
            seen.add(r)
            if r.args["id"] == "pro/refused" { return Answer(req: r.id, outcome: .notDone, error: Failure(.usage, "Refused.")) }
            var c = JobCard(id: r.args["id"]?.string ?? ""); c.words = RunWords(first: "Find it", last: "Found it"); c.gaps = [.shared]
            return Answer(req: r.id, raw: Wire.bytes(c))
        }
        defer { server.stop() }
        let r = reads(path), now = Date(), first = RunFact(mac: "pro", run: "a", provider: .codex)
        #expect(await r.loadWords(of: first, now: now))
        #expect(await r.loadWords(of: first, now: now) == false)
        #expect(await r.loadWords(of: RunFact(mac: "mini", run: "a", provider: .codex), now: now) == false)
        #expect(r.cards[first.id]?.gaps == [.shared] && r.words[first.id]?.value.last == "Found it")
        #expect(seen.count("job-card") == 1)
        #expect(await r.loadWords(of: RunFact(mac: "pro", run: "refused", provider: .codex), now: now) == false)
        #expect(seen.count("run-words") == 0)
        for i in 1...12 { let id = "pro/\(i)"; r.keep(words: RunWords(), of: id, now: now.addingTimeInterval(1), card: JobCard(id: id)) }
        #expect(r.cards.count == 12 && r.words.count == 12 && r.cards[first.id] == nil && r.words[first.id] == nil)
        r.rest(); #expect(r.cards.isEmpty && r.words.isEmpty)
    }

    /// An unchanged answer still cost a question. Count them at the helper.
    @Test func onlyNewLinesOrARecentMissingEndNeedAnotherLook() async throws {
        let path = NSTemporaryDirectory() + "again-card-\(getpid()).s", seen = Seen()
        let server = try TinyHelper(path) { r in
            seen.add(r)
            var c = JobCard(id: r.args["id"]?.string ?? ""); c.words = RunWords(first: "Find it", last: "Found it")
            if c.id == "pro/gap" { c.gaps = [.end] }
            return Answer(req: r.id, raw: Wire.bytes(c))
        }
        defer { server.stop() }
        let r = reads(path), at = Date(timeIntervalSince1970: 1_798_300_800)
        var running = RunFact(mac: "pro", run: "working", provider: .codex, stop: .open)
        running.lastRequest = at - 1
        #expect(await r.loadWords(of: running, now: at))
        running.lastRequest = at + 1
        _ = await r.loadWords(of: running, now: at + 59)
        #expect(seen.count("job-card") == 1)
        _ = await r.loadWords(of: running, now: at + 60)
        #expect(seen.count("job-card") == 2 && r.words[running.id]?.readAt == at + 60)
        _ = await r.loadWords(of: running, now: at + 120)
        #expect(seen.count("job-card") == 2)

        var ended = RunFact(mac: "pro", run: "gap", provider: .claude, stop: .finished)
        ended.lastRequest = at - 3600; ended.ended = at
        #expect(await r.loadWords(of: ended, now: at + 1))
        _ = await r.loadWords(of: ended, now: at + 60)
        #expect(seen.count("job-card") == 3)
        _ = await r.loadWords(of: ended, now: at + 600)
        #expect(seen.count("job-card") == 4 && r.words[ended.id]?.readAt == at + 600)
        // Once more when half an hour is over, since the look may have come after the last question, and then never again.
        for seconds in [1860.0, 1920, 86400] { _ = await r.loadWords(of: ended, now: at + seconds) }
        #expect(seen.count("job-card") == 5 && r.words[ended.id]?.readAt == at + 1860)
        #expect(seen.count("run-words") == 0)
    }

    @Test func aFinishedWholeCardIsLeftAlone() async throws {
        let path = NSTemporaryDirectory() + "whole-card-\(getpid()).s", seen = Seen()
        let server = try TinyHelper(path) { r in
            seen.add(r)
            var c = JobCard(id: "pro/a"); c.words = RunWords(first: "Find it", last: "Found it")
            return Answer(req: r.id, raw: Wire.bytes(c))
        }
        defer { server.stop() }
        let r = reads(path), at = Date()
        var f = RunFact(mac: "pro", run: "a", provider: .codex, stop: .finished); f.ended = at - 1
        #expect(await r.loadWords(of: f, now: at))
        for seconds in [60.0, 600, 1860, 86400] { _ = await r.loadWords(of: f, now: at + seconds) }
        #expect(seen.count("job-card") == 1 && seen.count("run-words") == 0)
    }

    /// A withheld request will not come back by asking for the same lines again.
    @Test func missingWordsAloneDoNotStartAnotherRead() async throws {
        let path = NSTemporaryDirectory() + "quiet-card-\(getpid()).s", seen = Seen()
        let server = try TinyHelper(path) { r in
            seen.add(r)
            var c = JobCard(id: "pro/a"); c.words = RunWords(last: "Found it")
            return Answer(req: r.id, raw: Wire.bytes(c))
        }
        defer { server.stop() }
        let r = reads(path), at = Date()
        var f = RunFact(mac: "pro", run: "a", provider: .codex, stop: .finished); f.ended = at - 3600
        #expect(await r.loadWords(of: f, now: at))
        _ = await r.loadWords(of: f, now: at + 60)
        #expect(seen.count("job-card") == 1 && seen.count("run-words") == 0)
    }

    /// Hold the answer until the second visit to the same row, or until the window has gone.
    @Test(arguments: [false, true]) func oneQuestionAndOnlyAnOpenWindowKeepsTheAnswer(_ close: Bool) async throws {
        let path = NSTemporaryDirectory() + "wait-card-\(getpid())-\(close).s", seen = Seen(), go = DispatchSemaphore(value: 0)
        let server = try TinyHelper(path) { r in
            seen.add(r)
            if seen.count("job-card") == 1 { _ = go.wait(timeout: .now() + 5) }
            var c = JobCard(id: "pro/a"); c.words = RunWords(first: "Find it", last: "Found it")
            return Answer(req: r.id, raw: Wire.bytes(c))
        }
        defer { go.signal(); server.stop() }
        let r = reads(path), f = RunFact(mac: "pro", run: "a", provider: .codex), now = Date()
        let first = Task { await r.loadWords(of: f, now: now) }
        for _ in 0..<200 where seen.count("job-card") == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try #require(seen.count("job-card") == 1)
        if close { r.closed() } else { #expect(await r.loadWords(of: f, now: now) == false) }
        go.signal()
        let changed = await first.value
        #expect(changed == !close)
        #expect(seen.count("job-card") == 1 && seen.count("run-words") == 0)
        if close { #expect(r.cards.isEmpty && r.words.isEmpty) }
        else { #expect(r.cards[f.id]?.id == f.id && r.words[f.id]?.value.last == "Found it") }
    }

    @Test func anotherChatsCardAndWordsAreBothRefused() async throws {
        let path = NSTemporaryDirectory() + "wrong-card-\(getpid()).s", seen = Seen()
        let server = try TinyHelper(path) { r in
            seen.add(r)
            var c = JobCard(id: "pro/b"); c.words = RunWords(first: "Another request")
            return Answer(req: r.id, raw: Wire.bytes(c))
        }
        defer { server.stop() }
        let r = reads(path), f = RunFact(mac: "pro", run: "a", provider: .codex)
        #expect(await r.loadWords(of: f, now: Date()) == false)
        #expect(seen.last("job-card")?.args["id"] == "pro/a" && seen.count("run-words") == 0)
        #expect(r.cards.isEmpty && r.words.isEmpty)
    }

    @Test func theProjectAndRequestComeFirst() throws {
        let s = try String(contentsOf: LanguageTests.root.appending(path: "Sources/AppUI/Dashboard/History/ChatSide.swift"), encoding: .utf8)
        #expect(!s.contains("RatingChips") && !s.contains("chats.rate("))
        var side = s[try #require(s.range(of: "private struct OneSide")).upperBound...]
        for part in ["ProjectPick(", "d.when", "store.hit", "h.chat == d.id", "FoundHere(", "ChatWordsView(", "ChatCardView(", "ChatStoryView(", "Ways(", "d.subs.isEmpty", "ForEach(d.facts)", "Chats.said.first", "Chats.said.last"] {
            let end = try #require(side.range(of: part), "Missing or out of order: \(part)").upperBound; side = side[end...]
        }
    }
    /// The app falls back to English, so a missing translation can only be found in the files themselves.
    @Test func everyCardTextHasTheSamePlacesForValuesInAllThreeLanguages() throws {
        var keys = Set(JobCard.Gap.allCases.map { "Job.gap.\($0.rawValue)" })
        for (_, text) in try LanguageTests.swift() where text.contains("Job.") {
            for match in text.matches(of: #/"(Job(?:\.[A-Za-z0-9_-]+)+)"/#) { keys.insert(String(match.1)) }
        }
        try #require(keys.contains("Job.summary") && keys.contains("Job.gap.unwatched"))
        let english = try LanguageTests.texts(LanguageTests.folder.appending(path: "en-GB.xcstrings"))
        for code in ["en-GB", "zh-Hans", "ja"] {
            let all = try LanguageTests.texts(LanguageTests.folder.appending(path: "\(code).xcstrings"))
            for key in keys {
                let base = try #require(english[key]?[""] ?? english[key]?["other"], "\(key)")
                let forms = try #require(all[key], "\(code) \(key)")
                #expect(!forms.isEmpty, "\(code) \(key)")
                for text in forms.values {
                    #expect(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text != key, "\(code) \(key)")
                    #expect(LanguageTests.marks(text) == LanguageTests.marks(base), "\(code) \(key) \(text)")
                }
            }
        }
    }
    @Test func aMissingCountIsNeverShownAsZero() {
        var c = JobCard(id: "pro/a")
        #expect(CardWords.changes(c).isEmpty)
        c.changes = .init(at: Date(), added: 4)
        #expect(CardWords.changes(c).map(\.value) == [say("Job.added", 4)])
        let last = JobCard.Test(id: 7, at: nil, family: .pytest, result: .unknown)
        #expect(CardWords.test(last).contains(ChatWords.notKnown) && !CardWords.test(last).contains("0"))
        for gap in JobCard.Gap.allCases { let key = "Job.gap.\(gap.rawValue)"; #expect(say(key) != key) }
    }
}
