import Foundation
import Testing
import HelperCore
@testable import BackupKit

/// What a Mac that is carried for says of a file on the drive here. A length below nothing is its mistake, and must not end this helper.
@Suite struct FarFileTests {
    @Test(arguments: [Int64.min, -1]) func aLengthThatCannotBe(_ n: Int64) async throws {
        let r = try await CopyRig(), f = try OriginalsFolderOnDrive(r.place, level: .all, mac: "pro", writer: r.writer), d = Data("one\n".utf8)
        let put = try f.place("claude/x.jsonl", modified: 1_700_000_000, stamp: Date()) { put in try d.withUnsafeBytes { try put($0) } }
        var was = SavedOriginal(mark: "", src: 4, srcSum: put.sum, dst: 4, dstSum: put.sum, state: put.state, at: 0, modified: 1_700_000_000, tail: put.tail)
        #expect(f.longer("claude/x.jsonl", was) == 0); was.dst = n; #expect(f.longer("claude/x.jsonl", was) == nil)
    }
}
