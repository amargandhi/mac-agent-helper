import Darwin
import Foundation
import Testing
import HelperCore
import HelperLink

@Suite struct LinkTests {
    @Test func anotherSocketNameKeepsTheSameSignal() {
        let home = FileManager.default.temporaryDirectory.appending(path: "Helper test", directoryHint: .isDirectory)
        let usual = Endpoint(home: home), path = home.appending(path: "other").path, other = Endpoint(socket: path)
        #expect(usual.socket.path == home.path + "/s")
        #expect(usual.signal.path == home.path + "/signals/icon.json")
        #expect(other.socket.path == path && other.home.path == home.path)
        #expect(other.signal == usual.signal)
    }
}

private func home() -> URL { URL(fileURLWithPath: "/tmp/ahl-" + UUID().uuidString.prefix(10), isDirectory: true) }
private func line(_ a: Answer) -> Data { Wire.bytes(a) + [10] }
private func summary(_ n: Int = 1) -> JSONValue {
    .object(["link": 1, "extra": true, "revision": .string("v\(n)"), "me": "m",
             "macs": .array([.object(["id": "m", "title": "Mini", "takenAt": "2026-12-28T00:00:00Z", "state": "new", "health": "later"])]),
             "allowances": .array([]), "needs": .object(["pending": .number(Double(n)), "snoozed": 0, "lastKnown": 0, "silent": .array([])])])
}
private let features = JSONValue.object(["link": Wire.value(Capabilities(major: 1, minor: 0, features: ["summary", "needs.snooze", "future"], limits: [:]))])
private let fleet = FleetSnapshot(me: "m", macs: [MacSnapshot(id: "m", title: "Mini", takenAt: Date(timeIntervalSince1970: 123))], accounts: [], needs: [], events: [])

private final class Requests: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [Request] = [], stopped = false, sockets = 0
    var all: [Request] { lock.withLock { seen } }
    var connections: Int { lock.withLock { sockets } }
    func connected() { lock.withLock { sockets += 1 } }
    @discardableResult func add(_ r: Request) -> Int { lock.withLock { seen.append(r); return seen.count } }
    func stop() { lock.withLock { stopped = true } }
    var ending: Bool { lock.withLock { stopped } }
}

/// Accept the process checks too. They close the socket without asking a question.
private final class Helper {
    let endpoint: Endpoint, log = Requests()
    private let ended = DispatchGroup()
    init(_ folder: URL = home(), answer: @escaping @Sendable (Request) -> Data) throws {
        endpoint = Endpoint(home: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = endpoint.socket.path, l = socket(AF_UNIX, SOCK_STREAM, 0)
        var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &a.sun_path) { p in path.utf8CString.withUnsafeBytes { p.copyMemory(from: $0) } }
        let rc = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(l, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard rc == 0, listen(l, 16) == 0 else { close(l); throw Failure(.failed, "Could not listen.") }
        ended.enter()
        Thread.detachNewThread { [log, ended] in
            defer { close(l); unlink(path); ended.leave() }
            while !log.ending {
                var p = pollfd(fd: l, events: Int16(POLLIN), revents: 0)
                guard poll(&p, 1, 50) > 0 else { continue }
                let fd = accept(l, nil, nil); guard fd >= 0 else { continue }
                defer { close(fd) }
                log.connected()
                var on: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
                var d = Data(), b = [UInt8](repeating: 0, count: 4096)
                while d.last != 10 { let n = read(fd, &b, b.count); if n <= 0 { break }; d.append(contentsOf: b[0..<n]) }
                guard let r = try? Wire.decoder().decode(Request.self, from: d) else { continue }
                log.add(r)
                let out = answer(r)
                out.withUnsafeBytes { bytes in
                    var i = 0
                    while i < bytes.count { let n = write(fd, bytes.baseAddress! + i, bytes.count - i); if n <= 0 { break }; i += n }
                }
            }
        }
    }
    func stop() { log.stop(); ended.wait() }
    func done() { stop(); try? FileManager.default.removeItem(at: endpoint.home) }
}

extension LinkTests {
    @Test func fleetAndSeriesOnTheWire() async throws {
        let from = Date(timeIntervalSince1970: 100), to = from.addingTimeInterval(60)
        var s = Series(id: "cpu/m", title: "m", unit: "%", points: [.init(at: from, value: nil), .init(at: to, value: 45)])
        s.gaps = [.init(from: from, to: to, why: .late, part: "host")]
        let records = Wire.value([s])
        guard case .object(var fields) = Wire.value(fleet) else { Issue.record("No fleet"); return }
        fields["revision"] = "r1"; let marked = JSONValue.object(fields)
        let h = try Helper { r in line(Answer(req: r.id, data: r.verb == "series" ? records : marked)) }; defer { h.done() }
        let c = Client.app(h.endpoint.socket.path), expected = try Wire.decode(FleetReply.self, from: marked)
        for viewing in [true, false] {
            let picture = try await c.read(.fleet(pace: viewing, background: !viewing))
            #expect(Wire.bytes(picture.value) == Wire.bytes(expected.fleet))
            #expect(picture.revision?.text == expected.revision)
            var args: [String: JSONValue] = ["scope": "fleet", "since": "none"]
            if viewing { args["pace"] = true } else { args["background"] = true }
            let app = Request(id: picture.id, verb: "snapshot", args: args, caller: Caller(agent: "owner", pid: getpid(), proof: "owner", isApp: true))
            #expect(Wire.bytes(h.log.all.last) == Wire.bytes(app))
        }
        let small = try await c.read(Query<[Recording]>.series(names: [s.id], from: from, to: to))
        let big = try await c.read(Query<[Series]>.series(prefix: "cpu/", from: from, to: to))
        #expect(Wire.value(small.value) == records && Wire.value(big.value) == records)
        #expect(h.log.all[2].args["names"] == .array(["cpu/m"]) && h.log.all[3].args["prefix"] == "cpu/")
    }

