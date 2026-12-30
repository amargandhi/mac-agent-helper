import Foundation
import HelperCore
@testable import HistoryKit
import Testing

@Suite struct WorkFoldersTests {
    @Test func foldersOfChatsTheNewestFirst() async throws {
        let m = try await UsageMac("one"), h = m.home
        try m.write([said("x"), reply("r1", "2026-05-01T10:00:00Z", new: 1, out: 0, session: "chat-aaaa", cwd: "\(h)/Park")], "projects/-box/a.jsonl")
        try await m.count(); let f = await m.engine.workFolders(days: 36500, limit: 10); #expect(f == ["\(h)/Park"], "\(f)")
        #expect(await m.engine.workFolders(days: 36500, limit: 0).isEmpty)
    }
}
