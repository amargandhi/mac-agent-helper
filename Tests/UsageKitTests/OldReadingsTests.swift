import Foundation
import HelperCore
import Testing
@testable import UsageKit

struct OldReadingsTests {
    private struct Home {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        var bar: URL { root.appending(path: "Library/Application Support/CodexBar/usage-history.jsonl") }
        var claude: URL { root.appending(path: "Library/Application Support/Claude/plan-usage-history.json") }
        var file: URL { root.appending(path: "test.sqlite") }
        let db: Database
        init() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            db = try Database(path: root.appending(path: "test.sqlite").path)
            for url in [bar, claude] {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
        }
        func done() { try? FileManager.default.removeItem(at: root) }
        func save() async throws -> [OldReadingCount] {
            try await OldReadings.save(home: root, now: Date(timeIntervalSince1970: 1_800_000_000), db: db)
        }
        func periods() async throws -> [LimitPeriod] {
            try await db.reading { try LimitLog.periods(old: .distantPast, now: Date(timeIntervalSince1970: 1_800_000_000), $0) }
        }
    }

    private func line(_ time: String, _ used: Int, _ end: String, provider: String = "codex", minutes: Int = 10080) -> String {
        """
        {"v":1,"provider":"\(provider)","windowKind":"secondary","windowMinutes":\(minutes),"sampledAt":"\(time)","usedPercent":\(used),"resetsAt":"\(end)","account":"NEVER_STORE_THIS_5839"}
        """
    }

    @Test func bothFilesNewYearAndPrivacy() async throws {
        let h = try Home()
        defer { h.done() }
        try await h.db.atomically { try LimitLog.prepare($0) }
        let start = "2026-12-28T10:00:00Z", end = "2027-01-04T10:00:00Z"
        let rows = [
            line("2027-01-04T09:00:00Z", 98, end), "{", line(start, 40, end),
            line(start, 32, end, provider: "foreign"), line(start, 101, end),
            line("2019-01-01T00:00:00Z", 1, end), line("2031-01-01T00:00:00Z", 2, end),
            line(start, 20, end, provider: "claude", minutes: 299)
        ]
        try Data(rows.joined(separator: "\n").utf8).write(to: h.bar)
        try Data("""
        {"version":1,"samples":[{"t":1780000000000,"u":{"fh":12,"sd":40},"organisation":"NEVER_STORE_THIS_5839"},
        {"t":1780000060000,"u":{"fh":11,"sd":42}},null,{"t":1780030060000,"u":{"fh":80,"sd":-1}}]}
        """.utf8).write(to: h.claude)
        let first = try await h.save(), again = try await h.save()
        #expect(first.map(\.new) == [3, 5])
        #expect(first.map(\.skipped) == [5, 2])
        #expect(first.first?.from?.ISO8601Format() == start)
        #expect(first.first?.to?.ISO8601Format() == "2027-01-04T09:00:00Z")
        #expect(again.map(\.duplicates) == [3, 5])
        #expect(again.allSatisfy { $0.new == 0 && $0.from == nil && $0.to == nil })
        let periods = try await h.periods()
        let week = try #require(periods.first { $0.account == "codex/unknown" })
        #expect(week.source == "codexbar" && week.window == "week" && week.most == 98)
        #expect(week.from.ISO8601Format() == start && week.resetsAt?.ISO8601Format() == end)
        #expect(week.first95 == first.first?.to && !week.complete)
        let short = periods.filter { $0.window == "5h" && $0.source == "claude_app" }
        #expect(short.map(\.most) == [80, 12])
        #expect(periods.filter { $0.account == "claude/unknown" }.allSatisfy { $0.resetsAt == nil && !$0.complete })
        #expect(LimitLog.merged(periods).isEmpty)
        for table in ["sample", "limit_period", "limit_plan"] {
            let rows = try await h.db.run("SELECT * FROM " + table)
            #expect(rows.isEmpty)
        }
        try await h.db.run("PRAGMA wal_checkpoint(TRUNCATE)")
        let bytes = try Data(contentsOf: h.file)
        #expect(bytes.range(of: Data("codexbar".utf8)) != nil)
        #expect(bytes.range(of: Data("NEVER_STORE_THIS_5839".utf8)) == nil)
    }