    @Test func mergingMatchesTheAppsWindow() throws {
        var big = LiveWindow(mac: "m"), small = LiveReadings(mac: "m"), t = 100000.0
        var seed: UInt64 = 123
        func draw(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1; return Int((seed >> 32) % UInt64(n)) }
        func copy(_ w: LiveWindow) throws -> LiveReadings { try Wire.decoder().decode(LiveReadings.self, from: Wire.bytes(w)) }
        for i in 1...2000 {
            if i % 149 == 0 { t -= 120 }; if i % 191 == 0 { t += 700 }
            var part = LiveWindow(mac: i % 127 == 0 ? "other" : "m")
            for _ in 0..<draw(5) {
                t += Double(draw(10)) / 4
                var p = LivePoint(at: Date(timeIntervalSince1970: t), cpu: Double(draw(101)), memory: nil, gpu: 42, working: draw(5))
                p.step = 2; p.down = draw(100); p.up = draw(100)
                let d = LiveDetail([], connection: nil, drives: [.init(id: "d", free: Int64(draw(3)) * 100_000_000)])
                part.add(p, detail: draw(4) == 0 ? d : nil)
            }
            if i % 211 == 0 { part.reset = true }
            if i % 263 == 0 { part.lastKnownAt = t }
            part.every = draw(7) + 2; part.stale = draw(3) == 1; part.spacing = [1, 2]; part.retryAfter = draw(5)
            big.merge(part); small.merge(try copy(part))
            let expected = try copy(big)
            try #require(small == expected && small.cursor == big.cursor, "Step \(i)")
        }
    }

    @Test func olderHelperAndFeatureGate() async throws {
        let h = try Helper { line(Answer(req: $0.id, data: Wire.value(fleet))) }; defer { h.done() }
        let c = Client(endpoint: h.endpoint)
        #expect(try await c.capabilities() == .older)
        let before = h.log.connections
        await #expect(throws: Problem.missing("future.act")) { try await c.perform(Action<Snoozed>("future", [:], feature: "future.act"), id: Client.newID()) }
        #expect(h.log.connections - before == 0)
        let pic = try await c.read(.fleet(pace: false, background: true))
        #expect(pic.revision == nil && pic.value?.me == "m")
        await #expect(throws: Problem.missing("summary")) { try await c.read(.summary) }
        #expect(try await c.capabilities() == .older)
        #expect(h.log.all.filter { $0.args["link"] == "features" }.count == 2)
    }

