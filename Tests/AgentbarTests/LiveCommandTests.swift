import Foundation
import Testing
import HelperCore
@testable import agentbar

@Suite struct LiveCommandTests {
    @Test func closedSSHViewerEndsTheWriterCleanly() throws {
        let c = try Command.parse(["--peer", "pro", "follow"], environment: [:])
        let input = Pipe(), output = Pipe()
        try output.fileHandleForReading.close()
        let code = c.followRaw(input: input.fileHandleForReading.fileDescriptor, output: output.fileHandleForWriting) { request in
            (Answer(req: request.id, outcome: .complete), LiveWindow(mac: "mini"))
        }
        #expect(code == 0)
    }

    @Test func noGraphStillGivesLastReadingAge() {
        var window = LiveWindow(mac: "mini")
        window.lastKnownAt = Date(timeIntervalSinceNow: -700).timeIntervalSince1970
        #expect(Command.liveWords(window, first: true).contains("s ago"))
    }
    @Test func finiteStreamButOnlyOneAnswerOverSSH() throws {
        let c = try Command.parse(["live", "--mac", "mini", "--seconds", "60", "--json"], environment: [:])
        #expect(c.json && c.read && c.liveSeconds == 60)
        #expect(c.request.args == ["on": "mini"])
        for n in ["0", "-1", "61", "1.5"] {
            #expect(throws: Failure.self) { try Command.parse(["live", "--seconds", n], environment: [:]) }
        }
        let data = Wire.bytes(Request(verb: "live", args: ["after": 100], caller: Caller(agent: "helper", pid: 1)))
        let raw = try Command.parse(["--peer", "mini", "raw"], environment: [:], input: { data })
        #expect(raw.liveSeconds == nil && raw.request.args["after"] == 100)
    }
    @Test func onlyAnotherMacsHelperFollows() throws {
        #expect(throws: Failure.self) { try Command.parse(["follow"], environment: [:]) }
        let c = try Command.parse(["--json", "--peer", "pro", "follow", "--after", "100.25"], environment: [:])
        #expect(c.follows && c.request.verb == "live" && c.request.args == ["after": 100.25] && c.request.caller.viaPeer == "pro")
        #expect(throws: Failure.self) { try Command.parse(["--peer", "pro", "follow", "--after", "soon"], environment: [:]) }
    }

