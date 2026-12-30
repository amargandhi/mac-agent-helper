import Foundation
import HelperCore
import Testing
@testable import PowerKit

private final class Screens: @unchecked Sendable {
    private let l = NSLock(); private var n = 0, two = false, gate: DispatchSemaphore?
    var reads: Int { l.withLock { n } }
    func plug() { l.withLock { two = true } }
    func hang(_ g: DispatchSemaphore?) { l.withLock { gate = g } }
    func read() -> AwakeWorld.Screens? { let (t, g) = l.withLock { n += 1; return (two, gate) }; g?.wait(); return .init(count: t ? 2 : 1, external: t, mirrored: false) }
}
private final class News: @unchecked Sendable { private let l = NSLock(); private var a = 0; func add() { l.withLock { a += 1 } }; var n: Int { l.withLock { a } } }
private func until(_ s: Double = 3, _ f: () -> Bool) async -> Bool { let end = Date() + s; while Date() < end { if f() { return true }; try? await Task.sleep(for: .milliseconds(10)) }; return f() }

/// The displays of the Mac's condition had a timer of their own that woke the helper four times a minute beside its beat.
@Suite struct RestPowerTests {
    @Test func displaysAreCountedOnTheBeatAndNeverByThemselves() async throws {
        #expect(ConditionWatch().screens.every == nil)
        let real = Screens(), news = News(), s = AwakeScreens(every: nil, read: real.read); s.changed = { news.add() }
        s.count(); try await Task.sleep(for: .milliseconds(60)); #expect(real.reads == 0, "nobody follows yet")
        s.use(true); #expect(real.reads == 1 && s.isListening); try await Task.sleep(for: .milliseconds(200)); #expect(real.reads == 1)
        s.count(); #expect(await until { real.reads == 2 }); real.plug(); #expect(news.n == 0)
        #expect(await until { !s.isCounting }); s.count(); #expect(await until { news.n == 1 }); #expect(real.reads == 3)
        // One look at a time: a display service that hangs is not asked again, and nobody waits for it.
        let gate = DispatchSemaphore(value: 0); real.hang(gate); #expect(await until { !s.isCounting }); let at = Date(); for _ in 0..<5 { s.count() }
        #expect(Date().timeIntervalSince(at) < 1); #expect(await until { real.reads == 4 }); try await Task.sleep(for: .milliseconds(60)); #expect(real.reads == 4); real.hang(nil); gate.signal()
        s.use(false); #expect(!s.isListening); #expect(await until { !s.isCounting }); s.count(); try await Task.sleep(for: .milliseconds(60)); #expect(real.reads == 4)
    }
    @Test func aBeatOfTheHelperTellsOfANewDisplay() async throws {
        let d = FileManager.default.temporaryDirectory.appending(path: "rest-\(UUID().uuidString.prefix(8))"); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: d) }
        let real = Screens(), news = News(), w = ConditionWatch(screens: AwakeScreens(every: nil, read: real.read))
        let e = PowerEngine(HelperContext(config: try ConfigStore(url: d.appending(path: "config.json")), db: try Database(path: d.appending(path: "t.sqlite").path)), watch: FakeWatch(), label: "rest", conditions: w)
        let t = Task { for await _ in w.follow() { news.add() } }; defer { t.cancel() }; #expect(await until { real.reads == 1 }); real.plug()
        try await Task.sleep(for: .milliseconds(150)); let before = news.n; #expect(real.reads == 1)
        _ = await e.beat(agentsBusy: false); #expect(await until { news.n > before }); #expect(real.reads == 2)
        _ = await e.tick(agentsBusy: false); #expect(await until { real.reads == 3 })
    }
}
