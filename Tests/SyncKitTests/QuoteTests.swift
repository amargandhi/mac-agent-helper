import Foundation
import Testing
@testable import SyncKit

/// Swift reads a quote and the accent after it as one character, a shell does not.
@Test(arguments: ["plain", "it's", "''", "a'\u{301}; echo broken; echo '\u{301}b", "'\u{200D}$(echo broken)", "é ü \u{1F468}\u{200D}\u{1F469} \\ \" $HOME `id`", "line\nbreak"])
func quotedWordReachesTheShellUnchanged(_ s: String) throws {
    for shell in ["/bin/sh", "/bin/zsh", "/bin/bash"] {
        // Through standard input: Process splits accents from their letters in arguments.
        let p = Process(), input = Pipe(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: shell)
        p.standardInput = input
        p.standardOutput = out
        try p.run()
        try input.fileHandleForWriting.write(contentsOf: Data(("printf %s " + Quote.word(s) + "\n").utf8))
        try input.fileHandleForWriting.close()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        #expect(data == Data(s.utf8))
    }
}
