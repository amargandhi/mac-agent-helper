import Foundation
import Testing
import HelperCore
@testable import HelperServer

struct StatusDeliveryTests {
    private actor Page: StatusFetching {
        var calls = 0
        let started = AsyncStream<Void>.makeStream(), release = AsyncStream<Void>.makeStream()
        private(set) var cancelled = false
        func get(_ u: URL) async throws -> Data {
            calls += 1
            if calls == 1 {
                started.continuation.finish()
                for await _ in release.stream { break }
                cancelled = Task.isCancelled
                // Even an implementation that returns a late success cannot revive an old answer.
                return Data(#"{"status":{"indicator":"none"}}"#.utf8)
            }
            return Data(#"{"status":{"indicator":"major"}}"#.utf8)
        }
    }

    @Test func turningOffRetiresTheOldRequestAndReopeningGetsANewAnswer() async throws {
        let web = Page(), p = try #require(ProviderPage.byID["codex"])
        let pages = ProviderPages(web: web)
        let pending = Task { await pages.read([p], asks: true, isOn: true) }
        for await _ in web.started.stream { break }
        let off = await pages.read([p], asks: true, isOn: false)
        #expect(off.first?.why == "off")
        web.release.continuation.finish()
        #expect(await pending.value.first?.why == "off")
        #expect(await web.cancelled)
        #expect(await pages.read([p], asks: false, isOn: true).first?.state == .unknown)
        #expect(await pages.read([p, p], asks: true, isOn: true).map(\.state) == [.incident, .incident])
        #expect(await web.calls == 2)
    }
}
