import Testing
@testable import AppUI

/// Remote Login is asked about every 2 seconds only while it is off and somebody can see Settings.
struct RemoteLoginPollTests {
    @Test func asksOnlyWhileOffAndInSight() {
        #expect(RemoteLoginLine.asks(here: false, isWatched: true, isPreview: false))
        #expect(!RemoteLoginLine.asks(here: false, isWatched: false, isPreview: false))
        #expect(RemoteLoginLine.asks(here: false, isWatched: false, isPreview: true))
        #expect(!RemoteLoginLine.asks(here: true, isWatched: true, isPreview: false))
        #expect(!RemoteLoginLine.asks(here: nil, isWatched: true, isPreview: false))
    }
}
