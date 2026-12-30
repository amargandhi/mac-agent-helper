import Foundation
import Testing
import HelperCore
@testable import SyncKit

/// The connection that stays open while somebody looks. A shell script plays the far MacAgentHelper.
@Suite struct LiveLinkTests {
    private actor Got { var all: [LiveWindow] = []; func add(_ w: LiveWindow) { all.append(w) } }
    private func line(_ at: Double) throws -> String {
        var w = LiveWindow(mac: "mini"); w.add(LivePoint(at: Date(timeIntervalSince1970: at), cpu: 9, memory: nil, gpu: nil, working: nil)); w.sentAt = at
        return String(decoding: try Wire.encoder().encode(w), as: UTF8.self)
    }
    private func plays(_ b: Bench, _ script: String) throws {
        let f = b.peerHome.appending(path: ".local/bin/MacAgentHelper"); try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\nprintf '%s ' \"$@\" >> \"$HOME/said\"\n\(script)\n".write(to: f, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
    }
    private func until(_ what: () async -> Bool) async { for _ in 0..<1200 { if await what() { return }; try? await Task.sleep(for: .milliseconds(25)) }; Issue.record("It did not happen") }

    @Test func linesComeOverOneProgramThatEndsWithWhoeverLooks() async throws {
        let b = try await Bench(on: false), got = Got(); defer { b.done() }
        // It writes two readings and then waits for the end of its input, as the real one does.
        try plays(b, "echo '\(try line(100))'; echo '\(try line(102))'; echo $$ > \"$HOME/number\"; cat > /dev/null; exit 0")
        let job = Task { try await b.engine.follow(peer: "mini", after: 98.5) { await got.add($0) } }
        await until { await got.all.count == 2 }
        #expect(await got.all.map(\.cursor) == [100, 102])
        #expect(try String(contentsOf: b.peerHome.appending(path: "said"), encoding: .utf8) == "--json --peer pro follow --after 98.5 ")
        job.cancel(); _ = await job.result
        let n = try #require(Int32(String(contentsOf: b.peerHome.appending(path: "number"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        await until { kill(n, 0) != 0 }
    }
    /// Whether somebody looks at the sensors goes to the other end over the line that is open, and stops with them.
    @Test func theWordForTheSensorsGoesOverTheSameLine() async throws {
        actor Eye { var looks = true; func shut() { looks = false } }
        let b = try await Bench(on: false), got = Got(), eye = Eye(); defer { b.done() }
        try plays(b, "echo '\(try line(100))'; read a; echo \"$a\" > \"$HOME/words\"; echo '\(try line(102))'; while read a; do echo \"$a\" >> \"$HOME/words\"; done; exit 0")
        let job = Task { try await b.engine.follow(peer: "mini", after: nil, look: { await eye.looks ? [.sensors, .programs] : [] }) { w in await got.add(w); if w.cursor == 102 { await eye.shut() } } }
        let words = { (try? String(contentsOf: b.peerHome.appending(path: "words"), encoding: .utf8)) ?? "" }
        await until { words().contains(LiveWord.noSensors) }; job.cancel(); _ = await job.result
        await until { words().contains(LiveWord.stop) }          // said before the line is closed
        #expect(words().split(separator: "\n").filter { !$0.isEmpty } == ["sensors programs", "sensors programs", "no-sensors", "stop"])
    }
    /// The program there ends by itself after the word, and is not killed in the middle of telling its helper.
    @Test func theOtherEndHasAMomentToSayThatItStops() async throws {
        let b = try await Bench(on: false), got = Got(); defer { b.done() }
        try plays(b, "echo '\(try line(100))'; while read a; do if [ \"$a\" = stop ]; then sleep 0.1; echo told > \"$HOME/told\"; exit 0; fi; done; echo late > \"$HOME/told\"")
        let job = Task { try await b.engine.follow(peer: "mini", after: nil, look: { .watch }) { await got.add($0) } }
        await until { await got.all.count == 1 }; let began = ContinuousClock.now; job.cancel(); _ = await job.result; #expect(ContinuousClock.now - began < .seconds(5))
        await until { (try? String(contentsOf: b.peerHome.appending(path: "told"), encoding: .utf8)) == "told\n" }
    }
    @Test func whatEndsItIsSaid() async throws {
        let b = try await Bench(on: false); defer { b.done() }
        func why() async -> Failure? { do { try await b.engine.follow(peer: "mini", after: nil) { _ in }; return nil } catch { return error as? Failure } }
        #expect(await why()?.code == .appDown)               // no MacAgentHelper there
        try plays(b, "exit 0"); #expect(await why()?.code == .peerDown)
        // An earlier version refuses the word. It is not asked again and again.
        try plays(b, "echo '{\"schema\":\"agentbar/1\",\"req\":\"local\",\"at\":\"2026-01-01T00:00:00Z\",\"outcome\":\"not_done\",\"text\":\"\",\"facts\":[],\"next\":[],\"error\":{\"code\":\"E_USAGE\",\"message\":\"Unknown command.\",\"retry\":\"no\"}}'; exit 2")
        #expect(await why()?.retryAfter == 60)
        try plays(b, "echo nonsense; sleep 30"); #expect(await why()?.code == .failed)
    }
    @Test func aSilentConnectionIsGivenUp() async throws {
        let l = LiveLink(silence: 0.4), began = ContinuousClock.now
        try l.start(LinkStream(tool: "/bin/sh", args: ["-c", "echo one; sleep 60"], env: [:], carrier: nil))
        var said: [String] = []; for await d in l.lines { said.append(String(decoding: d, as: UTF8.self)) }
        #expect(said == ["one"] && l.status == nil && began + .seconds(50) > .now)
    }
    @Test func aProgramThatNeverStopsWritingIsStopped() async throws {
        let l = LiveLink(silence: 60)
        try l.start(LinkStream(tool: "/usr/bin/head", args: ["-c", "100000000", "/dev/zero"], env: [:], carrier: nil))
        var n = 0; for await _ in l.lines { n += 1 }
        #expect(n == 0)
    }
    /// Every new connection to a Mac whose key has to be allowed puts a question on this screen.
    @Test func aMacThatDoesNotLetUsInIsNotAskedAgainAndAgain() async throws {
        let b = try await Bench(on: false); defer { b.link.holdOpen = false; b.done() }
        func why() async -> Failure? { do { try await Shell.$deadline.withValue(.now + .milliseconds(300)) { try await b.engine.follow(peer: "mini", after: nil) { _ in } }; return nil } catch { return error as? Failure } }
        b.link.holdOpen = true
        #expect(await why()?.retryAfter == nil)              // silent: it may be back at any moment
        b.link.answering = ["mini-lan", "mini"]
        #expect(await why()?.retryAfter == 60)
    }
    @Test func aMacThatSleepsIsLeftAlone() async throws {
        let b = try await Bench(on: false); defer { b.done() }
        await b.engine.rest("mini", true)
        await #expect(throws: Failure.self) { try await b.engine.follow(peer: "mini", after: nil) { _ in } }
        #expect(b.link.opened.isEmpty)
    }
}
