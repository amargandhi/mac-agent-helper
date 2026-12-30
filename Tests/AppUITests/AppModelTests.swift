import Foundation
import Synchronization
import Testing
import HelperCore
@testable import AppUI

/// A tiny stand-in for the helper: one JSON line in, one out, on a socket in a temp folder.
private final class FakeHelper: @unchecked Sendable {
    let folder = "/tmp/ah-\(UUID().uuidString.prefix(8))"; var path: String { folder + "/s" }; private let fd: Int32
    private let lock = NSLock(); private var log: [Request] = []
    var seen: [Request] { lock.withLock { log } }
    /// `many`: it answers one request while another waits, as the real one does.
    init(many: Bool = false, _ reply: @escaping @Sendable (Request) -> Answer) throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true); fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX); let bytes = Array((folder + "/s").utf8)
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes) }
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0, listen(fd, 8) == 0 else { throw Failure(.failed, "The test socket did not open.") }
        Thread.detachNewThread { [self] in
            while true {
                let c = accept(fd, nil, nil); guard c >= 0 else { return }
                let one: @Sendable () -> Void = { [self] in
                var d = Data(), b = [UInt8](repeating: 0, count: 65536)
                while !d.contains(10) { let n = read(c, &b, b.count); if n <= 0 { break }; d.append(contentsOf: b[0..<n]) }
                if let r = try? Wire.decoder().decode(Request.self, from: d) { lock.withLock { log.append(r) }; TinyHelper.tell(c, (try? Wire.encoder().encode(reply(r))) ?? Data()) }
                close(c)
                }
                if many { Thread.detachNewThread(one) } else { one() }
            }
        }
    }
    func stop() { close(fd); try? FileManager.default.removeItem(atPath: folder) }
}

