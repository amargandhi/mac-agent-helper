import Foundation
import HelperCore
import Testing
@testable import agentbar

struct UnexpectedErrorTests {
    @Test func aFullDiskIsAFailureInItsOwnWords() {
        let full = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError, userInfo: [NSLocalizedDescriptionKey: "There is no room left on\nthe drive."])
        let f = unexpected(full)
        #expect(f.code == .failed)
        #expect(f.code.exit == 5)
        #expect(f.message == "There is no room left on the drive.")
        #expect(f.fix != "Run MacAgentHelper --help.")
    }

    @Test func aRequestThatCannotBeReadIsStillUsage() {
        let bad = DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "not JSON"))
        let f = unexpected(bad)
        #expect(f.code == .usage)
        #expect(f.code.exit == 2)
        #expect(f.message == "Invalid request.")
    }

    @Test func longSystemTextIsKeptToOneSafeLine() {
        let f = unexpected(NSError(domain: "example.com", code: 1, userInfo: [NSLocalizedDescriptionKey: String(repeating: "x", count: 500) + "\u{202E}"]))
        #expect(f.message.count == 200)
        #expect(!f.message.unicodeScalars.contains { $0.value == 0x202E })
    }
}
