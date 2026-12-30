import Foundation
import Testing
import HelperCore
@testable import AppUI

@Suite @MainActor struct LimitSharePreviewTests {
    @Test func roundedSharesMatchMeterAndEachOther() {
        // Two Macs and Other, shown under a meter that rounds 52.9 down to 52.
        let strip = AccountsPicture.wholeShares([30.8, 12.4, 9.7])
        #expect(strip == [31, 12, 9])
        #expect(strip.reduce(0, +) == 52)
        let local = strip.dropLast().reduce(0, +)
        #expect(AccountsPicture.wholeShares([21.6, 21.6], subtotal: local) == [22, 21])
        #expect(AccountsPicture.wholeShares([30.999999999999996, 12, 9]) == [31, 12, 9])
        #expect(AccountsPicture.wholeShares([30.5, 12.5, 0]) == [31, 12, 0])
    }

    @Test func fiveRowsIncludeTheTailAndItsRange() throws {
        let seed = try #require(DashPreview.elsewhere.store.accounts.limit?.share?.byProject?.first)
        let parts = (1...7).reversed().map { i in
            var part = seed
            part.name = String(i)
            part.points = .init(middle: Double(i), low: Double(i) / 2, high: Double(i) * 2)
            return part
        }
        let five = Array(parts.prefix(5))
        #expect(AccountsPicture.detailRows(five) == five)
        let rows = AccountsPicture.detailRows(parts)
        #expect(rows.count == 5 && rows.prefix(4) == parts.prefix(4))
        #expect(rows.last?.name == say("Usage.others"))
        #expect(rows.last?.points == Capacity.Range(middle: 6, low: 3, high: 12))
    }

    @Test func oneWeekInThreeStates() throws {
        for preview in [DashPreview.elsewhere, .elsewhereOpen, .elsewhereUnknown] {
            let store = preview.store, picture = store.accounts
            let share = try #require(picture.limit?.share)
            #expect(picture.rows.count == 1 && picture.limit?.id == "week")
            #expect((store.openLimitShare != nil) == (preview == .elsewhereOpen))
            if preview == .elsewhereUnknown {
                #expect(!share.hasOther && share.why == .countBehind)
            } else {
                #expect(share.byMac?.map(\.name) == ["Pro", "mini"])
                #expect(share.byMac?.map { $0.points.middle.rounded() } == [31, 12])
                #expect(share.other?.middle == 9 && share.quietRises?.count == 1)
            }
        }
    }
}
