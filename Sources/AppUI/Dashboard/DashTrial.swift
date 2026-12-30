import SwiftUI
import HelperCore

/// The main window with as many made-up chats as a busy half year leaves, for `--measure views`. Never used by the running app.
@MainActor public final class DashTrial {
    private let store: DashStore
    private var turn = 0
    public init(chats: Int) {
        store = DashPreview.overview.store
        guard chats > 0 else { return }
        let now = Date(), all = ChatPreview.facts(now, count: chats, days: 6)
        ChatPreview.fill(store.chats.reads, ChatQuery(), all, now); ChatPreview.fill(projects: store.chats.reads, all, now)
        store.reviews.keep(facts: all, titles: ChatPreview.titles(all)); store.draw(force: true)
    }
    public var view: AnyView { AnyView(DashboardRoot(store: store)) }
    public static let parts = DashPart.allCases.map(\.rawValue)
    public func go(_ part: String) { if let p = DashPart(rawValue: part) { store.go(p) } }
    /// What each reading of the helper does: a few figures of every Mac are different, and all else is as it was.
    public func reading() {
        turn += 1; guard var f = store.model.fleet else { return }
        for i in f.macs.indices { f.macs[i].host?.cpuPercent = Double(20 + (turn * 7 + i * 13) % 60); f.macs[i].takenAt = Date() }
        store.model.fleet = f; store.model.readAt = Date()
    }
    /// One reading in which nothing is different but its time.
    public func quiet() { store.model.readAt = Date() }
    /// The page's picture alone, as at each reading.
    public func draw() { store.draw(force: true) }
    /// The pointer on the page's own graph.
    public func point(_ x: Double?) {
        switch store.part {
        case .now: store.workCursor.preview = x
        case .limits: store.accountCursor.preview = x
        case .tokens: store.usageCursor.preview = x
        case .compare: store.macCursor.preview = x
        case .chats: store.chats.dayCursor.preview = x
        default: break
        }
    }
    public var hasGraph: Bool { [.now, .limits, .tokens, .compare, .chats].contains(store.part) }
    /// The next chat of the list is chosen, as the arrow keys do.
    public func choose(_ i: Int) { let r = store.chats.rows.filter { $0.fold.isEmpty }; guard !r.isEmpty else { return }; store.chats.choose([r[i % r.count].id]) }
    public func chooseNothing() { store.chats.choose([]) }
    public var rows: Int { store.chats.rows.count }
}
