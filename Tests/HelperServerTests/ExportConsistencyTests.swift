import Foundation
import HelperCore
@testable import HelperServer
import Testing

@Suite struct ExportConsistencyTests {
    /// The count is cached. On a changed page the 501st run has moved above the cursor.
    private actor MovingRuns: FactSource {
        let changes: Int
        private(set) var attempts = 0
        init(changes: Int) { self.changes = changes }
        func runs(_ q: RunQuery, titles: Bool) async throws -> RunFactPage {
            if q.uses != true {
                attempts += 1
                return RunFactPage(runs: [MadeUp.run(0)], next: "1", total: 501)
            }
            if q.after == nil {
                let tie = Date(timeIntervalSince1970: 1_700_000_000)
                let rows = (0..<500).map { i in MadeUp.run(i) { $0.lastRequest = tie } }
                return RunFactPage(runs: rows, next: "500", total: 501)
            }
            return RunFactPage(runs: attempts <= changes ? [] : [MadeUp.run(500)], total: 501)
        }
        func periods(from: Date, to: Date) async throws -> [LimitPeriod]? { nil }
        func specs() async throws -> [MacSpec]? { nil }
    }

    private func continuation(_ a: Answer) throws -> [String: JSONValue] {
        let next = try #require(a.data?["next"]?.string, "\(a.error?.message ?? "No next page")")
        #expect(next.utf8.count <= 400)
        return ["what": "runs", "range": "custom", "from": try #require(a.data?["from"]),
                "to": try #require(a.data?["to"]), "after": .string(next)]
    }

    @Test func missingRunWithCachedCountStopsTheStream() async throws {
        let r = try await Rig(); defer { r.done() }
        r.server.router.factPlace.source = MovingRuns(changes: 1)
        let header = await r.ask("export", ["what": "runs"])
        let first = await r.ask("export", try continuation(header))
        let last = await r.ask("export", try continuation(first))
        #expect(last.error?.code == .stale)
        #expect(last.data == nil)
    }

    @Test(arguments: [false, true])
    func sameCountChangeInvalidatesCursor(external: Bool) async throws {
        let (r, _) = try await ExportTests.rig(501); defer { r.done() }
        let header = await r.ask("export", ["what": "runs"])
        let first = await r.ask("export", try continuation(header))
        let request = try continuation(first)
        let writer = try external ? Database(path: r.folder.appending(path: "h.sqlite").path) : r.ctx.db
        try await writer.set("records.change", UUID().uuidString)
        let last = await r.ask("export", request)
        #expect(last.error?.code == .stale)
        #expect(last.data == nil)
    }

    @Test func repeatedBoundaryRunCannotReplaceTheLastRun() async throws {
        let (r, source) = try await ExportTests.rig(501); defer { r.done() }
        let header = await r.ask("export", ["what": "runs"])
        let first = await r.ask("export", try continuation(header))
        source.all.swapAt(499, 500)
        let last = await r.ask("export", try continuation(first))
        #expect(last.error?.code == .stale)
    }

    @Test(arguments: ["jsonl", "sqlite"])
    func secondDriftPublishesNothing(format: String) async throws {
        let r = try await Rig(); defer { r.done() }
        let source = MovingRuns(changes: 2), out = r.folder.appending(path: "out")
        r.server.router.factPlace.source = source
        r.server.router.factPlace.home = r.folder.path
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let a = await r.ask("export-file", ["what": "runs", "format": .string(format), "folder": .string(out.path)])
        #expect(a.error?.code == .stale)
        #expect(await source.attempts == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: r.ctx.folder.appending(path: "exports").path).isEmpty)
    }

    @Test func retryStartsWithANewDraft() async throws {
        let r = try await Rig(); defer { r.done() }
        let source = MovingRuns(changes: 1)
        r.server.router.factPlace.source = source
        r.server.router.factPlace.home = r.folder.path
        let a = await r.ask("export-file", ["what": "runs", "format": "jsonl", "folder": .string(r.folder.path)])
        let path = try #require(a.data?["path"]?.string)
        let rows = try Data(contentsOf: URL(fileURLWithPath: path)).split(separator: 10).map { try Wire.decoder().decode(JSONValue.self, from: $0) }
        let ids = rows.filter { $0["record"] == "run" }.compactMap { $0["run_id"]?.string }
        #expect(ids == (0...500).map { "pro/run-\($0)" })
        #expect(rows.last?["complete"] == true)
        #expect(rows.last?["records"] == .number(Double(rows.count - 1)))
        #expect(await source.attempts == 2)
    }

    @Test func aCancelledDraftIsNeverNamed() async throws {
        let r = try await Rig(); defer { r.done() }
        let folder = r.folder
        let cancelled = try await Task {
            let file = try ExportFile(.jsonl, in: folder)
            try file.add([.object(["record": "end", "complete": true, "records": 0])])
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try file.finish("cancelled", in: folder)
                return false
            } catch is CancellationError { return true }
        }.value
        #expect(cancelled)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "cancelled.jsonl").path))
    }

    @Test func changingTitlePermissionOrFiltersCannotResumeAPage() async throws {
        let (r, _) = try await ExportTests.rig(2); defer { r.done() }
        let header = await r.ask("export", ["what": "runs"])
        let original = try continuation(header)
        var changed = original; changed["with"] = "titles"
        #expect(await r.ask("export", changed).error?.code == .stale)
        changed = original; changed["project"] = "alpha"
        #expect(await r.ask("export", changed).error?.code == .stale)
    }

    @Test(arguments: [ExportFile.Format.jsonl, .sqlite])
    func rejectedRecordCannotLeaveAPublishableDraft(format: ExportFile.Format) async throws {
        let r = try await Rig(); defer { r.done() }
        let file = try ExportFile(format, in: r.folder)
        #expect(throws: Failure.self) { try file.add([.null]) }
        #expect(throws: Failure.self) { _ = try file.finish("bad", in: r.folder) }
    }
}
