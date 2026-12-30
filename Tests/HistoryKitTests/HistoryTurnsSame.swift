import Foundation
import HelperCore
import Testing
@testable import HistoryKit

/// Only what 30eda116 has as well, so the same file can be run there.
@Suite struct HistoryTurnsSame {
    /// Of two copies with the same date the one with the later path is kept, also when it holds less.
    @Test func whichCopyIsKept() async throws {
        let full = (0..<9).map { said("Pear number \($0)", "2026-05-01T10:00:0\($0)Z") }, day = at("2026-05-01T12:00:00Z")
        for names in [["x.jsonl.zst", "x.jsonl"], ["b/x.jsonl", "a/x.jsonl.zst"], ["b/x.jsonl", "a/x.jsonl"], ["other.jsonl", "a.jsonl.zst"]] {
            for whole in 0...1 {
                let m = try await UsageMac()
                for (i, name) in names.enumerated() {
                    let lines = i == whole ? full : Array(full.prefix(4))
                    try m.write(lines, name)
                    if name.hasSuffix(".zst") { try PackedChatTests.frame(lines.joined(separator: "\n") + "\n").write(to: m.chats.appending(path: name)) }
                    try m.date(name, day)
                }
                while await m.engine.index(deadline: 600) > 0 {}
                let rows = try await m.context.db.run("SELECT r.path,count(*) n FROM history_messages m JOIN history_runs r ON r.id=m.run GROUP BY 1")
                let kept = rows.map { "\($0["path"]?.string?.replacingOccurrences(of: m.chats.path + "/", with: "") ?? "") \($0["n"]?.int ?? 0)" }
                #expect(kept == ["\(names[0]) \(whole == 0 ? 9 : 4)"], "\(names), everything in \(names[whole])")
            }
        }
    }

    /// Run in the older version first and then in this one, with the same TURNS_ODD: the folder and its database stay.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TURNS_ODD"] != nil))
    func oddNamesFromAnOlderVersion() async throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["TURNS_ODD"]), directoryHint: .isDirectory)
        let isNew = !FileManager.default.fileExists(atPath: folder.path), m = try await UsageMac(in: folder)
        _ = Unmanaged.passRetained(m)      // it would take its folder away
        let names = ["caf\u{e9}", "cafe\u{301} two", "100% a?b#c", "%20", "a%2Fb", "line\nbreak", "\u{1f600}", " space ", "a:b", "a\\b", "~me", "\u{65e5}\u{672c}", "dir with space/\u{fc}%41", "d%/a;b&c=d", "\"quoted\""]
        if isNew { for (i, name) in names.enumerated() { try m.write([said("Pear \(i)").replacingOccurrences(of: "s1", with: "o\(i)")], name + ".jsonl") } }
        try await m.engine.prepare()
        let sql = "SELECT CAST(path AS BLOB) p,size,modified,complete,state FROM history_files ORDER BY 1"
        func rows() async throws -> [String] { try await m.context.db.run(sql).map { "\($0.sorted { $0.key < $1.key })" } }
        let before = try await rows()
        #expect(before.count == (isNew ? 0 : names.count))
        let changed = await m.engine.index(deadline: 600), after = try await rows()
        print("ODD \(isNew ? "made" : "looked at again"): \(before.count) rows before, \(after.count) after, \(changed) changed, same rows \(before == after)")
        #expect(after.count == names.count && (isNew || before == after))
    }
}