    @Test func newHelperAndFacts() async throws {
        let h = try Helper { r in
            let facts = [Fact(what: "a", id: "1", state: .lastKnown, health: .ok, ageSeconds: 2, src: "a"),
                         Fact(what: "b", id: "2", state: .unknown, health: .warning, ageSeconds: nil, src: "b")]
            return line(Answer(req: r.id, facts: facts, data: r.args["link"] == "features" ? features : summary()))
        }; defer { h.done() }
        #expect(try await Client(endpoint: h.endpoint).capabilities().has("future"))
        let a = try await Client(endpoint: h.endpoint).read(.summary)
        #expect(a.freshness == .unknown && a.health == .warning && a.ageSeconds == nil && a.source == "helper")
        #expect(a.value?.macs.first?.state == .unknown && a.value?.macs.first?.health == .unknown)
        #expect(a.revision?.text == "v1" && !a.isUnchanged)
        let r = try #require(h.log.all.last)
        #expect(r.caller.agent == "unknown" && r.caller.pid == getpid() && r.caller.proof == "claimed" && !r.caller.isApp)
        #expect(r.args == ["scope": "fleet", "background": true, "link": "summary", "since": "none"])
        let b = Reply(Answer(req: "r", facts: [2, 4].map { Fact(what: "a", id: "a", state: .lastKnown, health: .ok, ageSeconds: $0, src: "same") }), value: 4)
        #expect(b.ageSeconds == 4 && b.source == "same" && b.health == .ok && b.freshness == .lastKnown)
        #expect(try Wire.decode(Retry.self, from: "later") == .no)
        #expect(try Wire.decode(Reason.self, from: "later").rawValue == "later")
        #expect(Wire.value(Remedy.lookUp) == "look_up")
    }

    @Test func lostOrRefused() async throws {
        let h = try Helper { r in
            if r.args["link"] == "features" { return line(Answer(req: r.id, data: features)) }
            switch r.args["id"]?.string {
            case "early": return line(Answer(req: "", outcome: .notDone, error: Failure(.usage, "Too big.")))
            case "owner": return line(Answer(req: r.id, outcome: .notDone, error: Failure(.ownerOnly, "Only the owner.")))
            case "wrong": return line(Answer(req: "r_other"))
            case "bad": return line(Answer(req: r.id, data: .object(["wrong": true])))
            default: return Data()
            }
        }; defer { h.done() }
        let c = Client(endpoint: h.endpoint)
        await #expect(throws: Problem(.usage, .badID)) { try await c.perform(.snooze(need: "x", text: nil, minutes: 1), id: "-bad") }
        #expect(h.log.connections == 0)
        let a = try await c.perform(.snooze(need: "early", text: nil, minutes: 7), id: "r1")
        #expect(a.id == "r1" && a.problem?.code == .usage && a.outcome == .notDone && a.value == nil)
        #expect(h.log.all.last?.args == ["id": "early", "minutes": 7])
        let b = try await c.perform(.snooze(need: "owner", text: "Which Mac?", on: "mini", minutes: 7), id: "r2")
        #expect(b.problem?.reason == .refused && b.problem?.remedy == .askOwner && b.problem?.said == "Only the owner.")
        #expect(h.log.all.last?.args == ["on": "mini", "on_exact": true, "id": "owner", "text": "Which Mac?", "minutes": 7])
        #expect(Action<Snoozed>.snooze(need: "n", text: nil, on: "all", minutes: 7).args == ["on": "all", "id": "n", "minutes": 7])
        for id in ["wrong", "lost", "bad"] {
            let p = Problem(.unconfirmed, .unknownOutcome, parameters: ["request": id], remedy: .lookUp, retry: .lookUpFirst)
            await #expect(throws: p) { try await c.perform(.snooze(need: id, text: nil, minutes: 7), id: id) }
        }
        await #expect(throws: Problem(.failed, .replyLost, remedy: .tryAgain, retry: .safe)) { try await c.read(.summary) }
        await #expect(throws: Problem(.unconfirmed, .unknownOutcome, parameters: ["request": "lost"], remedy: .lookUp, retry: .lookUpFirst)) { try await c.read(.request("lost")) }
    }