    @Test func alternatingResetsAndIncrementalImport() async throws {
        let h = try Home()
        defer { h.done() }
        let a = "2026-11-07T10:00:00Z", b = "2026-11-07T11:00:00Z"
        var rows = [line("2026-11-01T10:00:00Z", 40, a), line("2026-11-01T10:05:00Z", 12, b)]
        try Data(rows.joined(separator: "\n").utf8).write(to: h.bar)
        let first = try await h.save()
        #expect(first.map(\.skipped) == [0, 0] && first.map(\.missing) == [false, true])
        rows.append(line("2026-11-01T10:10:00Z", 90, "2026-11-07T10:02:00Z"))
        try Data(rows.joined(separator: "\n").utf8).write(to: h.bar)
        let second = try await h.save()
        #expect(second.first?.new == 1 && second.first?.duplicates == 2)
        let periods = try await h.periods()
        #expect(periods.compactMap(\.most).sorted() == [12, 90])
        #expect(periods.allSatisfy { $0.mixed == true && $0.account == "codex/unknown" })
        #expect(periods.first { $0.most == 90 }?.first80 != nil)
    }

    @Test func sizeLimitAndDamagedValues() async throws {
        let h = try Home()
        defer { h.done() }
        let row = line("2026-11-01T10:00:00Z", 40, "2026-11-07T10:00:00Z")
        try Data((row + "\n").utf8).write(to: h.bar)
        let file = try FileHandle(forWritingTo: h.bar)
        try file.truncate(atOffset: 20_000_001)
        try file.close()
        try Data(#"{"version":1,"samples":[{"t":1780000000000,"u":{"fh":"bad","sd":30}}]}"#.utf8).write(to: h.claude)
        let result = try await h.save()
        #expect(result.map(\.skipped) == [0, 1] && result.map(\.missing) == [true, false])
        #expect(result.map(\.new) == [0, 1])
    }

    @Test func knownResetUsesLiveCoverageRules() async throws {
        let h = try Home()
        defer { h.done() }
        let rows = (0...5).map { hour in
            line("2026-11-01T1\(hour):00:00Z", hour * 20, "2026-11-01T15:01:00Z", minutes: 300)
        }
        try Data(rows.joined(separator: "\n").utf8).write(to: h.bar)
        _ = try await h.save()
        let periods = try await h.periods()
        let p = try #require(periods.first)
        #expect(periods.count == 1 && p.complete && p.first80?.ISO8601Format() == "2026-11-01T14:00:00Z")
        #expect(p.hoursFull == 60.0 / 3600)
    }

    @Test func linkedFileAndLinkedDirectory() async throws {
        let h = try Home(), other = try Home()
        defer { h.done(); other.done() }
        let fm = FileManager.default
        try Data(line("2026-11-01T10:00:00Z", 40, "2026-11-07T10:00:00Z").utf8).write(to: other.bar)
        try Data(#"{"version":1,"samples":[{"t":1780000000000,"u":{"fh":12}}]}"#.utf8).write(to: other.claude)
        try fm.createSymbolicLink(at: h.bar, withDestinationURL: other.bar)
        try fm.removeItem(at: h.claude.deletingLastPathComponent())
        try fm.createSymbolicLink(at: h.claude.deletingLastPathComponent(), withDestinationURL: other.claude.deletingLastPathComponent())
        let result = try await h.save()
        #expect(result.map(\.missing) == [true, true] && result.map(\.skipped) == [0, 0])
        #expect(result.map(\.new) == [0, 0])
    }
}
