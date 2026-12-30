#if !DEBUG
import Foundation
import HelperCore
import Synchronization
import Testing
@testable import HistoryKit

/// The same made-up day with the looks at the checkouts: JOBDAY=FOLDER. Git itself is not in this target, so every look is written to FOLDER/looks, and
/// JobGitCostTests (MacKit) asks git exactly those afterwards.
@Suite(.serialized) struct JobDayTests {
    final class Diary: CheckoutLooking, Sendable {
        let list = Mutex<[String]>([]), tops: [String]
        init(_ tops: [String]) { self.tops = tops }
        func look(checkout folder: String, since: String?) async -> CheckoutLook? {
            list.withLock { $0.append("\(tops.firstIndex(of: folder) ?? -1) \(since == nil ? 0 : 1)") }
            var look = CheckoutLook(head: String(repeating: "a", count: 40), branch: "main", uncommitted: 0); if since != nil { look.files = 3; look.added = 12; look.removed = 2 }
            return look
        }
        func files(of commits: [String], in folder: String) async -> [JobCard.Commit] { [] }
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["JOBDAY"] != nil)) func aDayWithLooks() async throws {
        let base = URL(fileURLWithPath: ProcessInfo.processInfo.environment["JOBDAY"]!), time = Mutex(0.0)
        // Checkouts as WorkFolder finds them: a folder with a .git in it is enough for that.
        let tops = try (0..<24).map { i in let u = base.appending(path: "place\(i)"); try FileManager.default.createDirectory(at: u.appending(path: ".git"), withIntermediateDirectories: true); return try #require(try SafePath(home: NSHomeDirectory()).resolve(u.path)) }
        let diary = Diary(tops)
        JobCostTests.place = { tops[$0 % tops.count] }
        JobCostTests.clock = { t in time.withLock { $0 = t } }
        JobCostTests.begin = { m in
            let book = await m.engine.usageCounter().store.jobs
            time.withLock { $0 = JobCostTests.day }; book.clock = { time.withLock { $0 } }; book.use(diary, m.context.db)
        }
        JobCostTests.beat = { m, _ in await m.engine.usageCounter().store.jobs.beat() }
        defer { JobCostTests.place = nil; JobCostTests.clock = nil; JobCostTests.begin = nil; JobCostTests.beat = nil }
        try await JobCostTests().aMadeUpDay()
        let looks = diary.list.withLock { $0 }
        try Data((looks.joined(separator: "\n") + "\n").utf8).write(to: base.appending(path: "looks"))
        print("LOOKS all=\(looks.count) at_the_end_with_a_comparison=\(looks.count { $0.hasSuffix(" 1") })")
        #expect(!looks.isEmpty && !looks.contains { $0.hasPrefix("-1") })
    }
}
#endif