    @Test(arguments: [false, true], [false, true]) func unconfirmedAlwaysNeedsALookup(error: Bool, data: Bool) async throws {
        let value = JSONValue.object(["id": "n", "snoozedUntil": "2026-12-28T00:00:00Z"])
        let c = Client(endpoint: Endpoint(home: home()), reader: { r, _, act in
            #expect(act)
            return line(Answer(req: r.id, outcome: .unconfirmed, data: data ? value : nil, error: error ? Failure(.failed, "Later.", retry: "safe") : nil))
        })
        let a = try await c.perform(.snooze(need: "n", text: "Which Mac?", minutes: 7), id: "act")
        #expect(a.outcome == .unconfirmed && Wire.value(a.value) == (data ? value : .null))
        #expect(a.problem == Problem(.unconfirmed, .unknownOutcome, parameters: ["request": "act"], remedy: .lookUp, retry: .lookUpFirst))
    }

    @Test func receipts() async throws {
        let h = try Helper { r in
            let id = r.args["id"]!.string!, prefix = "Request \(id) (label, earlier)"
            switch id {
            case "a": return line(Answer(req: r.id, text: prefix))
            case "b": return line(Answer(req: r.id, outcome: .notDone, text: prefix, error: Failure(.notFound, "No drive.")))
            case "c": return line(Answer(req: r.id, outcome: .unconfirmed, error: Failure(.unconfirmed, "Still running.")))
            default: return line(Answer(req: r.id, outcome: .notDone, text: "Request other (label, earlier)", error: Failure(.notFound, "No record.")))
            }
        }; defer { h.done() }
        let c = Client(endpoint: h.endpoint)
        for (id, state) in [("a", RequestState.State.done), ("b", .refused), ("c", .unknown), ("d", .noRecord)] {
            let a = try await c.read(.request(id))
            #expect(a.problem == nil && a.value?.state == state && a.value?.id == id)
            #expect(a.value?.problem?.code == (id == "b" ? .notFound : nil))
        }
    }
}

private func waitFor(_ condition: () async -> Bool) async throws -> Bool {
    let end = ContinuousClock.now + .seconds(15)
    while !(await condition()) {
        if ContinuousClock.now >= end { return false }
        try await Task.sleep(for: .milliseconds(5))
    }
    return true
}

private actor Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var open = false
    func wait() async { if !open { await withCheckedContinuation { waiters.append($0) } } }
    func release() { open = true; for w in waiters { w.resume() }; waiters = [] }
}

/// Time moves only when the feed asks to wait. Stop just before the boundary so a minute means [0, 60).
private final class Steps: @unchecked Sendable {
    private let lock = NSLock(), limit: Double
    private var time = 0.0, pauses: [Double] = []
    init(_ limit: Double) { self.limit = limit }
    var now: Double { lock.withLock { time } }
    var delays: [Double] { lock.withLock { pauses } }
    func advance(_ by: Double) { lock.withLock { time += by } }
    func sleep(_ seconds: Double) async throws {
        let stop = lock.withLock {
            pauses.append(seconds); time += seconds; return time >= limit || pauses.count > 1100
        }
        if stop {
            // Park at the end of the test minute until the feed cancels its timer.
            let (stream, end) = AsyncStream<Void>.makeStream()
            defer { end.finish() }
            for await _ in stream {}
            try Task.checkCancellation()
        }
    }
    func client(_ folder: URL = home(), reader: Transport.Reader? = nil) -> Client {
        Client(endpoint: Endpoint(home: folder), reader: reader, now: { self.now }, sleep: { try await self.sleep($0) })
    }
}

extension LinkTests {
    @Test func capabilitiesExpireAndAReadCanForgetThem() async throws {
        let clock = Steps(100), log = Requests()
        let c = clock.client { r, _, act in
            #expect(!act); log.add(r)
            return line(Answer(req: r.id, data: r.args["link"] == "features" ? features : .object(["link": 1])))
        }
        _ = try await c.capabilities(); clock.advance(59); _ = try await c.capabilities()
        #expect(log.all.count == 1)
        clock.advance(1); _ = try await c.capabilities()
        #expect(log.all.count == 2)
        await #expect(throws: Problem.unreadable) { try await c.read(.summary) }
        _ = try await c.capabilities()
        #expect(log.all.count == 4)
    }

