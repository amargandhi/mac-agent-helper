import Foundation
import Testing
@testable import AppUI

@MainActor @Suite struct WatchPreviewClockTests {
    private let at = 1_800_000_007.0

    @Test func filmUsesOneMomentFromStartThroughBackToLive() {
        let store = WatchPreview.picture(at: Date(timeIntervalSince1970: at))
        let board = store.model.watchBoard
        WatchPreview.first.fill(board, at, entering: true)
        #expect(board.edge == at && board.summary.rate == nil)
        WatchPreview.live.fill(board, at, entering: true)
        board.entered()
        let rows = board.lanes.compactMap { WatchFigures.value(.tokens, $0.lane, board) }
        #expect(rows.count == 3)
        #expect(board.summary.rate == rows.reduce(0, +) && !board.summary.isPart)
        board.look(at: 0.5)
        board.back()
        #expect(board.span.end == at && board.summary.rate == rows.reduce(0, +))

        // A genuinely later edge still excludes every expired reading.
        let late = WatchRules.summary(board.lanes.map(\.lane), WatchSpan(end: at + 5, seconds: 300), at: nil)
        #expect(late.rate == nil && late.isPart && !late.pulse.isEmpty)
    }

    @Test func onlyTheMacWithCurrentTokenCountsContributes() throws {
        let board = WatchPreview.picture(at: Date(timeIntervalSince1970: at)).model.watchBoard
        WatchPreview.away.fill(board, at)
        let current = try #require(WatchFigures.value(.tokens, board.lanes[0].lane, board))
        #expect(board.summary.rate == current && board.summary.isPart && board.head.isPart)
    }
}
