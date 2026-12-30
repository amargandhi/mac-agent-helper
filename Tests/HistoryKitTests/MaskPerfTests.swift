import Foundation
import Testing
@testable import HistoryKit

/// Synthetic messages with a long preamble, as in a code or build transcript.
@Suite struct MaskPerfTests {
    private static let prose = String(repeating: "The orchard map is ready. See /src/Map.swift.\n", count: 24)
    private static let unicode = String(repeating: "地図 🌳 cafe\u{301} — Straße\r\n", count: 40)

    /// These cases have no overlapping login names, so both modes must match
    /// the frozen version, including the original spelling of unmasked words.
    private func check(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let expected = FrozenClean.masked(text)
        let actual = Clean.masked(text)
        #expect(actual.utf8.elementsEqual(expected.utf8), sourceLocation: sourceLocation)
        let once = Clean.masked(text, classes: [.all, .once])
        #expect(once.utf8.elementsEqual(expected.utf8), sourceLocation: sourceLocation)
    }

    @Test func candidatesAtTheEndOfALongMessage() {
        for prefix in [Self.prose, Self.unicode] {
            for candidate in [
                "token counting", "basic settings", "token = Z9ExampleOnly",
                "op_ExampleOnly42", "a@example.test", "https://u:ExampleOnly42@host/",
                "eyJExampleOnly.a.b", "Bearer ExampleOnly42", "-----BEGIN X-----\nExampleOnly42",
                "paßword: ExampleOnly42", "pass\u{200B}word: ExampleOnly42", "a\0b",
                "password='ExampleOnly42'\nrepeat ExampleOnly42",
            ] {
                check(prefix + candidate)
            }
        }
    }

    @Test func aMissMustCheckOtherLocationsAndKeepTheLeftBoundary() {
        // A key prefix in the middle of a word cannot start a key. A later
        // candidate may still make the full message eligible for masking.
        let nearMiss = "ask-ExampleOnly42 basic ~~~~~~ "
        check(Self.prose + nearMiss)
        for distance in [63, 64, 65, 511, 512, 513] {
            let gap = String(repeating: " ", count: distance)
            let text = Self.unicode + nearMiss + gap + "sk-ExampleOnly99"
            check(text)
            #expect(Clean.masked(text).hasSuffix(Clean.mark))
            check(Self.prose + "https://" + gap + "a@example.test")
            check(Self.prose + "Bearer" + gap + "ExampleOnly42")
        }
    }

    @Test func runThresholdsAndHashContext() {
        for n in [31, 32, 33, 39, 40, 41] {
            for before in ["", "commit ", "key "] {
                let prefix = Self.unicode + before
                check(prefix + String(repeating: "a", count: n))
                check(prefix + String(repeating: "G", count: n - 1) + "9")
                check(prefix + String(repeating: "g", count: n - 1) + "+")
            }
        }
        check(Self.prose + "testDetectsRepeatedUpdatesWhenTheDocumentIsOpenedInTheCurrentWindow")
    }

    @Test func messageSizeAndMultibyteBoundaries() {
        for size in [511, 512, 513, 1024] {
            for tail in ["👋 sk-ExampleOnly42", "e\u{301} token = ExampleOnly42", "地図 🌳 a@example.test"] {
                check(String(repeating: " ", count: size - tail.utf8.count) + tail)
            }
        }
    }

    /// Run in release on both revisions. No timing threshold on shared machines.
    @Test(.enabled(if: MaskParityTests.bench)) func sparseAndDenseCandidates() {
        let line = "Check the build and run the newest test in Sources/Module/Tests.swift. The summary says all 88 tests pass, working directory src_dir and project.\n"
        let body = String(repeating: line, count: 256)
        let cases = [
            ("plain", body), ("late assignment", body + " token = F9MadeUp1"),
            ("late key", body + " op_exampletests"), ("late mail", body + " someone@example.test"),
            ("midpoint", body + " token = F9MadeUp1 " + body),
            ("false alarm", body + "ask-ExampleOnly42 basic ~~~~~~ "),
            ("dense", String(repeating: line + " token counting\n", count: 256)),
        ]
        for (name, text) in cases {
            let size = Clean.masked(text).utf8.count
            var total = 0
            let samples = (0..<7).map { _ in
                MaskParityTests.Speed.time {
                    for _ in 0..<8 { total &+= Clean.masked(text).utf8.count }
                }
            }
            #expect(total == size * 56)
            print("MASK \(name) \(text.utf8.count) bytes, median \(samples.sorted()[3] * 1e6 / 8) µs per message")
        }
    }
}