    @Test(.timeLimit(.minutes(1))) func reconnectGivesOneProblemThenAWholePicture() async throws {
        let folder = home(), file = folder.appending(path: "signals")
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let first = try Helper(folder) { line(Answer(req: $0.id, data: summary())) }
        defer { first.done() }
        let clock = Steps(1), c = clock.client(folder)
        var it = c.changes(.summary).makeAsyncIterator()
        let good = try #require(try await it.next())
        try #require(try await waitFor { clock.delays.count == 1 })
        first.stop()
        await c.hub.signal()
        let down = try #require(try await it.next())
        try #require(try await waitFor { clock.delays.count == 2 })
        #expect(down.problem?.reason == .helperMissing && down.freshness == .lastKnown && down.value == good.value && down.revision == nil)
        await c.hub.signal()
        try #require(try await waitFor { clock.delays.count == 3 })
        #expect(await c.hub.picturesGiven == 2)
        let back = try Helper(folder) { line(Answer(req: $0.id, data: summary())) }; defer { back.stop() }
        await c.hub.signal()
        let next = try #require(try await it.next())
        #expect(next.value == good.value && next.problem == nil && next.freshness == .live)
        #expect(back.log.all.first?.args["since"] == "none")
    }

    @Test(.timeLimit(.minutes(1))) func oneWatchAndOneReadForTwoListeners() async throws {
        let folder = home(), file = Endpoint(home: folder).signal
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = Requests(), gate = Gate()
        let c = Client(endpoint: Endpoint(home: folder), reader: { r, _, _ in
            let n = log.add(r)
            if n == 2 { await gate.wait() }
            return line(Answer(req: r.id, data: summary(n)))
        })
        let other = c
        let a = Task { for try await _ in c.changes(.summary) {} }
        defer { a.cancel() }
        try #require(try await waitFor { await c.hub.picturesGiven == 1 })
        let b = Task { for try await _ in other.changes(.summary) {} }
        defer { b.cancel() }
        try #require(try await waitFor { await c.hub.picturesGiven == 2 })
        #expect(log.all.count == 1)
        try Data("change".utf8).write(to: file, options: .atomic)
        try #require(try await waitFor { log.all.count == 2 })
        for _ in 0..<100 { await c.hub.signal() }
        await gate.release()
        try #require(try await waitFor { await c.hub.picturesGiven == 6 })
        #expect(log.all.map { $0.args["since"]?.string } == ["none", "v1", "v2"])
        #expect(await c.hub.mostUnderWay == 1)
        a.cancel(); b.cancel(); _ = try await a.value; _ = try await b.value
        try #require(try await waitFor { await !c.hub.watching })
        try Data("after".utf8).write(to: file, options: .atomic)
        try await Task.sleep(for: .milliseconds(300))
        #expect(log.all.count == 3)
        #expect(await c.hub.picturesGiven == 6)
    }

    @Test(.timeLimit(.minutes(1))) func noOverlapAcrossGenerations() async throws {
        let log = Requests(), gate = Gate()
        let c = Steps(1).client { r, _, _ in
            let n = log.add(r)
            if n == 1 { await gate.wait() }
            return line(Answer(req: r.id, data: summary(n)))
        }
        let old = Task { for try await _ in c.changes(.summary) {} }
        try #require(try await waitFor { log.all.count == 1 })
        old.cancel(); _ = try await old.value
        try #require(try await waitFor { await c.hub.subscribers == 0 })
        let new = Task { () async throws -> Int? in
            for try await reply in c.changes(.summary) { return reply.value?.needs.pending }
            return nil
        }
        try #require(try await waitFor { await c.hub.subscribers == 1 })
        #expect(log.all.count == 1)
        await gate.release()
        #expect(try await new.value == 2)
        try #require(try await waitFor { await c.hub.subscribers == 0 })
        #expect(await c.hub.mostUnderWay == 1)
        #expect(await c.hub.picturesGiven == 1)
    }

    @Test func fallbackPaces() async throws {
        func check<T>(_ q: Query<T>, _ seconds: Double, _ data: JSONValue) async throws {
            let clock = Steps(60)
            let c = clock.client { r, _, _ in line(Answer(req: r.id, data: data)) }
            var stream: AsyncThrowingStream<Reply<T>, Error>? = c.changes(q)
            try #require(try await waitFor { clock.now >= 60 })
            #expect(await c.hub.readsBegun == Int(60 / seconds))
            #expect(clock.delays.allSatisfy { $0 == seconds })
            withExtendedLifetime(stream) {}; stream = nil
            try #require(try await waitFor { await c.hub.subscribers == 0 })
        }
        try await check(.fleet(pace: true, background: false), 3, Wire.value(fleet))
        try await check(.fleet(pace: false, background: true), 20, Wire.value(fleet))
        try await check(.summary, 20, summary())
        try await check(.icon, 20, .null)
        try await check(Query<[Recording]>.series(prefix: "x/", from: .distantPast, to: .now), 60, .array([]))
    }

