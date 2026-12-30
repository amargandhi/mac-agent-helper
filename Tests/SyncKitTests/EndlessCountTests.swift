import Foundation
import Testing
@testable import SyncKit

@Suite struct EndlessCountTests {
    /// The speed test waits for one number. A Mac that answers without a line end would be read for ever, and all of it kept.
    @Test(.timeLimit(.minutes(1))) func aCountThatNeverEndsIsGivenUp() {
        #expect(LinkTest.send(LinkStream(tool: "/bin/sh", args: ["-c", "cat >/dev/null; exec cat /dev/zero"], env: [:], carrier: nil), bytes: 1000, seconds: 2) == nil)
    }
}
