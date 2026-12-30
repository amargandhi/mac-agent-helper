import Foundation
import HelperCore

/// How far back History looks. Whole days, so its bars and its list are about the same chats.
enum ChatSpan: String, CaseIterable, Identifiable { case day, week, month, quarter, year
    var id: String { rawValue }
    var days: Int { switch self { case .day: 1; case .week: 7; case .month: 30; case .quarter: 90; case .year: 365 } }
}
/// What the list can be narrowed by. Each has one value at a time.
enum ChatField: String, CaseIterable, Identifiable { case account, model, app, project, mac, stop
    var id: String { rawValue } }
enum ChatScope: String, CaseIterable, Identifiable { case titles, messages, saved
    var id: String { rawValue } }

/// Which chats are shown. The helper does the narrowing, so the counts are of every chat and not of those already here.
struct ChatQuery: Equatable, Hashable {
    var span = ChatSpan.week, day: Range<Date>?, only: [ChatField: String] = [:]
    /// The chats one finding of a review rests on, and what to call them.
    var picked: [String]?, pickedTitle = "", pickedSpan: Range<Date>?
    static let unknown = "unknown"

    var isNarrowed: Bool { !only.isEmpty || day != nil || picked != nil }
    /// By anything else than a project.
    var isFiltered: Bool { day != nil || picked != nil || only.contains { $0.key != .project } }
    /// The same period without the filters, for the choices in the menus.
    var whole: ChatQuery { var q = ChatQuery(); q.span = span; return q }
    /// What the graph is of: the whole period, also while the list shows one day of it.
    var plot: ChatQuery { guard day != nil, picked == nil else { return self }; var q = self; q.day = nil; return q }
    /// As many days, just before the ones the graph is of. nil: what is shown was picked, and has nothing before it.
    func before(_ now: Date, _ c: Calendar = .current) -> ChatQuery? {
        guard picked == nil, span.days > 1 else { return nil }; var o = plot; let a = o.range(now, c).lowerBound
        o.day = (c.date(byAdding: .day, value: -span.days, to: a) ?? a)..<a; return o
    }
    func range(_ now: Date, _ c: Calendar = .current) -> Range<Date> {
        if let pickedSpan, picked != nil { return pickedSpan }
        if let day { return day }
        let today = c.startOfDay(for: now), from = c.date(byAdding: .day, value: 1 - span.days, to: today) ?? today
        return from..<(c.date(byAdding: .day, value: 1, to: today) ?? now)
    }
    func asked(_ now: Date, limit: Int = 200, after: String? = nil) -> RunQuery {
        let r = range(now); var q = RunQuery(from: r.lowerBound, to: r.upperBound, limit: limit)
        q.account = only[.account]; q.model = only[.model]; q.app = only[.app]; q.project = only[.project]; q.mac = only[.mac]; q.stop = only[.stop]; q.after = after
        if let picked { q.runs = picked; q.subagents = true }
        return q
    }
}