    @Test(.timeLimit(.minutes(1))) func signalsAloneCannotReportACrash() async throws {
        let folder = home(), clock = Steps(60)
        try FileManager.default.createDirectory(at: folder.appending(path: "signals"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let c = clock.client(folder) { r, _, _ in line(Answer(req: r.id, data: Wire.value(fleet))) }
        let stream = c.changes(.fleet(pace: false, background: true))
        defer { withExtendedLifetime(stream) {} }
        try #require(try await waitFor { clock.now >= 60 })
        #expect(clock.delays == [20, 20, 20])
        #expect(await c.hub.readsBegun == 3)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func replacingTheWatchWakesEachFeedOnce(bySignal: Bool) async throws {
        let h = try Helper { _ in Data() }; defer { h.done() }
        let fm = FileManager.default, signals = h.endpoint.signal.deletingLastPathComponent(), next = h.endpoint.home.appending(path: "next")
        for dir in [signals, next] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Wire.bytes(IconSignal(macs: [], storage: dir == next, needs: [])).write(to: dir.appending(path: "icon.json"))
        }
        let clock = Steps(1), log = Requests()
        let c = clock.client(h.endpoint.home) { r, _, _ in
            if r.args["link"] == "summary" { return line(Answer(req: r.id, data: summary())) }
            var f = fleet; f.me = "m\(log.add(r))"
            return line(Answer(req: r.id, data: Wire.value(f)))
        }
        var icon = c.changes(.icon).makeAsyncIterator(), background = c.changes(.fleet(pace: false, background: true)).makeAsyncIterator()
        #expect(try await icon.next()?.value?.storage == false)
        #expect(try await background.next()?.value?.me == "m1")
        let old = try #require(await c.hub.watch)
        #expect(old.follows && clock.delays.isEmpty)
        try fm.moveItem(at: signals, to: h.endpoint.home.appending(path: "old"))
        try fm.moveItem(at: next, to: signals)
        try #require(try await waitFor { old.isGone })
        if !bySignal {
            var other = c.changes(.summary).makeAsyncIterator()
            #expect(try await other.next()?.value?.me == "m")
        }
        try #require(try await waitFor { await c.hub.picturesGiven >= (bySignal ? 4 : 5) })
        #expect(try await icon.next()?.value?.storage == true)
        #expect(try await background.next()?.value?.me == "m2")
        try await Task.sleep(for: .milliseconds(300))
        #expect(await c.hub.readsBegun == (bySignal ? 4 : 5))
        #expect(clock.delays.allSatisfy { $0 == 15 })
    }

    @Test(.timeLimit(.minutes(1))) func missingIconGetsThreeRetries() async throws {
        let h = try Helper { _ in Data() }; defer { h.done() }
        let clock = Steps(12), c = clock.client(h.endpoint.home)
        do {
            for try await a in c.changes(.icon) { #expect(a.problem == Problem.missing("icon") && a.value == nil) }
            Issue.record("The missing icon was never reported.")
        } catch let p as Problem { #expect(p == Problem.missing("icon")) }
        #expect(clock.delays == [3, 3, 3])
        #expect(await c.hub.readsBegun == 4)
        #expect(await c.hub.picturesGiven == 1)
    }

    @Test(.timeLimit(.minutes(1))) func iconRequiresAProcessAndAFile() async throws {
        let h = try Helper { _ in Data() }; defer { h.done() }
        let c = Client(endpoint: h.endpoint)
        await #expect(throws: Problem.missing("icon")) { try await c.read(.icon) }
        var stream = c.changes(.icon).makeAsyncIterator()
        #expect(try await stream.next()?.problem == Problem.missing("icon"))
        try FileManager.default.createDirectory(at: h.endpoint.signal.deletingLastPathComponent(), withIntermediateDirectories: true)
        let i = IconSignal(macs: [.init(id: "a", state: .live, busy: true)], storage: true, needs: ["n"])
        try Wire.bytes(i).write(to: h.endpoint.signal)
        let a = try await c.read(.icon)
        #expect(a.value?.macs.first?.busy == true && a.value?.needs == ["n"] && a.value?.storage == true)
        #expect(try await stream.next()?.value == a.value)
        h.stop()
        await #expect(throws: Problem(.appDown, .helperMissing, remedy: .openHelper, retry: .safe)) { try await c.read(.icon) }
        #expect(h.log.all.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func lastPictureIncludesTheWholeLiveWindow() async throws {
        let clock = Steps(500), log = Requests()
        let c = clock.client { r, timeout, act in
            let n = log.add(r)
            #expect(timeout == 9 && !act && r.args["on"] == "mini")
            #expect(r.args["wait"]?.bool == (n > 1) && r.args["after"]?.double == (n > 1 ? Double(n - 1) : nil))
            var w = LiveWindow(mac: "mini")
            w.add(LivePoint(at: Date(timeIntervalSince1970: Double(n)), cpu: nil, memory: nil, gpu: nil, working: n),
                  detail: n == 1 ? LiveDetail([], connection: nil, drives: []) : nil)
            return line(Answer(req: r.id, data: Wire.value(w)))
        }
        var it = c.changes(Query<LiveReadings>.live(mac: "mini")).makeAsyncIterator()
        try #require(try await waitFor { clock.now >= 500 })
        #expect(await c.hub.picturesGiven == 1000)
        #expect(await c.hub.replaced == 999)
        let last = try #require(try await it.next()?.value)
        #expect(last.points.compactMap(\.working) == Array(681...1000))
        #expect(last.detail?.drives == [] && last.cursor == 1000)
        #expect(clock.delays == Array(repeating: 0.5, count: 1000))
    }

    @Test(.timeLimit(.minutes(1))) func newMacNeedsItsOwnCursor() async throws {
        let clock = Steps(2.5), log = Requests()
        let c = clock.client { r, _, _ in
            let n = log.add(r)
            var w = LiveWindow(mac: n == 1 || n == 4 ? "a" : "b")
            w.add(LivePoint(at: Date(timeIntervalSince1970: Double(n)), cpu: nil, memory: nil, gpu: nil, working: n))
            return line(Answer(req: r.id, data: Wire.value(w)))
        }
        var it = c.changes(Query<LiveReadings>.live()).makeAsyncIterator()
        try #require(try await waitFor { clock.now >= 2.5 })
        #expect(log.all.map { $0.args["after"]?.double } == [nil, 1, nil, 3, nil])
        #expect(log.all.map { $0.args["wait"]?.bool } == [false, true, false, true, false])
        #expect(clock.delays == Array(repeating: 0.5, count: 5))
        #expect(await c.hub.picturesGiven == 3)
        let last = try #require(try await it.next()?.value)
        #expect(last.mac == "b" && last.points.map(\.at) == [5])
    }

    @Test(.timeLimit(.minutes(1))) func aLostLookupRepeatsOnlyTheLookup() async throws {
        let clock = Steps(10), log = Requests(), gate = Gate()
        let c = clock.client { r, _, act in
            #expect(act == false && r.verb == "show" && r.args == ["topic": "request", "id": "original"])
            switch log.add(r) {
            case 1: return Data()
            case 2: throw Failure(.unconfirmed, "Timed out.", retry: "look_up_first")
            default: await gate.wait(); return line(Answer(req: r.id, text: "Request original (snooze, earlier)"))
            }
        }
        var it = c.changes(.request("original")).makeAsyncIterator()
        #expect(try await it.next()?.problem == Problem(.unconfirmed, .unknownOutcome, parameters: ["request": "original"], remedy: .lookUp, retry: .lookUpFirst))
        await gate.release()
        #expect(try await it.next()?.value == RequestState(id: "original", state: .done))
        #expect(try await it.next() == nil)
        #expect(log.all.count == 3 && clock.delays == [2, 2])
        #expect(await c.hub.picturesGiven == 2)
    }

    @Test(.timeLimit(.minutes(1))) func requestStopsWhenSettled() async throws {
        let clock = Steps(10), log = Requests()
        let c = clock.client { r, _, _ in
            if log.add(r) <= 2 { return line(Answer(req: r.id, outcome: .unconfirmed, error: Failure(.unconfirmed, "Waiting."))) }
            return line(Answer(req: r.id, text: "Request act (hold, earlier)"))
        }
        var states: [RequestState.State] = []
        for try await reply in c.changes(.request("act")) { if let state = reply.value?.state { states.append(state) } }
        #expect(states.last == .done && clock.delays == [2, 2])
        #expect(await c.hub.picturesGiven == 2)
    }

    @Test(.timeLimit(.minutes(1))) func sinceAndABreak() async throws {
        let log = Requests(), clock = Steps(1)
        let c = clock.client { r, _, _ in
            let data: JSONValue = log.add(r) == 1 ? .object(["unchanged": true, "revision": "v1"]) : summary(2)
            return line(Answer(req: r.id, data: data))
        }
        let task = Task {
            for try await a in c.changes(.summary, since: Revision("v1")) { #expect(a.revision?.text == "v2"); break }
        }
        try #require(try await waitFor { !clock.delays.isEmpty })
        #expect(await c.hub.picturesGiven == 0)
        await c.hub.signal()
        try await task.value
        try #require(try await waitFor { await c.hub.subscribers == 0 })
        #expect(log.all.map { $0.args["since"]?.string } == ["v1", "v1"])
    }
}

private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let sourcePaths = ["Sources/HelperLink", "Sources/HelperTerminal", "tools/bundle.sh"]
extension LinkTests {
    @Test(.disabled(if: !sourcePaths.allSatisfy { FileManager.default.fileExists(atPath: root.appending(path: $0).path) }, "The build Mac received only part of the worktree."))
    func borderAndBundle() throws {
        for folder in sourcePaths.prefix(2) {
            let files = try #require(FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                let s = try String(contentsOf: file, encoding: .utf8)
                #expect(s.range(of: #"\bimport\s+(?:\w+\s+)?(SQLite3|AppKit|SwiftUI|HelperCore)\b"#, options: .regularExpression) == nil, "\(file.path)")
            }
        }
        let bundle = try String(contentsOf: root.appending(path: "tools/bundle.sh"), encoding: .utf8)
        #expect(!bundle.contains("HelperTerminal"))
    }
}

extension LinkTests {
    @Test(.timeLimit(.minutes(1))) func lateReadersAndASlowConsumer() async throws {
        let log = Requests(), clock = Steps(1)
        let c = clock.client { r, _, _ in line(Answer(req: r.id, data: summary(log.add(r)))) }
        var blocked = c.changes(.summary).makeAsyncIterator()
        try #require(try await waitFor { clock.delays.count == 1 })
        let late = Task { () async throws -> String? in
            for try await reply in c.changes(.summary, since: Revision("v1")) { return reply.revision?.text }
            return nil
        }
        try #require(try await waitFor { await c.hub.subscribers == 2 })
        #expect(await c.hub.picturesGiven == 1)
        await c.hub.signal()
        #expect(try await late.value == "v2")
        try #require(try await waitFor { await c.hub.subscribers == 1 })
        for n in 3...1000 {
            await c.hub.signal()
            while await c.hub.picturesGiven < n + 1 { try Task.checkCancellation(); await Task.yield() }
        }
        #expect(await c.hub.replaced == 999)
        let last = try #require(try await blocked.next())
        #expect(last.value?.needs.pending == 1000 && last.revision?.text == "v1000")
        #expect(log.all.count == 1000)
    }

    @Test(.timeLimit(.minutes(1))) func liveRetriesWaitAndPermanentErrorsFinish() async throws {
        let clock = Steps(100), log = Requests()
        let c = clock.client { r, _, _ in
            let n = log.add(r)
            if n == 4 { return line(Answer(req: r.id, data: Wire.value(LiveWindow(mac: "m")))) }
            var f = Failure(n == 5 ? .usage : .peerDown, "No readings.")
            f.retryAfter = n == 1 ? 0 : n == 2 ? 12 : nil
            return line(Answer(req: r.id, outcome: .notDone, error: f))
        }
        do {
            for try await _ in c.changes(Query<LiveWindow>.live(mac: "m")) {}
            Issue.record("The refusal was lost.")
        } catch let p as Problem { #expect(p.code == .usage && p.reason == .refused) }
        #expect(clock.delays == [1, 5, 4, 0.5])
        #expect(await c.hub.picturesGiven == 2)
        #expect(await c.hub.subscribers == 0)
    }
}
