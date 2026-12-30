import Foundation
import Testing
import HelperCore
@testable import AppUI

@MainActor struct VisibleStatusPagesTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func answer(_ id: String, _ state: ProviderState = .working) -> ProviderStatus {
        var s = ProviderStatus(ProviderPage.byID[id]!)
        s.at = start; s.state = state
        return s
    }

    @Test func datesMustBePresentAndLessThanTenMinutesOld() async {
        var now = start
        let pages = StatusPages(clock: { now })
        await pages.look(["claude", "codex"]) { id in self.answer(id, id == "codex" ? .incident : .working) }
        #expect(pages.nextExpiry(["claude"]) == start + 600)
        #expect(pages.note("claude") == say("Status.working"))
        now = start + 599
        #expect(pages.note("codex") == say("Status.incident"))
        now = start + 600
        #expect(pages.note("codex") == nil)
        pages.expire()
        #expect(pages.said.isEmpty)
        now = start
        await pages.look(["claude"]) { self.answer($0) }
        now = start - 1
        #expect(pages.note("claude") == nil)
        pages.expire()
        now = start
        #expect(pages.note("claude") == nil)
        await pages.look(["claude"]) { id in var s = self.answer(id); s.at = nil; return s }
        #expect(pages.note("claude") != say("Status.working"))
    }

    @Test func fastPageAppearsBeforeSlowPageAndOnlySelectedPagesAreAsked() async {
        let pages = StatusPages(clock: { start })
        var calls: [String] = [], busy = 0, peak = 0
        let slow = AsyncStream<Void>.makeStream()
        let run = Task {
            await pages.look(["claude", "codex", "openai", "codex", "antigravity", "invalid", "copilot"]) { id in
                calls.append(id); busy += 1; peak = max(peak, busy)
                defer { busy -= 1 }
                if id == "claude" { for await _ in slow.stream { break } }
                return self.answer(id)
            }
        }
        for _ in 0..<1000 {
            if pages.said["copilot"] != nil && calls.contains("claude") { break }
            await Task.yield()
        }
        #expect(pages.note("claude") == say("Status.checking"))
        #expect(pages.note("codex") == say("Status.working"))
        #expect(pages.said["openai"]?.id == "openai")
        #expect(pages.note("copilot") == say("Status.working"))
        #expect(pages.note("antigravity") == say("Status.part"))
        slow.continuation.finish()
        await run.value
        #expect(calls.sorted() == ["claude", "codex", "copilot"])
        #expect(peak <= 2)
        #expect(pages.note("claude") == say("Status.working"))
    }

    @Test func aMenuJoiningAnAliasWaitsForTheSamePage() async {
        let pages = StatusPages(clock: { start })
        let started = AsyncStream<Void>.makeStream(), release = AsyncStream<Void>.makeStream()
        let card = Task {
            await pages.look(["codex"]) { id in
                started.continuation.finish()
                for await _ in release.stream { break }
                return self.answer(id, .incident)
            }
        }
        for await _ in started.stream { break }
        // The menu enters the read on the main actor before yielding to the release.
        Task { release.continuation.finish() }
        await pages.look(["openai"]) { self.answer($0) }
        #expect(pages.note("openai") == say("Status.incident"))
        await card.value
        #expect(pages.note("codex") == say("Status.incident"))
        #expect(pages.note("codex", enabled: false) == nil)
        #expect(pages.note("antigravity", enabled: false) == say("Status.part"))
    }

    @Test func invalidRepliesCannotKeepAnEarlierSuccess() async {
        let pages = StatusPages(clock: { start })
        await pages.look(["claude"]) { self.answer($0) }
        await pages.look(["claude"]) { _ in self.answer("codex") }
        #expect(pages.note("claude") == say("Status.unknown"))
        await pages.look(["claude"]) { id in var s = self.answer(id); s.page = "https://example.invalid"; return s }
        #expect(pages.note("claude") == say("Status.unknown"))
        await pages.look(["claude"]) { _ in nil }
        #expect(pages.note("claude") == say("Status.unknown"))
    }

    @Test(arguments: [false, true]) func lateReplyCannotPublishAfterCancellationOrOffOn(_ off: Bool) async {
        let pages = StatusPages(clock: { start })
        let started = AsyncStream<Void>.makeStream(), release = AsyncStream<Void>.makeStream()
        let old = Task {
            await pages.look(["claude"]) { id in
                started.continuation.finish()
                for await _ in release.stream { break }
                return self.answer(id)
            }
        }
        for await _ in started.stream { break }
        if off {
            pages.stop()
            await pages.look(["claude"]) { self.answer($0, .incident) }
        } else { old.cancel() }
        release.continuation.finish()
        await old.value
        #expect(pages.note("claude") == (off ? say("Status.incident") : nil))
    }
}
