import Foundation
import Testing
import HelperCore
@testable import HelperServer

struct ProviderPageAgeTests {
    private actor Page: StatusFetching {
        var calls = 0
        func get(_ u: URL) async throws -> Data {
            calls += 1
            return Data(#"{"status":{"indicator":"none"}}"#.utf8)
        }
    }

    /// The first clock reading dates the summary. The next is when the helper can use it.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var time = Date(timeIntervalSince1970: 1_800_000_000)
        private var jump: TimeInterval
        init(_ jump: TimeInterval) { self.jump = jump }
        func now() -> Date {
            lock.withLock {
                defer { time += jump; jump = 0 }
                return time
            }
        }
    }

    @Test(arguments: [-1.0, ProviderStatus.holds])
    func aClockChangeBeforePublicationCannotRedateTheAnswer(_ jump: TimeInterval) async throws {
        let clock = Clock(jump), web = Page(), pages = ProviderPages(web: web, clock: { clock.now() })
        let p = try #require(ProviderPage.byID["codex"]), alias = try #require(ProviderPage.byID["openai"])
        let first = await pages.read([p], asks: true, isOn: true)
        #expect(first.first?.state == .unknown)
        #expect(first.first?.at == nil)
        let cached = await pages.read([alias], asks: false, isOn: true)
        #expect(cached.first?.state == .unknown)
        #expect(await web.calls == 1)
        let fresh = await pages.read([p, alias, p], asks: true, isOn: true)
        #expect(fresh.map(\.id) == ["codex", "openai", "codex"])
        #expect(fresh.allSatisfy { $0.state == .working && $0.at == clock.now() })
        #expect(await web.calls == 2)
    }
}
