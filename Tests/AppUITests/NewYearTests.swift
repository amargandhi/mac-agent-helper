import Foundation
import HelperCore
import Testing
@testable import AppUI

@Suite struct NewYearFigures {
    let midnight = Date(timeIntervalSince1970: 1_798_761_600)

    @Test(arguments: [3, 7, 8])
    func januarySeenFromDecember(_ days: Int) throws {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        let now = try #require(c.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 12)))
        let end = try #require(c.date(byAdding: .day, value: days, to: now))
        let date = Date.FormatStyle(locale: Figures.locale)
        let clock = date.hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits)
        let expected = days <= 7 ? end.formatted(clock.weekday(.abbreviated))
                                 : end.formatted(clock.day().month(.abbreviated).year())
        #expect(Figures.when(end, now: now) == expected)
        #expect(PanelWords.when(end, now: now) == expected)
        #expect(Figures.day(end, now: now) == end.formatted(date.day().month(.abbreviated).year()))
        let chart = F.when(end, now)
        if days <= 7 { #expect(chart.contains(end.formatted(date.weekday(.abbreviated)))) }
        else { #expect(chart.contains(end.formatted(date.year()))) }
    }

    @Test func allowanceUntilJanuarySecond() throws {
        let now = midnight - 86400, end = midnight + 86400
        let w = LimitWindow(id: "week", title: "Week", usedPercent: 40, resetsAt: end, durationSeconds: 604_800)
        let a = AccountUsage(id: "codex/a", provider: .codex, displayName: "Example",
                             limits: .init([w], state: .live, at: now, source: "test"))
        let it = try #require(AllowanceFacts.allowance(w, of: a, hue: .plain, now: now, down: false))
        #expect(it.from == end - 604_800 && it.resets == end)
        #expect(it.hours == 48 && it.need == 1.25)
        #expect(w.ahead(at: now) != nil && w.ahead(at: end) == nil)
        #expect(AllowanceFacts.allowance(w, of: a, hue: .plain, now: end, down: false) == nil)
    }
}
