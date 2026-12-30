import Foundation
import Testing
import HelperCore
@testable import HelperServer

/// The one question for the sensors, as any screen or command asks it.
@Suite struct SensorsTests {
    /// A window keeps one point for each thousandth of a second, and a fast Mac asks twice within one.
    private static func later(_ than: Date) -> Date { max(Date(), than.addingTimeInterval(0.002)) }
    private static func part(_ a: Answer) throws -> LiveWindow { try Wire.decode(LiveWindow.self, from: #require(a.data)) }
    private static func stats(_ c: Double = 60, at: Double = Date().timeIntervalSince1970) -> LiveStats { var s = LiveStats(at: Date()); s.at = at; s.factsAt = at; s.sensorsAt = at; s.programsAt = at; s.programs = [.init(name: "Xcode", cpu: 80)]; s.pressure = "normal"; s.temperatures = [.init(.cpu, c)]; s.fans = []; s.watts = 9; return s }
    private actor Mac {
        var looks = 0, sensors = 0, at = Date.distantPast
        func look(_ feed: LiveFeed) async -> LiveWindow {
            at = SensorsTests.later(at); looks += 1; var w = LiveWindow(mac: "mini"); w.add(LivePoint(at: at, cpu: 5, memory: 5, gpu: nil, working: nil))
            if case let l = await feed.look, !l.isEmpty { sensors += 1; var s = SensorsTests.stats(at: w.cursor!); if !l.contains(.programs) { s.drop(.programs) }; w.take(s) }; return w
        }
    }
    @Test func onlyWhoeverAsksGetsThem() async throws {
        let feed = LiveFeed("mini", patience: 60), mac = Mac()
        let plain = try Self.part(await feed.read(after: nil, every: 2) { await mac.look(feed) })
        #expect(plain.stats == nil && plain.points.last?.cpuC == nil); #expect(await mac.sensors == 0)
        // Right after somebody else had looked, and still with everything.
        let asked = try Self.part(await feed.read(after: nil, every: 2, look: .sensors) { await mac.look(feed) })
        #expect(asked.stats?.celsius(.cpu) == 60 && asked.stats?.fans == [] && asked.points.last?.cpuC == 60 && asked.points.last?.watts == 9 && asked.stats?.at == asked.cursor)
        // The next reader who did not ask sees nothing of it.
        let other = try Self.part(await feed.read(after: nil, every: 2, ask: .kept) { await mac.look(feed) })
        #expect(other.stats == nil && other.points.count == asked.points.count && other.points.allSatisfy { $0.cpuC == nil && $0.watts == nil })
        // What is news comes once.
        #expect(try Self.part(await feed.read(after: asked.cursor, every: 2, ask: .kept, look: .sensors) { await mac.look(feed) }).stats == nil)
    }
    @Test func theLeaseEndsByItselfAndNothingIsKept() async throws {
        let feed = LiveFeed("mini", patience: 60), mac = Mac()
        _ = try await feed.read(after: nil, every: 2, look: .sensors) { await mac.look(feed) }
        #expect(await !feed.look.isEmpty)
        try await Task.sleep(for: .seconds(4.2))
        #expect(await feed.look.isEmpty); #expect(await mac.sensors == 1); #expect(await mac.looks == 1)          // no question, no look
        _ = try await feed.read(after: nil, every: 2) { await mac.look(feed) }; #expect(await mac.sensors == 1)
        await feed.record(LivePoint(at: Date(), cpu: 1, memory: nil, gpu: nil, working: nil))
        let w = try Self.part(await feed.read(after: nil, every: 2, ask: .kept, look: .sensors) { await mac.look(feed) })
        #expect(w.points.count == 2 && w.stats == nil && w.points.allSatisfy { $0.cpuC == nil })
    }
    @Test func theLineOfTheLastFiveMinutesFitsInOneAnswer() throws {
        var w = LiveWindow(mac: "mini"); let now = Date()
        for age in stride(from: 600, through: 0, by: -2) {
            var p = LivePoint(at: now.addingTimeInterval(-Double(age) + 0.123), cpu: 88, memory: 77, gpu: 66, working: 12); p.step = 2; p.down = 123_456_789; p.up = 123_456_789; w.add(p)
            var s = Self.stats(101.7, at: p.at); s.temperatures!.append(.init(.gpu, 88.8)); s.watts = 123.4; s.diskRead = 1_234_567_890; s.diskWrite = 1_234_567_890; s.cores = Array(repeating: 100, count: 32); s.performanceCores = Array(repeating: true, count: 32)
            s.programs = (0..<5).map { _ in .init(name: String(repeating: "x", count: 32), mostly: String(repeating: "y", count: 32), cpu: 1234) }; w.take(s)
        }
        let a = try w.answer(after: nil, late: false, step: 2, problem: nil, retry: nil, src: "macos", look: [.sensors, .programs]), got = try Self.part(a)
        // The test takes a moment itself, so the oldest may have run out.
        #expect((299...301).contains(got.points.count) && got.stats != nil && got.isSound)
        #expect((149...151).contains(got.points.count { $0.cpuC != nil }) && got.points.last?.cpuC != nil && got.points.first?.cpuC == nil)
        let size = try Wire.encoder().encode(got).count; #expect(size < LiveWindow.maxBytes, "\(size)")
    }

    /// The far Mac, by hand.
    private actor Far {
        var send: (@Sendable (LiveWindow) async -> Void)?, wants: (@Sendable () async -> LiveLook)?, isOld = false, t = 0, at = Date.distantPast
        func set(old: Bool) { isOld = old }
        func follow(_ s: @escaping @Sendable () async -> LiveLook, _ take: @escaping @Sendable (LiveWindow) async -> Void) async throws { send = take; wants = s; await line(); try await Task.sleep(for: .seconds(60)) }
        func line() async {
            t += 1; at = SensorsTests.later(at); var w = LiveWindow(mac: "far"); w.add(LivePoint(at: at, cpu: Double(t), memory: nil, gpu: nil, working: nil))
            // As that Mac's helper does it: every part to one that lacks some, and only what is looked at.
            if !isOld, let l = await wants?(), !l.isEmpty { var s = SensorsTests.stats(at: w.cursor!); if !l.contains(.programs) { s.drop(.programs) }; if t % 2 == 0, !l.contains(.fresh) { s.drop(.sensors); s.drop(.facts) }; w.take(s) }; let c = LiveWindow.clocks(); w.sentAt = c.wall; w.sentUp = c.steady; await send?(w)
        }
        func asked() async -> LiveLook { await wants?() ?? [] }
    }
    private func reads(_ feed: RemoteLive, _ far: Far) -> @Sendable (Double?, LiveAsk, LiveLook) async throws -> LiveWindow {
        { after, ask, s in try Self.part(await feed.read(after: after, ask: ask, look: s) { _, take in try await far.follow({ [weak feed] in await feed?.look ?? [] }, take) }) }
    }
    @Test func anotherMacIsToldOnlyWhileSomebodyLooks() async throws {
        let feed = RemoteLive("mini"), far = Far(), read = reads(feed, far)
        #expect(try await read(nil, .now, []).stats == nil); #expect(await far.asked().isEmpty)
        let first = try await read(nil, .kept, .sensors); #expect(first.stats == nil && first.noSensors == nil); #expect(await far.asked() == [.sensors, .fresh])          // it has none of it yet, and says so
        await far.line(); #expect(try await read(first.cursor, .kept, .sensors).stats?.watts == 9)
        #expect(try await read(first.cursor, .kept, []).stats == nil)
        try await Task.sleep(for: RemoteLive.sensorLease + .milliseconds(200)); #expect(await far.asked().isEmpty)
        await far.line(); let after = try await read(nil, .kept, .sensors); #expect(after.stats == nil && after.points.allSatisfy { $0.cpuC == nil } && after.points.count == 3)
        await feed.end()
    }
    @Test func anOlderMacSaysSoAndItsOtherReadingsGoOn() async throws {
        let feed = RemoteLive("mini"), far = Far(), read = reads(feed, far); await far.set(old: true)
        var w = try await read(nil, .now, .sensors); #expect(w.noSensors == nil)
        for _ in 0..<4 { try await Task.sleep(for: .milliseconds(5)); await far.line() }
        w = try await read(nil, .kept, .sensors); #expect(w.noSensors == true && w.stats == nil && w.points.count == 5)
        #expect(try await read(nil, .kept, []).noSensors == nil)
        // It was updated meanwhile.
        await far.set(old: false); await far.line(); w = try await read(nil, .kept, .sensors); #expect(w.noSensors == nil && w.stats != nil)
        await feed.end()
    }
    @Test func whatAnOlderVersionSendsAndGetsStaysReadable() throws {
        let old = #"{"mac":"mini","points":[{"at":100,"cpu":4}],"every":2,"stale":false}"#
        let w = try Wire.decoder().decode(LiveWindow.self, from: Data(old.utf8)); #expect(w.isSound && w.stats == nil && w.noSensors == nil && w.points[0].cpuC == nil)
        #expect(!String(decoding: try Wire.encoder().encode(w), as: UTF8.self).contains("stats"))
        #expect(try Wire.decoder().decode(MacReadings.self, from: Data(#"{"at":"2026-01-01T00:00:00Z","unread":[],"heat":"warm"}"#.utf8)).temperatureC == nil)
        // Nonsense from another Mac is not shown.
        var bad = w; bad.stats = Self.stats(9000); #expect(!bad.isSound); bad.stats = Self.stats(); bad.stats?.cores = Array(repeating: 1, count: 1000); #expect(!bad.isSound)
        // A part that a newer version knows is no reason to lose the rest.
        let new = #"{"at":100,"unread":[],"temperatures":[{"what":"screen","c":40},{"what":"cpu","c":50}]}"#; #expect(try Wire.decoder().decode(LiveStats.self, from: Data(new.utf8)).celsius(.cpu) == 50)
    }
    /// Each part is said once for each time it was read, so that an older one is not taken for new and nothing is sent twice.
    @Test func anAnswerHasOnlyWhatWasReadAgain() throws {
        let now = Date().timeIntervalSince1970; var w = LiveWindow(mac: "mini"), whole = Self.stats(61, at: 0)
        for (i, at) in [now - 6, now - 4, now - 2].enumerated() {
            w.add(LivePoint(at: Date(timeIntervalSince1970: at), cpu: 5, memory: 5, gpu: nil, working: nil)); let t = w.cursor!
            var s = LiveStats(at: Date()); s.at = t; s.cores = [i]; if i == 0 { s = Self.stats(61, at: t); s.cores = [0] }; if i == 2 { s.sensorsAt = t; s.unread = ["gpu", "watts"]; s.temperatures = [.init(.cpu, 70)] }
            w.take(s); whole = s
        }
        let t = w.points.map(\.at)
        #expect(w.points.map(\.cpuC) == [61, nil, 70] && w.points.map(\.watts) == [9, nil, nil])
        // Together it is everything, each part with its own moment.
        let all = try #require(w.stats); #expect(all.cores == [2] && all.at == t[2] && all.sensorsAt == t[2] && all.factsAt == t[0] && all.programsAt == t[0] && all.pressure == "normal" && all.isUnread(.gpu) && all.programs?.count == 1)
        #expect(w.since(nil, now: now).stats == all && w.since(t[2], now: now).stats == nil && w.since(t[2], now: now, fresh: true).stats == all)
        let news = try #require(w.since(t[0], now: now).stats)
        #expect(news.sensorsAt == t[2] && news.factsAt == nil && news.programsAt == nil && news.pressure == nil && news.programs == nil && news.unread == ["gpu", "watts"])
        let little = try #require(w.since(t[1], now: now).stats); #expect(little.celsius(.cpu) == 70 && little.programs == nil)
        // A reader who takes the parts one after the other ends with the same.
        var reader = LiveWindow(mac: "mini"); var first = LiveWindow(mac: "mini"); first.add(w.points[0]); first.take({ var s = Self.stats(61, at: t[0]); s.cores = [0]; return s }()); reader.merge(first); reader.merge(w.since(t[0], now: now))
        #expect(reader.stats == all && !reader.lacks([.sensors, .programs])); reader.stats?.drop(.programs); #expect(reader.lacks([.sensors, .programs]) && !reader.lacks(.sensors) && !reader.lacks([]))
        #expect(try Wire.encoder().encode(w.since(t[1], now: now)).count < Wire.encoder().encode(w.since(t[1], now: now, fresh: true)).count)
        _ = whole
    }
    @Test func theListOfProgramsIsOnlyForWhoeverSeesIt() async throws {
        let feed = LiveFeed("mini", patience: 60), mac = Mac()
        let page = try Self.part(await feed.read(after: nil, every: 2, look: .sensors) { await mac.look(feed) }); #expect(page.stats?.programs == nil && page.stats?.programsAt == nil && page.stats?.watts == 9)
        // Somebody who wants it from now gets it now, and the page still does not.
        #expect(try Self.part(await feed.read(after: nil, every: 2, look: [.sensors, .programs]) { await mac.look(feed) }).stats?.programs?.count == 1)
        #expect(try Self.part(await feed.read(after: nil, every: 2, ask: .kept, look: .sensors) { await mac.look(feed) }).stats?.programs == nil)
        try await Task.sleep(for: .seconds(2)); _ = try await feed.read(after: nil, every: 2, ask: .kept, look: .sensors) { await mac.look(feed) }
        try await Task.sleep(for: .seconds(2.2)); #expect(await feed.look == .sensors)          // the page is still there, the other one is not
    }
    @Test func theWordsOverTheLine() {
        for l in [LiveLook.sensors, [.sensors, .programs], [.sensors, .fresh], [.sensors, .programs, .fresh], []] { #expect(LiveWord.look(LiveWord.line(l)) == l) }
        #expect(LiveWord.look("") == nil && LiveWord.look("programs") == nil && LiveWord.look("sensors later") == .sensors)
    }
    @Test func aMacWithMoreWorkThanCoresIsAskedLessOften() {
        #expect(Hub.liveStep(heat: .nominal, lowPower: false, battery: false, load: 1.9) == 2 && Hub.liveStep(heat: .nominal, lowPower: false, battery: false, load: 2) == 4)
    }
    @Test func theQuestionGoesThroughTheHelper() async throws {
        let r = try await Rig(); defer { r.done() }
        let a = await r.ask("live", ["sensors": true]); #expect(a.error == nil); #expect(try Self.part(a).stats?.watts == 9)
        #expect(try Self.part(a).stats?.programs == nil); #expect(try Self.part(await r.ask("live", ["sensors": true, "programs": true])).stats?.programs?.count == 1); #expect(await r.ask("live", ["programs": true]).error?.code == .usage)
        #expect(try Self.part(await r.ask("live")).stats == nil)
        #expect(await r.ask("live", ["sensors": "perhaps"]).error?.code == .usage)
        #expect(await r.ask("live", ["sensor": true]).error?.code == .usage)          // this is also how an older helper answers the new word
    }
    fileprivate static let sample = stats()
}
extension FakeMac: LiveReading, LiveStatsReading {
    func live(known: [AgentRun]?, drives: [DriveInfo]?) async -> (LivePoint, LiveDetail) { (LivePoint(at: Date(), cpu: 10, memory: 40, gpu: nil, working: nil), LiveDetail(nil, connection: nil)) }
    func liveStats(_ look: LiveLook, every: Int, at: Double) async -> LiveStats { var s = SensorsTests.sample; s.move(to: at); if !look.contains(.programs) { s.drop(.programs) }; return s }
}
