import Foundation
import Testing
import HelperCore
@testable import agentbar

@Suite struct SensorsCommandTests {
    private func window(_ at: Double, _ s: LiveStats?) -> LiveWindow { var w = LiveWindow(mac: "mini"); w.add(LivePoint(at: Date(timeIntervalSince1970: at), cpu: 34, memory: 61, gpu: nil, working: nil)); if var s { s.move(to: w.cursor!); w.take(s) }; return w }
    private var stats: LiveStats { var s = LiveStats(at: Date()); s.temperatures = [.init(.cpu, 59.8)]; s.fans = []; s.watts = 9; s.factsAt = 1; s.sensorsAt = 1; s.programsAt = 1; s.programs = [.init(name: "Xcode", mostly: "swift-frontend", cpu: 312)]; return s }

    @Test func oneReadingAndThenItEnds() throws {
        let c = try Command.parse(["live", "--sensors", "--mac", "mini", "--json"], environment: [:])
        #expect(c.looksOnce && c.read && c.request.args == ["on": "mini", "sensors": true, "programs": true])
        #expect(try !Command.parse(["live", "--sensors", "--seconds", "5"], environment: [:]).looksOnce && !Command.parse(["live"], environment: [:]).looksOnce)
        // Another Mac is told first that somebody wants them, so its first answer has none.
        var asked: [[String: JSONValue]] = [], said = Data()
        let code = c.lookOnce(send: { r, _ in asked.append(r.args); return Answer(req: r.id, data: Wire.value(window(Double(asked.count) + 100, asked.count < 3 ? nil : stats))) }, write: { d, _ in said.append(d) })
        #expect(code == 0 && asked.count == 3 && asked[1]["after"] == 101 && asked[1]["wait"] == true && asked[1]["fresh"] == true && asked[1]["programs"] == true)
        let answer = try Wire.decoder().decode(Answer.self, from: said), w = try Wire.decode(LiveWindow.self, from: #require(answer.data))
        #expect(w.points.count == 1 && w.stats?.celsius(.cpu) == 59.8)
    }
    @Test func aMacThatHasNoneIsSaidAtOnce() throws {
        let c = try Command.parse(["live", "--sensors", "--json"], environment: [:]); var n = 0, said = Data()
        let code = c.lookOnce(send: { r, _ in n += 1; var w = window(100, nil); w.noSensors = true; return Answer(req: r.id, data: Wire.value(w)) }, write: { d, _ in said.append(d) })
        #expect(code == ErrorCode.failed.exit && n == 1 && String(decoding: said, as: UTF8.self).contains("latest version"))
    }
    @Test func wordsSayWhatIsNotKnown() {
        let t = Command.liveWords(window(100, stats), first: false)
        #expect(t.contains("processor 60 °C") && t.contains("graphics ?") && t.contains("none in this Mac") && t.contains("Xcode (swift-frontend) 312%") && t.contains("read ?"))
        #expect(!t.contains(" 0 °C") && !t.contains("0 rpm") && !t.contains("battery"))          // it has none, and says so by leaving it out
        var s = stats; s.unread = ["battery"]; #expect(Command.liveWords(window(100, s), first: false).contains("battery ?"))
    }
    /// The other Mac's word comes over the same line, for as long as it is said.
    @Test func theOtherMacsWordTurnsThemOnAndOff() throws {
        let c = try Command.parse(["--peer", "pro", "follow"], environment: [:]), out = Pipe(), hand = Pipe(); var asked: [JSONValue?] = [], fresh: [Bool] = []
        // As in LiveCommandTests: a program that another test starts at this moment must not keep the pipe open.
        for f in [hand.fileHandleForReading, hand.fileHandleForWriting] { #expect(fcntl(f.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0) }
        #expect(c.followRaw(input: hand.fileHandleForReading.fileDescriptor, output: out.fileHandleForWriting, now: { (500, 7) }) { r in
            asked.append(r.args["programs"] ?? r.args["sensors"]); fresh.append(r.args["fresh"] == true)
            switch asked.count { case 1: hand.fileHandleForWriting.write(Data("\nsens".utf8)); case 2: hand.fileHandleForWriting.write(Data("ors programs fresh\n".utf8)); case 4: hand.fileHandleForWriting.write(Data("no-sensors\n".utf8)); case 6: try hangUp(hand); default: break }
            return (Answer(req: r.id), window(Double(asked.count), asked.count == 3 ? stats : nil))
        } == 0)
        #expect(asked == [nil, nil, true, true, nil, nil]); #expect(fresh == [false, false, true, false, false, false])          // once it has come, only what is new
    }
    /// This command was updated and the helper that runs was not yet.
    @Test func anOlderHelperGoesOnWithoutThem() throws {
        let c = try Command.parse(["--peer", "pro", "follow"], environment: [:]), out = Pipe(), hand = Pipe(); var asked: [JSONValue?] = []
        for f in [hand.fileHandleForReading, hand.fileHandleForWriting] { #expect(fcntl(f.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0) }
        hand.fileHandleForWriting.write(Data("sensors\n".utf8))
        #expect(c.followRaw(input: hand.fileHandleForReading.fileDescriptor, output: out.fileHandleForWriting, pause: 0.01) { r in
            asked.append(r.args["sensors"]); if r.args["sensors"] != nil { throw Failure(.usage, "Use live with one Mac and an optional cursor.") }
            if asked.count == 4 { try hangUp(hand) }; return (Answer(req: r.id), window(Double(asked.count), nil))
        } == 0)
        #expect(asked == [nil, true, nil, nil])
    }
}