@Suite @MainActor struct AppModelTests {
    @Test func readsTheFleetAndHistoryThenSaysWhenTheHelperGoes() async throws {
        let h = try FakeHelper { r in
            r.verb == "snapshot" ? Answer(req: r.id, data: Wire.value(PreviewData.fleet(needs: true)))
                : Answer(req: r.id, data: Wire.value([Series(id: "state/pro", title: "", unit: "", points: [SeriesPoint(at: Date(), value: nil)])]))
        }
        let m = AppModel(socket: h.path)
        await m.refresh()
        #expect(m.connection == .live && m.me?.id == "pro" && m.fleet?.macs.count == 3)
        #expect(m.menuBar.action == .backup && m.openNeeds == ["mini/n_8"])
        await m.loadSeries(prefix: "state/", hours: 24)
        #expect(m.series["state/pro"]?.points.first?.value == nil && m.series["state/pro"]?.points.count == 1)
        #expect(h.seen.allSatisfy { $0.caller.isApp })
        h.stop(); await m.refresh()
        #expect(m.menuBar.drawing == .mark(.attention) && m.fleet != nil)   // the old picture stays, marked as old
    }
    /// Cancel is there while a speed test runs. It stops the test, and what then comes back is no error to show.
    @Test func aRunningSpeedTestIsStoppedByCancel() async throws {
        let stopped = DispatchSemaphore(value: 0)
        let h = try FakeHelper(many: true) { r in
            if r.verb == "speed" { return Answer(req: r.id, data: Wire.value(SpeedPlan(kind: .internet, seconds: 12, maxBytes: nil, text: "Uses 1 GB."))) }
            if r.args["stop"] == true { stopped.signal(); return Answer(req: r.id, text: "Stopped.") }
            guard r.verb == "speed-test" else { return Answer(req: r.id) }         // the picture read after a change waits for nothing, and must not take the word that is meant for the test
            _ = stopped.wait(timeout: .now() + 20); return Answer(req: r.id, error: Failure(.failed, "The speed test was stopped."))
        }; defer { h.stop() }
        let s = SettingsStore(model: AppModel(socket: h.path)); await s.askSpeed("", .init(id: "internet", title: "Internet", kind: "internet", to: nil)); #expect(s.speedAsked?.plan?.text == "Uses 1 GB.")
        let run = Task { await s.startSpeed() }; let end = Date() + 10; while !h.seen.contains(where: { $0.verb == "speed-test" }), Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        #expect(s.speedAsked?.isTesting == true); await s.cancelSpeed(); await run.value
        #expect(s.speedAsked == nil && s.problems[SettingsStore.speedKey] == nil && !s.running.contains(SettingsStore.speedKey)); #expect(h.seen.filter { $0.verb == "speed-test" }.map { $0.args["stop"] == true } == [false, true])
    }
    /// macOS ends a process that writes to a socket nobody holds any more, unless that socket or the process says otherwise. A helper that is stopped just then must not take the app with it.
    @Test func aHelperThatHangsUpDoesNotEndTheApp() async throws {
        let ends = "/tmp/ah-\(UUID().uuidString.prefix(8)).s", fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0); var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX); defer { close(fd); unlink(ends) }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: Array(ends.utf8)) }
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }; try #require(ok == 0 && listen(fd, 8) == 0)
        Thread.detachNewThread { for _ in 0..<3 { let c = accept(fd, nil, nil); guard c >= 0 else { return }; close(c) } }
        pipeSignals.store(0, ordering: .sequentiallyConsistent); let was = signal(SIGPIPE) { _ in pipeSignals.add(1, ordering: .sequentiallyConsistent) }; defer { signal(SIGPIPE, was) }        // the usual end, but counted
        let m = AppModel(socket: ends), long = String(repeating: "a", count: 2_000_000)          // more than the socket holds, so it is still being sent when the other end goes
        for _ in 0..<3 { do { try await m.send("clear-need", ["id": .string(long)]); Issue.record("nobody read it") } catch let f as Failure { #expect(f.code == .unconfirmed, "\(f)") } }
        #expect(pipeSignals.load(ordering: .sequentiallyConsistent) == 0)
    }
    /// The stand-in itself: an answer nobody waits for ended the whole test run, many tests later.
    @Test func anAnswerNobodyWaitsForIsDropped() throws {
        for size in [10, 2_000_000] { var p: [Int32] = [0, 0]; try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &p) == 0); close(p[1]); #expect(!TinyHelper.tell(p[0], Data(repeating: 65, count: size))); close(p[0]) }
        var p: [Int32] = [0, 0], b = [UInt8](repeating: 0, count: 8); try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &p) == 0); defer { p.forEach { close($0) } }
        #expect(TinyHelper.tell(p[0], Data("ab".utf8)) && read(p[1], &b, 8) == 3 && Array(b.prefix(3)) == [97, 98, 10])
    }
    @Test func aRefusalReachesTheCallerWithItsFix() async throws {
        let h = try FakeHelper { Answer(req: $0.id, outcome: .notDone, error: Failure(.ownerOnly, "Nothing was changed.", fix: "Ask the owner.")) }
        defer { h.stop() }
        let m = AppModel(socket: h.path)
        do { try await m.send("clear-need", ["id": "n_8"]); Issue.record("expected a refusal") }
        catch { #expect(AppModel.words(error) == "Nothing was changed. Ask the owner.") }
        #expect(m.lastAnswer?.error?.code == .ownerOnly)
    }
    @Test func anUnchangedReplyTouchesNothing() async throws {
        let first = Counter()
        let h = try FakeHelper { r in
            if r.args["since"]?.string == "7" { return Answer(req: r.id, data: .object(["unchanged": .bool(true), "revision": .string("7")])) }
            first.add(); guard case .object(var o) = Wire.value(PreviewData.fleet(needs: false)) else { return Answer(req: r.id) }
            o["revision"] = .string("7"); return Answer(req: r.id, data: .object(o))
        }
        defer { h.stop() }
        let m = AppModel(socket: h.path)
        await m.refresh(); let read = m.readAt, good = m.lastGoodRead
        let touched = Counter()
        withObservationTracking { _ = (m.fleet, m.connection, m.readAt) } onChange: { touched.add() }
        await m.refresh()
        #expect(first.value == 1 && touched.value == 0 && m.readAt == read && m.lastGoodRead! > good!)
    }
    @Test func aSecondHistoryReadAsksOnlyForWhatIsNew() async throws {
        let h = try FakeHelper { r in Answer(req: r.id, data: Wire.value([Series(id: "usage/a/5h", title: "", unit: "%", points: [SeriesPoint(at: Date(), value: 1)])])) }
        defer { h.stop() }
        let m = AppModel(socket: h.path)
        await m.loadSeries(prefix: "usage/a/", hours: 100); await m.loadSeries(prefix: "usage/a/", hours: 100); await m.loadSeries(prefix: "usage/a/", hours: 200)
        let from = h.seen.compactMap { $0.args["from"]?.string.flatMap { try? Date($0, strategy: .iso8601) } }.map { Date().timeIntervalSince($0) / 3600 }
        #expect(from.count == 3 && from[0] > 99 && from[1] < 1 && from[2] > 199)
        await m.loadSeries(prefix: "usage/a/5h", hours: 5); let one = h.seen.last!.args; #expect(one["prefix"] == nil && one["names"] == .array(["usage/a/5h"]))   // by name: no search through every reading
    }
    /// A reply that is not the fleet, and does not say the fleet is unchanged, is not a good read.
    @Test func anEmptyReplyIsUnreadable() async throws {
        let h = try FakeHelper { Answer(req: $0.id, data: .object([:])) }; defer { h.stop() }
        let m = AppModel(socket: h.path); await m.refresh()
        #expect(m.connection != .live && m.lastGoodRead == nil && m.isUnreadable)
    }
    @Test func aChoiceTheHelperRefusesIsPutBack() async throws {
        let h = try FakeHelper { r in r.verb == "catalogue" && r.args["action"] == "set" ? Answer(req: r.id, error: Failure(.failed, "Not saved.")) : Answer(req: r.id) }; defer { h.stop() }
        let m = AppModel(socket: h.path), s = PanelStore(model: m); m.fleet = PanelPreview.busy.store.model.fleet; s.settle(); #expect(s.arrangement == .mac)
        s.arrangement = .account; #expect(s.arrangement == .account); for _ in 0..<200 where s.actions.busy.contains("arrange") { try await Task.sleep(for: .milliseconds(10)) }
        #expect(s.arrangement == .mac && m.panel.group == nil && s.actions.problem["arrange"]?.contains("Not saved") == true)
    }
    /// The answer carries the question that was on show, because the same run may have asked another since.
    @Test func aRequestIsAnsweredWithTheTextThatWasShown() async throws {
        let h = try FakeHelper { r in Answer(req: r.id) }, m = AppModel(socket: h.path), s = PanelStore(model: m)
        m.fleet = FleetSnapshot(me: "pro", macs: [MacSnapshot(id: "pro", title: "Pro")], accounts: [], needs: [NeedItem(id: "n", mac: "pro", text: "Sign in?", by: "claude", ref: nil, createdAt: Date())], events: []); s.settle()
        s.clear(try #require(s.picture.alert?.items.first))
        for _ in 0..<100 where !h.seen.contains(where: { $0.verb == "clear-need" }) { try await Task.sleep(for: .milliseconds(30)) }
        #expect(h.seen.first { $0.verb == "clear-need" }?.args["text"] == "Sign in?")
    }
    /// Undo names the clear by the request that made it, on the Mac it was made on. One cleared before has nothing to undo.
    @Test func aRequestClearedHereCanBePutBack() async throws {
        nonisolated(unsafe) var before = false
        let h = try FakeHelper { r in Answer(req: r.id, data: r.verb == "clear-need" ? .object(["already": .bool(before)]) : nil) }, m = AppModel(socket: h.path), s = PanelStore(model: m); defer { h.stop() }
        let need = NeedItem(id: "n", mac: "air", text: "Sign in?", by: "claude", ref: nil, createdAt: Date())
        m.fleet = FleetSnapshot(me: "pro", macs: [MacSnapshot(id: "pro", title: "Pro"), MacSnapshot(id: "air", title: "Air")], accounts: [], needs: [need], events: []); s.settle()
        let item = try #require(s.picture.alert?.items.first)
        func wait() async throws { for _ in 0..<100 where !s.actions.busy.isEmpty { try await Task.sleep(for: .milliseconds(30)) } }
        s.clear(item); try await wait(); let sent = try #require(h.seen.first { $0.verb == "clear-need" })
        #expect(s.actions.undo == .init(words: PanelWords.cleared, request: sent.id, mac: "air") && s.stops.contains(.undo))
        s.activate(.undo); try await wait(); let back = try #require(h.seen.first { $0.verb == "undo-need" })
        #expect(back.args["id"] == .string(sent.id) && back.args["on"] == "air" && s.actions.undo == nil)
        before = true; s.clear(item); try await wait(); #expect(s.actions.undo?.words == PanelWords.clearedBefore && !s.stops.contains(.undo))
        s.didClose(); #expect(s.actions.undo == nil)
    }
    /// Asking at the moment Keep awake pauses would put a question over the owner's work. Only the switches in Settings ask macOS.
    @Test func onlySettingsAsksToNotify() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        let asks = files.filter { (try? String(contentsOf: $0, encoding: .utf8))?.contains("requestAuthorization") == true }
        #expect(asks.map(\.lastPathComponent) == ["SystemSettings.swift"])
    }
    @Test func aLostReplyIsLookedUpAndNeverSentTwice() async throws {
        let h = try FakeHelper { r in
            r.verb == "snapshot" ? Answer(req: r.id, data: Wire.value(PreviewData.fleet(needs: true)))
                : r.verb == "show" ? Answer(req: r.id, text: "Done.") : Answer(req: r.id, outcome: .unconfirmed, error: Failure(.unconfirmed, "Still working on it.", retry: "look_up_first"))
        }
        defer { h.stop() }
        let m = AppModel(socket: h.path), a = PanelActions(model: m)
        func wait() async throws { for _ in 0..<100 where !a.busy.isEmpty { try await Task.sleep(for: .milliseconds(30)) } }
        a.run("vpn", "vpn", ["action": "on"]); try await wait(); #expect(a.problem["vpn"]?.contains(PanelWords.notConfirmed) == true)
        a.run("vpn", "vpn", ["action": "on"]); try await wait(); #expect(a.problem["vpn"] == nil)
        let sent = h.seen.filter { $0.verb == "vpn" }, asked = h.seen.filter { $0.verb == "show" }
        #expect(sent.count == 1 && asked.count == 1 && asked[0].args["id"]?.string == sent[0].id)
    }
    @Test func theMacThatDidNotDoItIsNamed() async throws {
        let h = try FakeHelper { r in
            r.verb == "snapshot" ? Answer(req: r.id, data: Wire.value(PreviewData.fleet(needs: true)))
                : Answer(req: r.id, outcome: .partial, text: "x", data: .object(["macs": .array([.object(["id": "pro", "outcome": "complete", "error": .null]), .object(["id": "air", "outcome": "unconfirmed", "error": .object(["message": "No reply"])])])]))
        }
        defer { h.stop() }
        let m = AppModel(socket: h.path), a = PanelActions(model: m); await m.refresh()
        a.run("vpn", "vpn", ["action": "on", "on": "all"]); for _ in 0..<100 where !a.busy.isEmpty { try await Task.sleep(for: .milliseconds(30)) }
        #expect(a.problem["vpn"]?.contains("not confirmed · No reply") == true && a.problem["vpn"]?.hasSuffix(PanelWords.notConfirmed) == true)
        a.run("vpn", "vpn", ["action": "on", "on": "all"]); for _ in 0..<100 where !a.busy.isEmpty { try await Task.sleep(for: .milliseconds(30)) }
        let sent = h.seen.filter { $0.verb == "vpn" }; #expect(sent.count == 1 && h.seen.last { $0.verb == "show" }?.args["id"]?.string == sent.first?.id)      // looked up, not done again
    }
    /// A start whose reply was lost does not swallow the click that ends it, and both name this Mac and no other.
    @Test func endingIsNotMistakenForCheckingAStart() async throws {
        let h = try FakeHelper { r in
            r.verb == "snapshot" ? Answer(req: r.id, data: Wire.value(PreviewData.fleet(needs: true)))
                : r.args["action"] == "start" ? Answer(req: r.id, outcome: .unconfirmed, error: Failure(.unconfirmed, "x", retry: "look_up_first")) : r.verb == "show" ? Answer(req: r.id, outcome: .notDone, error: Failure(.notFound, "No record.")) : Answer(req: r.id)
        }
        defer { h.stop() }
        let m = AppModel(socket: h.path), a = PanelActions(model: m); await m.refresh(); let me = try #require(m.me?.id)
        func run(_ x: [String: JSONValue]) async throws { a.run("awake", "awake-set", x); for _ in 0..<100 where !a.busy.isEmpty { try await Task.sleep(for: .milliseconds(30)) } }
        try await run(["action": "start", "preset": true]); try await run(["action": "start", "preset": true]); #expect(a.problem["awake"]?.contains(PanelWords.noRecord) == true)    // no record is not "not done"
        try await run(["action": "end", "id": "s_1"]); #expect(a.problem["awake"] == nil)
        let sent = h.seen.filter { $0.verb == "awake-set" }; #expect(sent.map { $0.args["action"]?.string } == ["start", "end"] && sent.allSatisfy { $0.args["on"]?.string == me && $0.args["on_exact"] == true })
    }
    /// A change that comes while the panel is open, just before it is closed, is still read.
    @Test func closingThePanelDoesNotLoseAChange() async throws {
        let h = try FakeHelper { r in Answer(req: r.id, data: Wire.value(PreviewData.fleet(needs: true))) }; defer { h.stop() }
        let m = AppModel(socket: h.path); m.viewerOpened(isPanel: true)
        func reads() -> Int { h.seen.filter { $0.verb == "snapshot" }.count }
        for _ in 0..<100 where m.connection != .live { try await Task.sleep(for: .milliseconds(20)) }; try await Task.sleep(for: .milliseconds(150))
        let before = reads(); m.nudged(); m.viewerClosed(isPanel: true)
        for _ in 0..<50 where reads() == before { try await Task.sleep(for: .milliseconds(20)) }
        #expect(reads() > before); try await Task.sleep(for: .milliseconds(300)); let after = reads(); try await Task.sleep(for: .milliseconds(400)); #expect(reads() == after)     // and then nothing is read for nobody
    }
    /// Opening the panel does not wake the pages of a window that is behind something else.
    @Test func thePanelIsNotAWindow() {
        let m = AppModel(socket: "/tmp/none"); m.viewerOpened(isPanel: true); #expect(!m.isWatched)
        m.viewerOpened(); #expect(m.isWatched); m.viewerClosed(isPanel: true); #expect(m.isWatched); m.viewerClosed(); #expect(!m.isWatched)
    }
    @Test func theHelpersFolderSaysWhenToLook() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ah-\(UUID().uuidString.prefix(8))"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let seen = Counter(), w = HelperWatch(socket: dir.appending(path: "s").path) { seen.add() }
        #expect(w != nil && HelperWatch(socket: "/no/such/folder/s") {} == nil)
        for i in 0..<3 { try Data([1]).write(to: dir.appending(path: "f\(i)")) }
        for _ in 0..<40 where seen.value == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(seen.value == 1)
        withExtendedLifetime(w) {}
    }
}
/// Refresh as somebody presses it on Overview and Limits, and the paces that the row in the menu bar keeps. Everything is made up and nothing leaves the test.
@Suite @MainActor struct RefreshNowTests {
    /// What the made-up helper knows. Each picture has a revision of its own.
    private final class World: Sendable {
        private let s = Mutex<(used: Double, n: Int)>((90, 0)); let t0 = Date(), gate = DispatchSemaphore(value: 0)
        func use(_ x: Double) { s.withLock { $0.used = x } }
        func picture(_ r: Request) -> Answer {
            let (used, n) = s.withLock { $0.n += 1; return ($0.used, $0.n) }
            return RefreshNowTests.reply(r, RefreshNowTests.fleet([RefreshNowTests.window("5h", used, t0 + 9000)], at: t0 + Double(n)), "r\(n)")
        }
    }
    nonisolated static func window(_ id: String, _ used: Double, _ reset: Date?) -> LimitWindow { LimitWindow(id: id, title: id, usedPercent: used, resetsAt: reset, durationSeconds: id == "5h" ? 18_000 : 604_800) }
    nonisolated static func fleet(_ w: [LimitWindow], _ state: Freshness = .live, at: Date, paces: [LimitPace]? = nil) -> FleetSnapshot {
        var a = AccountUsage(id: "claude/a", provider: .claude, email: "alex@example.com", organisation: "Studio", plan: "Max", displayName: "Studio", signedInOn: ["pro"], limits: Reading(w, state: state, at: at, source: "made up"))
        a.paces = paces
        return FleetSnapshot(me: "pro", macs: [MacSnapshot(id: "pro", title: "Pro", takenAt: at, state: .live)], accounts: [a], needs: [], events: [])
    }
    nonisolated static func reply(_ r: Request, _ f: FleetSnapshot, _ revision: String) -> Answer {
        var v = Wire.value(f); if case .object(var o) = v { o["revision"] = .string(revision); v = .object(o) }; return Answer(req: r.id, data: v)
    }
    private func used(_ m: AppModel) -> Double? { m.fleet?.accounts.first?.limits.value?.first?.usedPercent }
    private nonisolated func isLive(_ r: Request) -> Bool { r.args["require_live"] != nil }
    private func until(_ what: String, _ f: () -> Bool) async throws { for _ in 0..<1000 where !f() { try await Task.sleep(for: .milliseconds(10)) }; try #require(f(), "\(what)") }

    @Test func pressedTwiceItIsOneQuestionAndOrdinaryReadingsGoOnBesideIt() async throws {
        let w = World()
        let h = try FakeHelper(many: true) { r in
            guard r.verb == "now" else { return w.picture(r) }
            _ = w.gate.wait(timeout: .now() + 20); w.use(3); return Answer(req: r.id)
        }; defer { h.stop() }
        let m = AppModel(socket: h.path); await m.refresh(); #expect(used(m) == 90)
        let a = Task { await m.refreshNow() }, b = Task { await m.refreshNow() }
        try await until("the question is on its way") { h.seen.contains(where: isLive) }
        // The helper is still asking around. The page goes on as ever.
        let before = h.seen.filter { $0.verb == "snapshot" }.count; w.use(91); await m.refresh()
        #expect(h.seen.filter { $0.verb == "snapshot" }.count == before + 1 && used(m) == 91 && m.connection == .live)
        w.gate.signal(); await a.value; await b.value
        #expect(used(m) == 3, "what the question brought is on the page when it ends")
        #expect(h.seen.filter(isLive).map(\.verb) == ["now"], "two who press ask once")
        w.gate.signal(); await m.refreshNow(); #expect(h.seen.filter(isLive).count == 2, "and later it is asked anew")
    }
    /// An ordinary reading that began before the answers came holds the old picture. It must not be the last word.
    @Test func aReadingThatWasOnItsWayIsNotTheLastWord() async throws {
        let w = World(), held = Atomic(false)
        let h = try FakeHelper(many: true) { r in
            if r.verb == "now" { w.use(3); return Answer(req: r.id) }
            let p = w.picture(r); if held.exchange(false, ordering: .sequentiallyConsistent) { _ = w.gate.wait(timeout: .now() + 20) }; return p
        }; defer { h.stop() }
        let m = AppModel(socket: h.path); await m.refresh()
        held.store(true, ordering: .sequentiallyConsistent); let slow = Task { await m.refresh() }
        try await until("the slow one is on its way") { h.seen.filter { $0.verb == "snapshot" }.count == 2 }
        let pressed = Task { await m.refreshNow() }; try await until("asked") { h.seen.contains(where: isLive) }
        w.gate.signal(); await slow.value; await pressed.value
        #expect(used(m) == 3 && h.seen.filter { $0.verb == "snapshot" }.count == 3)
    }
    /// The question can fail or be refused while the helper is well. Only an ordinary reading says that the helper is gone.
    @Test func aQuestionThatFailsChangesNothing() async throws {
        let w = World(), h = try FakeHelper(many: true) { r in r.verb == "now" ? Answer(req: r.id, error: Failure(.failed, "Nobody answered.")) : w.picture(r) }
        let m = AppModel(socket: h.path); await m.refresh(); w.use(92); await m.refreshNow()
        #expect(m.connection == .live && !m.isUnreadable && used(m) == 92 && h.seen.filter(isLive).count == 1)
        await m.refreshNow(); #expect(h.seen.filter(isLive).count == 2 && m.connection == .live, "and it can be pressed again")
        h.stop(); await m.refreshNow(); #expect(m.connection != .live && used(m) == 92, "the last picture stays, marked as old")
    }

    @Test(arguments: [DashPart.now, .limits, .tokens, .compare]) func onlyRefreshOnOverviewAndLimitsAsksForNow(part: DashPart) async throws {
        let w = World(), h = try FakeHelper(many: true) { r in
            switch r.verb { case "snapshot": w.picture(r); case "limit-periods": Answer(req: r.id, data: Wire.value(LimitPeriodsPage())); case "limit-facts": Answer(req: r.id, data: .object(["credits": .array([])])); default: Answer(req: r.id, data: .array([])) }
        }; defer { h.stop() }
        let m = AppModel(socket: h.path); await m.refresh(); let s = DashStore(model: m, part: part, defaults: nil); s.seen(true); defer { s.seen(false) }
        func n(_ v: String) -> Int { h.seen.filter { $0.verb == v }.count }
        // What the page and the app do by themselves.
        await s.read(s.reading); await s.reads.loadPeriods(); await s.reads.loadExtras(); await s.read(s.reading); await m.refresh(); await m.refreshAfterChange()
        #expect(!h.seen.contains(where: isLive), "nothing asks for now by itself"); let facts = n("limit-facts"), periods = n("limit-periods"); #expect(facts == 1 && periods == 1)
        let pictures = n("snapshot"); s.retry(); s.retry(); let asks = part == .now || part == .limits
        if asks { try await until("asked") { h.seen.contains(where: isLive) } }
        try await until("read again") { n("snapshot") >= pictures + (asks ? 2 : 1) && (part != .limits || n("limit-facts") > facts) }
        try await Task.sleep(for: .milliseconds(200)); #expect(h.seen.filter(isLive).count == (asks ? 1 : 0))
        await s.read(s.reading); #expect(n("limit-facts") == (part == .limits ? 2 : 1), "Limits reads them once more after Refresh, and is then content for five minutes again")
    }

    // MARK: The paces that are kept

    private func pace(_ id: String, _ code: LimitPace.Code, _ reset: Date?, left: Double, cappedBy: String? = nil) -> LimitPace { var p = LimitPace(windowID: id, code: code, at: Date()); p.resetsAt = reset; p.leftAtReset = left; p.cappedBy = cappedBy; return p }
    private func model(_ w: [LimitWindow], _ p: [LimitPace], at: Date) -> AppModel { let m = AppModel(socket: "/tmp/none"); let f = Self.fleet(w, at: at, paces: p); m.keepPaces(of: f, now: at); m.fleet = Self.fleet(w, at: at); return m }
    private func next(_ m: AppModel, _ w: [LimitWindow], _ state: Freshness = .live, at: Date) { let f = Self.fleet(w, state, at: at); m.keepPaces(of: f, now: at); m.fleet = f }
    private func kept(_ m: AppModel, _ at: Date) -> [String] { (m.paces(at: at)["claude/a"] ?? []).map(\.windowID) }

    @Test func aNewerFigureOfTheSamePeriodLeavesThePace() {
        let t = Date(), r = t + 9000, m = model([Self.window("5h", 60, r)], [pace("5h", .willNotUse, r, left: 20)], at: t)
        for (i, x) in [60.0, 61, 64, 63].enumerated() { next(m, [Self.window("5h", x, r + Double(i))], at: t + 60 * Double(i + 1)); #expect(kept(m, t + 60 * Double(i + 1)) == ["5h"]) }
        // A round without an answer hides it, and the next one shows it again.
        let away = Self.fleet([Self.window("5h", 63, r)], .lastKnown, at: t + 300, paces: [pace("5h", .unknown, nil, left: 0)]); m.keepPaces(of: away, now: t + 300); m.fleet = away; #expect(kept(m, t + 300).isEmpty)
        next(m, [Self.window("5h", 65, r)], at: t + 360); #expect(kept(m, t + 360) == ["5h"])
        #expect(kept(m, t + 899) == ["5h"] && kept(m, t + 900).isEmpty, "a quarter of an hour, as before")
    }
    @Test func aResetAFullLimitAndOneThatIsFreeAgainEndIt() {
        let t = Date(), r = t + 600
        func after(_ p: LimitPace, was: Double, _ w: LimitWindow) -> [String] { let m = model([Self.window("5h", was, r)], [p], at: t); #expect(kept(m, t) == ["5h"]); next(m, [w], at: t + 60); return kept(m, t + 60) }
        let p = pace("5h", .willNotUse, r, left: 12)
        #expect(after(p, was: 80, Self.window("5h", 0, r + 18_000)).isEmpty, "the next period")
        #expect(after(p, was: 80, Self.window("5h", 0, nil)).isEmpty, "a period that has not begun")
        #expect(after(p, was: 80, Self.window("5h", 100, r)).isEmpty, "used up since")
        #expect(after(p, was: 80, Self.window("week", 10, r)).isEmpty, "another limit")
        #expect(after(pace("5h", .usedUp, r, left: 0), was: 100, Self.window("5h", 40, r)).isEmpty, "free again before its reset")
        #expect(after(pace("5h", .usedUp, r, left: 0), was: 100, Self.window("5h", 100, r)) == ["5h"], "still used up")
        var b = p; b.burn = LimitBurn.work(Self.window("5h", 80, r), readAt: t, points: [SeriesPoint(at: t - 600, value: 75)], now: t); #expect(b.burn?.readings.last?.used == 80)
        #expect(after(b, was: 80, Self.window("5h", 0, r)).isEmpty, "a reset that kept its time"); #expect(after(b, was: 80, Self.window("5h", 79, r)) == ["5h"])
    }
    /// A pace that waits for the week says nothing once the week is new.
    @Test func aWeekThatIsNewLetsGoOfWhatItHeldBack() {
        let t = Date(), r = t + 9000, week = t + 60, full = [Self.window("5h", 20, r), Self.window("week", 100, week)]
        let m = model(full, [pace("5h", .willNotUse, r, left: 50, cappedBy: "week"), pace("week", .usedUp, week, left: 0)], at: t); #expect(kept(m, t) == ["5h", "week"])
        next(m, [Self.window("5h", 20, r), Self.window("week", 0, week + 604_800)], at: t + 120); #expect(kept(m, t + 120).isEmpty)
    }
    /// The whole way with no window open: the row shows no pace of the period before, and the next reading that comes anyway asks for the new one, once.
    @Test func theRowShowsNoPaceOfThePeriodBefore() async throws {
        let t = Date(), step = Atomic(0)
        let h = try FakeHelper { r in
            let n = step.load(ordering: .sequentiallyConsistent), new = n >= 2, reset = new ? t + 18_600 : t + 600, w = [Self.window("5h", new ? 1 : [70.0, 74][n], reset)]
            var p = LimitPace(windowID: "5h", code: .willNotUse, at: t); p.resetsAt = reset; p.leftAtReset = new ? 90 : 12
            return Self.reply(r, Self.fleet(w, at: t + Double(n), paces: r.args["pace"] == true ? [p] : nil), "r\(n)")
        }; defer { h.stop() }
        let item = StripItem(.pace, of: "claude/a"), m = AppModel(socket: h.path); m.panel.strip = MenuStrip([item])
        func shown() -> StripReading.Value { m.stripReader().reading(item).value }
        func go(_ n: Int) async { step.store(n, ordering: .sequentiallyConsistent); await m.refresh() }
        await go(0); #expect(shown() == .unused(percent: 12)); await go(1); #expect(shown() == .unused(percent: 12), "a newer figure of the same period")
        await go(2); #expect(shown() == .unknown, "not the 12% of the period before"); await go(3); #expect(shown() == .unused(percent: 90)); await go(4); #expect(shown() == .unused(percent: 90))
        #expect(h.seen.map { $0.args["pace"] == true } == [true, false, false, true, false] && !h.seen.contains(where: isLive))
    }
}
private let pipeSignals = Atomic(0)
private final class Counter: @unchecked Sendable { private let l = NSLock(); private var n = 0; func add() { l.withLock { n += 1 } }; var value: Int { l.withLock { n } } }