    private func window(_ at: Double) -> LiveWindow { var w = LiveWindow(mac: "mini"); w.add(LivePoint(at: Date(timeIntervalSince1970: at), cpu: 1, memory: nil, gpu: nil, working: nil)); return w }
    private func lines(_ p: Pipe) -> [Data] { try? p.fileHandleForWriting.close(); return p.fileHandleForReading.readDataToEndOfFile().split(separator: 10).map { Data($0) } }
    /// Each question carries on from the reading before it, and waits for the next one.
    @Test func eachNewReadingIsOneLineUntilTheOtherMacHangsUp() throws {
        let c = try Command.parse(["--peer", "pro", "follow"], environment: [:]), out = Pipe(), hand = Pipe()
        var asked: [[String: JSONValue]] = []
        // As below: a program that another test starts at this moment must not keep the pipe open.
        for f in [hand.fileHandleForReading, hand.fileHandleForWriting] { #expect(fcntl(f.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0) }
        let code = c.followRaw(input: hand.fileHandleForReading.fileDescriptor, output: out.fileHandleForWriting, now: { (500, 7) }) { r in
            asked.append(r.args); if asked.count == 3 { try hangUp(hand) }
            return (Answer(req: r.id, outcome: .complete), window(Double(asked.count)))
        }
        #expect(code == 0 && asked == [[:], ["after": 1, "wait": true], ["after": 2, "wait": true]])
        let said = try lines(out).map { try Wire.decoder().decode(LiveWindow.self, from: $0) }
        #expect(said.map(\.cursor) == [1, 2, 3] && said.allSatisfy { $0.sentAt == 500 && $0.sentUp == 7 })
    }
    @Test func silenceFromTheOtherMacEndsIt() throws {
        let c = try Command.parse(["--peer", "pro", "follow"], environment: [:]), out = Pipe(), hand = Pipe(), began = ContinuousClock.now
        #expect(c.followRaw(input: hand.fileHandleForReading.fileDescriptor, output: out.fileHandleForWriting, quiet: 0.3) { r in Thread.sleep(forTimeInterval: 0.05); return (Answer(req: r.id, outcome: .complete), window(1)) } == 0)
        #expect(began + .milliseconds(290) < .now); _ = hand
    }
    @Test func aHelperThatStartsAgainIsWaitedForAndOneThatIsGoneIsSaid() throws {
        let c = try Command.parse(["--peer", "pro", "follow"], environment: [:]), hand = Pipe(); var n = 0
        let out = Pipe()
        // A program that another test starts at this moment must not take the pipe along: the end of the input would then come late.
        for f in [hand.fileHandleForReading, hand.fileHandleForWriting] { #expect(fcntl(f.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0) }
        #expect(c.followRaw(input: hand.fileHandleForReading.fileDescriptor, output: out.fileHandleForWriting, pause: 0.01) { r in
            n += 1; if n == 2 { throw Failure(.appDown, "Not running") }; if n == 4 { try hangUp(hand) }
            return (Answer(req: r.id, outcome: .complete), window(Double(n)))
        } == 0)
        #expect(lines(out).count == 3)
        let gone = Pipe(), still = Pipe()
        #expect(c.followRaw(input: still.fileHandleForReading.fileDescriptor, output: gone.fileHandleForWriting, pause: 0.01) { _ in throw Failure(.appDown, "Not running") } == ErrorCode.appDown.exit)
        #expect(try Wire.decoder().decode(Answer.self, from: #require(lines(gone).first)).error?.code == .appDown); _ = still
    }
    /// The question under way waits for the next reading. The helper is told at once all the same, and only about this line.
    @Test func stopGoesToTheHelperWhileAQuestionWaits() throws {
        let c = try Command.parse(["--peer", "pro", "follow"], environment: [:]), out = Pipe(), hand = Pipe(), lock = NSLock(), told = DispatchSemaphore(value: 0); var n = 0, names: Set<String> = [], stops: [[String: JSONValue]] = []
        try hand.fileHandleForWriting.write(contentsOf: Data("sensors watch\n".utf8)); let began = ContinuousClock.now
        let code = c.followRaw(input: hand.fileHandleForReading.fileDescriptor, output: out.fileHandleForWriting) { r in
            if r.args["stop"] == true { lock.withLock { stops.append(r.args) }; told.signal(); return (Answer(req: r.id, outcome: .complete), nil) }
            if let v = r.args["viewer"]?.string { names.insert(v) }
            if r.args["mark"] == "b.1.1" { #expect(r.args["watch"] == true && r.args["sensors"] == true); try hand.fileHandleForWriting.write(contentsOf: Data("stop\n".utf8)); #expect(told.wait(timeout: .now() + 20) == .success); throw Failure(.failed, "It stopped") }
            n += 1; Thread.sleep(forTimeInterval: 0.02); var w = window(Double(n)); if r.args["watch"] == true { w.watch = WatchPart(mark: "b.1.1", at: 1) }; return (Answer(req: r.id, outcome: .complete), w)
        }
        #expect(code == 0 && names.count == 1 && stops == [["stop": true, "viewer": .string(names.first ?? "")]] && began + .seconds(19) > .now)
        #expect(try lines(out).map { try Wire.decoder().decode(LiveWindow.self, from: $0) }.last?.watch?.mark == "b.1.1")
    }
    /// Mac Agent Helper there is older than its command, as for a moment after an update.
    @Test func anOlderHelperGivesWhatItKnows() throws {
        let c = try Command.parse(["--peer", "pro", "follow"], environment: [:]), out = Pipe(), hand = Pipe(); var n = 0, asked: [[String: JSONValue]] = []
        for f in [hand.fileHandleForReading, hand.fileHandleForWriting] { #expect(fcntl(f.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0) }
        try hand.fileHandleForWriting.write(contentsOf: Data("sensors watch\n".utf8))
        #expect(c.followRaw(input: hand.fileHandleForReading.fileDescriptor, output: out.fileHandleForWriting, pause: 0.01) { r in
            Thread.sleep(forTimeInterval: 0.02); asked.append(r.args); if r.args["watch"] != nil { throw Failure(.usage, "Use live with one Mac.") }
            if r.args["sensors"] == true { n += 1 }; if n == 3 { try hangUp(hand); n = 4 }; return (Answer(req: r.id, outcome: .complete), window(Double(asked.count)))
        } == 0)
        #expect(asked.count { $0["watch"] != nil } == 1 && asked.last?["sensors"] == true && asked.last?["viewer"] == nil); #expect(!asked.contains { $0["stop"] != nil }, "it knows of nobody who watches")
    }
    /// The Mac that is followed was taken off the list, and its id now fits part of another one's name.
    @Test func whatWasFollowedNeverBecomesAnotherMac() throws {
        let c = try Command.parse(["live", "--mac", "mini", "--seconds", "20", "--json"], environment: [:]); var asked: [JSONValue?] = [], said: [String] = []
        let code = c.followLive(20, send: { r, _ in
            asked.append(r.args["on"]); var w = LiveWindow(mac: asked.count == 1 ? "mini" : "mini-studio"); w.every = 2
            w.add(LivePoint(at: Date(), cpu: asked.count == 1 ? 11 : 77, memory: nil, gpu: nil, working: nil)); return Answer(req: r.id, data: Wire.value(w))
        }, write: { d, _ in said.append(String(decoding: d, as: UTF8.self)) })
        #expect(asked == ["mini", "mini"] && code == ErrorCode.notFound.exit)
        #expect(said.count == 2 && said[0].contains("points") && !said[1].contains("points") && !said.joined().contains("mini-studio"), "\(said)")
    }
}

/// Closes this end, and waits until the other one sees it. A program that another test starts at this moment holds the pipe for up to some thousandths of a
/// second more, also when the pipe is marked to be closed there, and until then nobody has hung up.
func hangUp(_ p: Pipe) throws {
    try p.fileHandleForWriting.close(); let end = ContinuousClock.now + .seconds(2)
    var f = pollfd(fd: p.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
    while poll(&f, 1, 0) <= 0 || f.revents & Int16(POLLHUP) == 0 { try #require(.now < end, "Something keeps the pipe open."); usleep(200) }
}
