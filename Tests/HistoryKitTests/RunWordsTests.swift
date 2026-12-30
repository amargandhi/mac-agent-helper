import Foundation
import HelperCore
@testable import HistoryKit
import Testing

/// The two ends of a chat, in its own words. Every chat here is made up.
@Suite struct RunWordsTests {
    @Test func theFirstPromptAndTheLastReply() async throws {
        let f = try Fixture(); try f.write(prompt + assistant(8) + assistant(7, id: "next", hour: 1)); #expect(await f.index() == 1)
        let w = try await f.engine.runWords(try #require(await f.runs().first).id)
        #expect(w.first == "Find the orchard map." && w.last?.contains("waterfall") == true); #expect(try await f.engine.runWords("nobody") == RunWords())
    }
    @Test func whatCouldHoldAKeyIsLeftOutWhole() {
        #expect(HistoryEngine.plain("Use this.\n\npassword: made-up-one") == nil && HistoryEngine.plain("\n \n") == nil)
        #expect(HistoryEngine.plain("## Done\n\n- **Three** pages are `ready`.\n```\n") == "Done - Three pages are ready."); #expect(HistoryEngine.plain(String(repeating: "words ", count: 900))?.count == RunWords.most)
    }
}
