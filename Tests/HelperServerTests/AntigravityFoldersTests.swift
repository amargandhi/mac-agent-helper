import Foundation
import Testing
@testable import BackupKit
@testable import HistoryKit

/// What the search reads is also what is saved.
@Suite struct AntigravityFoldersTests {
    @Test func savingKnowsEveryFolderTheSearchReads() {
        let read = Set(HistoryEngine.gravity("/made-up")), saved = Set((Source.variants.map { ".gemini/" + $0 } + Source.further.map(\.path)).map { "/made-up/" + $0 + "/brain" })
        #expect(read == saved)
    }
}
