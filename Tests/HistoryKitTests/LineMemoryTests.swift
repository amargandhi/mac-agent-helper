import Darwin
import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// A line with a picture in it can be megabytes long. The memory it needed is given back when the pass is over, and what is found is the same.
@Suite struct LineMemoryTests {
    private func line(_ n: Int, _ text: String, picture: Int = 0) -> String {
        let image = picture > 0 ? #",{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(String(repeating: "iVBORw0K", count: picture / 8))"}}"# : ""
        return #"{"type":"user","uuid":"p\#(n)","sessionId":"s","turnOrigin":"human","timestamp":"2026-05-01T10:0\#(n):00.000Z","message":{"role":"user","content":[{"type":"text","text":"\#(text)"}\#(image)]}}"#
    }
    @Test func aLongLineLeavesNoMemoryBehind() async throws {
        let m = try await UsageMac(); try await m.engine.prepare(); let indexer = await m.engine.indexer, path = m.chats.appending(path: "a.jsonl").path
        func now() -> TranscriptFile { var s = stat(); lstat(path, &s); return TranscriptFile(path, s) }
        func isFound(_ words: String) async throws -> Bool { try await !m.engine.search(words, limit: 3).isEmpty }
        try m.write([line(1, "Harbour lights"), line(2, "Violet door", picture: 3 << 20)])
        _ = await indexer.scan([m.chats], until: .infinity, rest: 0)
        #expect(await indexer.held == 0); #expect(try await isFound("Harbour lights")); #expect(try await isFound("Violet door"))
        // The quick pass, for what was just written.
        try m.append(line(3, "Copper kettle", picture: 2 << 20) + "\n"); _ = await indexer.read([now()], until: .infinity, rest: 0)
        #expect(await indexer.held == 0); #expect(try await isFound("Copper kettle"))
        // An ordinary line needs little, and that is kept for the next.
        try m.append(line(4, "Paper boat") + "\n"); _ = await indexer.read([now()], until: .infinity, rest: 0)
        let held = await indexer.held; #expect(held > 0 && held < 1 << 18); #expect(try await isFound("Paper boat"))
    }
}
