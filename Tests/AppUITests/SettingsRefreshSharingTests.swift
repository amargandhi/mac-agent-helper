import Foundation
import Synchronization
import Testing
import HelperCore
@testable import AppUI

@Suite @MainActor struct SettingsRefreshSharingTests {
    /// Only acts and fleet snapshots reach the temporary socket. The two reads
    /// below can finish in either order, even after their task was cancelled.
    private final class Requests: Sendable {
        private let verbs = Mutex<[String]>([])
        func count(_ verb: String) -> Int { verbs.withLock { $0.filter { $0 == verb }.count } }
        func helper(failure: Failure? = nil) throws -> TinyHelper {
            let path = NSTemporaryDirectory() + "sr-\(UUID().uuidString.prefix(10)).s"
            try #require(path.utf8.count <= 103)
            let fleet = Wire.value(FleetSnapshot(me: "pro", macs: [MacSnapshot(id: "pro", title: "Pro", state: .live)], accounts: [], needs: [], events: []))
            return try TinyHelper(path) { [self] request in
                verbs.withLock { $0.append(request.verb) }
                switch request.verb {
                case "snapshot": return Answer(req: request.id, data: fleet)
                case "setup-set":
                    if let failure { return Answer(req: request.id, outcome: .notDone, error: failure) }
                    return Answer(req: request.id)
                default: return Answer(req: request.id, outcome: .notDone, error: Failure(.failed, "Unexpected request"))
                }
            }
        }
    }

    @MainActor private final class Reads {
        var version = "before"
        var calls: [String] = []
        var pause: String?
        var held: CheckedContinuation<Void, Never>?
        var failHeld = false
        func answer(_ verb: String, _ args: [String: JSONValue]) async throws -> Answer {
            calls.append(verb)
            let title = version
            if verb == pause {
                pause = nil
                await withCheckedContinuation { held = $0 }
                if failHeld { throw Failure(.usage, "Old helper") }
            }
            if verb == "config" { return Answer(req: verb, data: Wire.value(Config(macID: "pro", macTitle: title))) }
            var report = try #require(SettingsPreview.first.report)
            report.revision = title
            return Answer(req: verb, data: Wire.value(report))
        }
        func release() { held?.resume(); held = nil }
    }

    private func waitFor(_ ready: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !ready(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        try #require(ready())
    }

    @Test func navigationSharesOnlyUnfinishedReads() async throws {
        let requests = Requests(), server = try requests.helper()
        defer { server.stop() }
        let store = SettingsStore(model: AppModel(socket: server.path)), reads = Reads()
        store.readAnswer = reads.answer
        reads.pause = "setup"
        defer { reads.release() }
        let first = Task { await store.loadChoices() }
        try await waitFor { reads.held != nil }
        let page = Task.immediate { @MainActor in await store.reload() }
        let next = Task.immediate { @MainActor in await store.reload() }
        let poll = Task.immediate { @MainActor in await store.loadReport() }
        let other = Task.immediate { @MainActor in await store.catchUp() }
        first.cancel()
        reads.release()
        await first.value; await page.value; await next.value; await poll.value; await other.value
        #expect(reads.calls == ["config", "setup"])
        #expect(requests.count("snapshot") == 1)
        reads.version = "later"
        await store.reload()
        #expect(store.config?.macTitle == "later" && store.report?.revision == "later")
        #expect(requests.count("snapshot") == 2)
    }

    @Test(arguments: ["config", "setup"])
    func latePageCannotUndoSave(_ delayed: String) async throws {
        let requests = Requests(), server = try requests.helper()
        defer { server.stop() }
        let store = SettingsStore(model: AppModel(socket: server.path)), reads = Reads()
        store.readAnswer = reads.answer
        reads.pause = delayed
        defer { reads.release() }
        let old = Task { await store.reload() }
        try await waitFor { reads.held != nil }
        reads.version = "saved"
        let save = Task { await store.choose(["notify.on": true]) }
        try await waitFor { store.model.connection == .live && store.report?.revision == "saved" }
        reads.release()
        #expect(await save.value)
        await old.value
        #expect(store.config?.macTitle == "saved" && store.report?.revision == "saved")
        #expect(store.configProblem == nil && store.reportProblem == nil)
        #expect(requests.count("setup-set") == 1 && requests.count("snapshot") == 1)
        #expect(reads.calls == (delayed == "config" ? ["config", "config", "setup"] : ["config", "setup", "config", "setup"]))
    }

    @Test func pageDuringSaveSharesEvenAFinishedSnapshot() async throws {
        let requests = Requests(), server = try requests.helper()
        defer { server.stop() }
        let store = SettingsStore(model: AppModel(socket: server.path)), reads = Reads()
        store.readAnswer = reads.answer
        reads.pause = "config"
        defer { reads.release() }
        let saving = Task { await store.choose(["notify.on": true]) }
        try await waitFor { reads.held != nil && store.model.connection == .live }
        let page = Task.immediate { @MainActor in await store.reload() }
        reads.release()
        #expect(await saving.value)
        await page.value
        #expect(requests.count("snapshot") == 1 && reads.calls == ["config", "setup"])
    }

    @Test func aSecondConfirmationNeedsANewerRevision() async throws {
        let requests = Requests(), server = try requests.helper()
        defer { server.stop() }
        let store = SettingsStore(model: AppModel(socket: server.path)), reads = Reads()
        store.readAnswer = reads.answer
        reads.pause = "setup"; reads.version = "first"
        defer { reads.release() }
        let first = Task { await store.choose(["notify.on": true]) }
        try await waitFor { reads.held != nil && store.model.connection == .live }
        reads.version = "second"
        let second = Task { await store.choose(["notify.sound": true]) }
        try await waitFor { store.report?.revision == "second" && requests.count("snapshot") == 2 }
        reads.release()
        #expect(await first.value)
        #expect(await second.value)
        #expect(store.config?.macTitle == "second" && store.report?.revision == "second")
        #expect(requests.count("setup-set") == 2 && reads.calls == ["config", "setup", "config", "setup"])
    }

    @Test(arguments: [ErrorCode.notMet, .unconfirmed])
    func refusedEditRereadsWithoutRepeatingIt(_ code: ErrorCode) async throws {
        let requests = Requests(), server = try requests.helper(failure: Failure(code, "Check first"))
        defer { server.stop() }
        let store = SettingsStore(model: AppModel(socket: server.path)), reads = Reads()
        store.readAnswer = reads.answer
        reads.pause = "setup"; reads.failHeld = true
        defer { reads.release() }
        let old = Task { await store.loadReport() }
        try await waitFor { reads.held != nil }
        reads.version = "agent"
        let edit = Task { await store.change("history.providers") { _ in .array(["codex"]) } }
        try await waitFor { store.report?.revision == "agent" }
        reads.release()
        await old.value
        #expect(await !edit.value)
        #expect(requests.count("setup-set") == 1)
        #expect(store.problems[SettingsStore.key("history.providers")]?.code == code)
        #expect(store.report?.revision == "agent" && !store.isOlder && store.reportProblem == nil)
        #expect(reads.calls == ["setup", "setup"])
    }
}
