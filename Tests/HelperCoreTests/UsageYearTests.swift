import Foundation
import Testing
@testable import HelperCore

/// What is said of a year of days, without any screen and without a database.
struct UsageYearTests {
    private func calendar(_ zone: String) -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: zone)!; return c }
    private func at(_ s: String) -> Date { try! Date(s, strategy: .iso8601) }
    private func year(_ days: [(Int, Int)], from: String = "2026-01-01T00:00:00Z", to: String = "2026-01-20T12:00:00Z", now: String? = nil, zone: String = "UTC", first: String? = "2025-06-01T09:00:00Z", counted: @escaping (Int) -> Bool = { _ in true }) -> UsageYear {
        UsageYear(from: at(from), to: at(to), zone: zone, first: first.map(at), days: days.map { .init(n: $0.0, tokens: $0.1, chats: 1, usd: Double($0.1) / 100) }, models: [], distinctChats: 1, now: at(now ?? to), isCounted: counted)
    }

    @Test func twelveMonthsAndCalendarYears() throws {
        let london = calendar("Europe/London")
        var d = try UsageYear.dates(year: nil, now: at("2026-12-28T15:00:00Z"), london)
        #expect(d.from == at("2025-12-29T00:00:00Z") && d.to == at("2026-12-28T15:00:00Z"))
        // 29 February has no equal a year before; the day after 28 February is where the twelve months start.
        d = try UsageYear.dates(year: nil, now: at("2028-02-29T08:00:00Z"), london); #expect(d.from == at("2027-03-01T00:00:00Z"))
        d = try UsageYear.dates(year: 2024, now: at("2026-12-28T15:00:00Z"), london); #expect(d.from == at("2024-01-01T00:00:00Z") && d.to == at("2025-01-01T00:00:00Z"))
        #expect(throws: Failure.self) { try UsageYear.dates(year: 2027, now: at("2026-12-28T15:00:00Z"), london) }
        // Whole weeks: Monday 28 December 2026 is the first day of its week here, and the second where weeks start on Sunday.
        for (first, from) in [(2, "2026-12-14T00:00:00Z"), (1, "2026-12-13T00:00:00Z")] {
            var c = london; c.firstWeekday = first; d = try UsageYear.dates(year: nil, weeks: 3, now: at("2026-12-28T15:00:00Z"), c); #expect(d.from == at(from) && d.to == at("2026-12-28T15:00:00Z"))
        }
        #expect(throws: Failure.self) { try UsageYear.dates(year: nil, weeks: 54, now: at("2026-12-28T15:00:00Z"), london) }; #expect(throws: Failure.self) { try UsageYear.dates(year: 2025, weeks: 3, now: at("2026-12-28T15:00:00Z"), london) }
        let leap = year([(59, 5)], from: "2024-01-01T00:00:00Z", to: "2025-01-01T00:00:00Z", now: "2026-01-01T00:00:00Z", first: "2024-01-01T00:00:00Z")
        #expect(leap.length == 366 && leap.months.count == 12 && leap.start(of: 59) == at("2024-02-29T00:00:00Z") && leap.months[1].to - leap.months[1].from == 28 && leap.months[1].tokens == 5)
        #expect(leap.years == [2024, 2025, 2026] && leap.current == nil)
    }
    @Test func daysStayDaysWhenTheClocksChange() {
        // London: 29 March 2026 has 23 hours and 25 October has 25.
        let y = year([(86, 1), (87, 2), (88, 3), (297, 4)], from: "2026-01-01T00:00:00Z", to: "2026-12-31T12:00:00Z", zone: "Europe/London", first: "2026-01-01T09:00:00Z"), c = y.calendar
        #expect(y.length == 365)
        for n in 0..<y.length { #expect(c.component(.hour, from: y.start(of: n)) == 0 && c.component(.dayOfYear, from: y.start(of: n)) == n + 1) }
        #expect(y.longest == .init(86, 88) && y.start(of: 88) == at("2026-03-29T23:00:00Z") && y.start(of: 298) == at("2026-10-26T00:00:00Z"))
        #expect(y.months.map(\.from) == [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334] && y.months.last?.to == 364)
    }
    @Test func levelsAreThePersonsOwnQuarters() {
        // One huge day is one dark square, and the others keep their steps.
        let y = year([(0, 10), (1, 20), (2, 30), (3, 40), (4, 50), (5, 60), (6, 70), (7, 9_000_000)])
        #expect(y.days.map { $0.level(.tokens) } == [1, 1, 2, 2, 3, 3, 4, 4] && y.tokens.steps == [20, 40, 60] && y.tokens.busiest == 7)
        #expect(y.days.map { $0.level(.cost) } == y.days.map { $0.level(.tokens) } && y.days.allSatisfy { $0.level(.chats) == 4 }, "days that are all alike are all the most there was")
        #expect(year([(3, 5)]).days[0].level(.tokens) == 4)
        #expect(year([(0, 1), (1, 2)]).days.map { $0.level(.tokens) } == [1, 4])
    }
    @Test func emptyDaysSayWhy() {
        let y = year([(6, 5), (8, 5)], first: "2026-01-05T09:00:00Z") { $0 != 9 && $0 != 10 }
        #expect(y.gaps == [.init(0, 3, .before), .init(4, 5, .none), .init(7, 7, .none), .init(9, 10, .unknown), .init(11, 19, .none)])
        #expect(year([], first: nil).gaps == [.init(0, 19, .before)] && year([], first: nil).tokens.total == 0 && year([], first: nil).years.isEmpty)
        let m = year([(40, 5)], to: "2026-05-20T12:00:00Z", first: "2026-02-10T09:00:00Z") { $0 != 100 }; #expect(m.months.map(\.why) == [.before, nil, .some(.none), .unknown, .some(.none)])
        #expect(y.gaps.reduce(0) { $0 + $1.to - $1.from + 1 } + y.days.count == y.length, "every day is said once")
    }
    @Test func runsOfDays() {
        var y = year([(0, 1), (1, 1), (2, 1), (10, 1), (11, 1), (12, 1), (18, 1), (19, 1)])
        #expect(y.longest == .init(10, 12) && y.current == .init(18, 19) && y.active == 8, "of two as long, the later one")
        y = year([(17, 1), (18, 1)]); #expect(y.current == .init(17, 18), "today has nothing yet, which does not end it")
        y = year([(16, 1), (17, 1)]); #expect(y.current == nil && y.longest == .init(16, 17))
        y = year([(18, 1), (19, 1)], now: "2026-05-01T00:00:00Z"); #expect(y.current == nil, "the period is over")
        // At the first moment of a day the period ends with the day before.
        y = year([(18, 1)], to: "2026-01-20T00:00:00Z", now: "2026-01-21T09:00:00Z"); #expect(y.length == 19 && y.current == nil)
    }
    @Test func aDayWithoutAPriceIsNotFree() {
        let days: [UsageYear.Day] = [.init(n: 0, tokens: 10, chats: 1, usd: 2), .init(n: 1, tokens: 30, chats: 2, usd: nil, isFloor: true), .init(n: 2, tokens: 20, chats: 1, usd: 5)]
        let y = UsageYear(from: at("2026-01-01T00:00:00Z"), to: at("2026-01-03T12:00:00Z"), zone: "UTC", first: at("2026-01-01T09:00:00Z"), days: days, models: [], distinctChats: 3, now: at("2026-01-03T12:00:00Z")) { _ in true }
        #expect(y.cost.total == 7 && y.cost.isFloor == true && y.days[1].level(.cost) == 0 && y.days[1].level(.tokens) == 4 && y.months[0].isFloor == true && y.tokens.isFloor == nil)
    }
    @Test func theAnswerIsSmallAndComesBackWhole() throws {
        let y = year((0..<365).map { ($0, 1_000_000_000 + $0 * 7919) }, from: "2025-12-29T00:00:00Z", to: "2026-12-28T12:00:00Z"), data = try Wire.encoder().encode(y)
        #expect(try Wire.decoder().decode(UsageYear.self, from: data) == y); #expect(data.count < 40_000, "\(data.count)")
    }
}
