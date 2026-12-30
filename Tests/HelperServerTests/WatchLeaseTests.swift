import Foundation
import HelperCore
import Testing
@testable import HelperServer

/// When a Mac stops working for somebody who is gone, by a set clock. Two look, and one of them stays.
@Suite struct WatchLeaseTests {
    private final class Clock: @unchecked Sendable {
        private let l = NSLock(), start = ContinuousClock.now; private var t = 0.0
        var seconds: Double { get { l.withLock { t } } set { l.withLock { t = newValue } } }
        var read: LookLease.Clock { { [self] in start + .seconds(seconds) } }
    }
    private actor Desk { let feed: LiveFeed; private(set) var looks = 0
        init(_ f: LiveFeed) { feed = f }
        func sample() async -> LiveWindow { looks += 1; var w = LiveWindow(mac: "mini"); w.add(LivePoint(at: Date(), cpu: Double(looks), memory: nil, gpu: nil, working: nil)); w.every = 2
            if let d = await feed.watchDesk({ WatchDesk(db: nil, mac: "mini") }) { var s = WatchDesk.Sources(); s.runs = []; s.needs = { [] }; w.watch = await d.look(s) }; return w } }

    /// The Mac that is looked at. One viewer wants Watch and the sensors, the other only Watch. The first dies without a word, and the other 20 seconds later. Sensors are read
    /// only when somebody asks. Watch is let go when that Mac looks round, every five seconds, so it depends on the moment of the last question.
    @Test(arguments: [30.0, 31, 32, 33, 34]) func theMacThatIsLookedAtLetsGoTenSecondsAfterTheLastQuestionAtMost(_ last: Double) async throws {
        let c = Clock(), feed = LiveFeed("mini", patience: 60, clock: c.read), desk = Desk(feed); var sensorsUntil = 0.0, watchUntil = 0.0, looks = 0
        func ask(_ who: String, _ l: LiveLook) async throws { _ = try await feed.read(after: nil, every: 2, look: l, who: who) { await desk.sample() } }
        for s in stride(from: 0.0, through: 60, by: 0.5) {
            c.seconds = s; let onTheStep = (s - last).truncatingRemainder(dividingBy: 2) == 0
            if onTheStep, s <= last - 20 { try await ask("gone", [.sensors, .programs, .watch]) }; if onTheStep, s <= last { try await ask("stays", .watch) }
            if s.truncatingRemainder(dividingBy: 5) == 0 { await feed.rang() }                                                // it looks round every five seconds
            let l = await feed.look; if l.contains(.sensors) { sensorsUntil = s }; if await feed.isWatched { watchUntil = s }
            if s >= last - 20, s <= last { #expect(l.contains(.watch), "the one that stays is not cut off at \(s) s") }; if s == last { looks = await desk.looks }
        }
        let sensors = sensorsUntil + 0.5 - (last - 20), watch = watchUntil + 0.5 - last; #expect(sensors <= 4 && sensors >= 3.5, "\(sensors)"); #expect(watch <= 9.5 && watch >= 3.5, "\(watch)"); #expect(await desk.looks == looks, "nothing is read for nobody")
        print("PEER lease there: sensors \(sensors) s and Watch \(watch) s after the last question at \(Int(last)) s")
    }
    /// The Mac that looks: what it asks the other for, and the line between the two, for two windows here. A line comes every two seconds as long as it is open.
    @Test func theLineToTheOtherMacAsksForLessAndEndsByItself() async throws {
        let c = Clock(), far = Line(), feed = RemoteLive("mini", leases: c.read); var sensors = 0.0, watch = 0.0, open = 0.0
        func ask(_ who: String, _ l: LiveLook) async throws { _ = try? await feed.read(after: nil, ask: .kept, look: l, who: who) { _, take in try await far.follow(take) } }
        for s in stride(from: 0.0, through: 60, by: 1) {
            c.seconds = s; if s <= 10 { try await ask("gone", [.sensors, .programs, .watch]) }; if s <= 30 { try await ask("stays", .watch) }
            if s.truncatingRemainder(dividingBy: 2) == 0 { await far.line() }
            let l = await feed.look; if l.contains(.sensors) { sensors = s }; if l.contains(.watch) { watch = s }; if await feed.isOpen { open = s }; if s <= 30 { #expect(await feed.isOpen) }
        }
        #expect(sensors == 15 && watch == 35, "\(sensors), \(watch)"); #expect(open <= 43 && open >= 41, "\(open)"); #expect(await feed.opens == 1)
        print("PEER lease here: sensors \(sensors + 1 - 10) s, Watch \(watch + 1 - 30) s and the line \(open + 1 - 30) s after the last question")
    }
    /// A window that says that it closes ends its own part now, and no more.
    @Test func aWindowThatClosesEndsItsPartAtOnce() async throws {
        let c = Clock(), far = Line(), feed = RemoteLive("mini", leases: c.read)
        func ask(_ who: String, _ l: LiveLook) async throws { _ = try? await feed.read(after: nil, ask: .kept, look: l, who: who) { _, take in try await far.follow(take) } }
        try await ask("a", [.sensors, .watch]); try await ask("b", .watch); await feed.stop("a"); #expect(await !feed.look.contains(.sensors)); #expect(await feed.look.contains(.watch)); #expect(await feed.isOpen)
        await feed.stop("b"); #expect(await feed.look.isEmpty); #expect(await !feed.isOpen)
    }
    /// The far end of a line, by hand.
    private actor Line {
        private var take: (@Sendable (LiveWindow) async -> Void)?, n = 0.0
        func follow(_ t: @escaping @Sendable (LiveWindow) async -> Void) async throws { take = t; defer { take = nil }; await line(); while true { try await Task.sleep(for: .seconds(1)) } }
        func line() async { n += 1; var w = LiveWindow(mac: "mini"); w.add(LivePoint(at: Date(), cpu: n, memory: nil, gpu: nil, working: nil)); let t = LiveWindow.clocks(); w.sentAt = t.wall; w.sentUp = t.steady; await take?(w) }
    }
}
