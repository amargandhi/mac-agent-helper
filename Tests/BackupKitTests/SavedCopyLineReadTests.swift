import Foundation
import HelperCore
import Testing
@testable import BackupKit

@Suite struct SavedCopyLineReadTests {
    @Test func linesAcrossPiecesIncludingEmptyLines() {
        var carry = Data(), lines: [Data] = []
        let bytes = Data("one\n\n日本\nend".utf8)
        for byte in bytes { CopiesEngine.each(Data([byte]), &carry) { lines.append($0) } }
        #expect(lines == [Data("one".utf8), Data(), Data("日本".utf8)])
        #expect(carry == Data("end".utf8))
    }

    @Test func aMissingVersionNeverFallsBackToItsChatOrScansDrives() async throws {
        let rig = try await CopyRig()
        try await rig.on()
        try rig.write(rig.chat, CopyRig.said("Orchard"))
        let report = await rig.engine().run("asked")
        try #require(quiet(report))
        let copy = try #require(try await rig.copies().first)
        let asked = CopyFlag()
        rig.answers = { _, _ in asked.isSet = true; return true }
        let engine = rig.engine()
        await #expect(throws: Failure.self) { try await engine.lines(copy.chat) { _ in } }
        #expect(!asked.isSet)
        let read = CopyFlag()
        try await engine.lines(copy.id) { _ in read.isSet = true }
        #expect(asked.isSet && read.isSet)

        // Once the drive stops answering, the next background item shares
        // that answer. A failed read must not be reported as damage.
        rig.answers = { _, _ in asked.isSet = true; return false }
        let offline = rig.engine()
        asked.isSet = false
        await #expect(throws: Failure.self) { try await offline.lines(copy.id) { _ in } }
        #expect(asked.isSet)
        asked.isSet = false
        await #expect(throws: Failure.self) { try await offline.lines(copy.id) { _ in } }
        #expect(!asked.isSet)
        #expect(try await rig.db.run("SELECT 1 FROM copies_version WHERE damaged=1").isEmpty)
    }
}
