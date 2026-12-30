import SwiftUI
import HelperCore

/// Graphs from made-up data that can be replayed, for the drawing mode (`--render DIR --replay [name]`) and the timing run (`--measure replay`). Never used by the running app.
@MainActor public struct ReplayScene {
    public let name: String, view: AnyView, size: CGSize
    let cursor: ChartCursor
    /// What the view only points at.
    var keeps: AnyObject?
    private var r: Replay { cursor.replay }
    public func play() { r.begin(still: false) }
    public func still() { r.begin(still: true) }
    public func pause() { r.pause() }
    public func resume() { r.resume() }
    public func loop() { r.toggleLoop() }
    public func step(_ n: Int) { r.step(n) }
    public func seek(_ x: Double) { r.seek(x) }
    public func stop() { r.stop() }
    public var isOn: Bool { r.isOn }
    public var seconds: Double { r.track?.seconds ?? 0 }
    /// Where the head ought to be by the clock, and where the screen has it.
    public var share: Double { r.share }
    public var shown: Double? { r.stage?.shownShare }

    /// The window is beside the screen, where nobody could see it, and is filmed all the same.
    public static func filmed() { Replay.isFilmed = true }
    public static var all: [ReplayScene] {
        func store(_ p: DashPreview, _ change: (DashStore) -> Void = { _ in }) -> DashStore { let s = p.store; change(s); s.draw(force: true); return s }
        let usage = store(.usage) { $0.pick(range: .days30) }, days = store(.days), limit = store(.accounts), week = store(.weeks), macs = store(.five), mac = store(.mac), drive = store(.driveOpen), panel = PanelPreview.graphProjects.store, chats = store(.agents), chat = store(.run), menu = ChartCursor(), nine = ChartCursor()
        var out: [ReplayScene] = [
            .init(name: "usage", view: AnyView(UsagePage(store: usage)), size: .init(width: 940, height: 820), cursor: usage.usageCursor),
            .init(name: "drive", view: AnyView(MacsPage(store: drive)), size: .init(width: 980, height: 900), cursor: drive.driveCursor),
            .init(name: "panel", view: AnyView(PanelRoot(store: panel)), size: .init(width: 380, height: 640), cursor: panel.graphCursor),
            .init(name: "history", view: AnyView(ChatsPage(store: chats)), size: .init(width: 1100, height: 620), cursor: chats.chats.dayCursor),
            .init(name: "chat", view: AnyView(ChatsPage(store: chat)), size: .init(width: 1180, height: 820), cursor: chat.chats.storyCursor),
            .init(name: "days", view: AnyView(UsagePage(store: days)), size: .init(width: 940, height: 820), cursor: days.usageCursor),
            .init(name: "limit", view: AnyView(AccountsPage(store: limit)), size: .init(width: 980, height: 640), cursor: limit.accountCursor),
            .init(name: "weeks", view: AnyView(AccountsPage(store: week)), size: .init(width: 980, height: 900), cursor: week.pastCursor),
            .init(name: "macs", view: AnyView(MacsPage(store: macs)), size: .init(width: 980, height: 760), cursor: macs.macCursor),
            .init(name: "mac", view: AnyView(MacsPage(store: mac)), size: .init(width: 980, height: 860), cursor: mac.macCursor),
            .init(name: "nine", view: AnyView(Card { chart(nine) }.padding(20)), size: .init(width: 980, height: 400), cursor: nine)]
        if let l = AllowanceLine(ChartSamples.allowance("lost")), l.isEnough {
            out.append(.init(name: "small", view: AnyView(LimitLine(id: "replay.small", title: "43% left over", caption: "Week", colour: l.hue.solid, points: l.points, forecast: l.forecast, value: F.percent((l.used ?? 0) * 100), start: l.began, reset: l.when(l.resets), spoken: "", height: 72, percent: { F.percent($0 * 100) }, time: { l.when(l.date($0)) }, cursor: menu).padding(16)), size: .init(width: 320, height: 190), cursor: menu))
        }
        return out
    }
    /// Nine lines over 30 days: as much as any page can show at once, and more than any does.
    static func lines(_ n: Int, _ days: Int) -> [RunningLine] {
        let names = ["Harness", "Website", "Helper", "Trailer", "Colour", "Docs", "Tests", "Notes", "Others"]
        return (0..<n).map { k in
            let used = (0..<days).map { d in max(0, sin(Double(d) * (0.35 + 0.09 * Double(k)) + Double(k))) * Double(n + 2 - k) * 9 }
            return .init(id: "l\(k)", name: names[k % names.count], colour: k < 5 ? ProjectInk.colour(k) : k == 8 ? ProjectInk.others : [Hue.claude.solid, Hue.codex.solid, Hue.google.solid][k % 3], points: RunningLine.adding(used.enumerated().map { (x: Double($0.offset + 1) / Double(days), used: $0.element) }))
        }
    }
    private static func chart(_ c: ChartCursor) -> some View {
        let start = Date.now.addingTimeInterval(-30 * 86400), day = { (x: Double) in F.date(start.addingTimeInterval(x * 30 * 86400)) }
        return RunningChart(id: "replay.nine", lines: lines(9, 30), caption: "30 days", ticks: [0, 0.25, 0.5, 0.75, 1].map { .init(x: $0, text: day($0)) }, question: "", finding: "", height: 240, figure: Figures.dollars, time: day, cursor: c)
    }
}
