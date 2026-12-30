import SwiftUI
import HelperCore

/// The shared parts from made-up data, for the drawing mode. The words are samples and are never shown to a person.
@MainActor enum PartSheets {
    private static func money(_ v: Double) -> String { Figures.dollars(v) }
    private static func share(_ v: Double) -> String { Figures.percent(v) }
    private static func adds(_ v: [Double], to end: Double = 1) -> [UnitPoint2] { RunningLine.adding(v.enumerated().map { (x: end * Double($0.offset + 1) / Double(v.count), used: $0.element) }) }
    private static let projects: [RunningLine] = [
        .init(id: "a", name: "Harness", colour: ProjectInk.colour(0), points: adds([4, 0, 22, 30, 2, 0, 18, 41, 28, 6, 0, 35])),
        .init(id: "b", name: "Website", colour: ProjectInk.colour(1), points: adds([12, 9, 0, 0, 14, 20, 3, 0, 0, 31, 22, 10])),
        .init(id: "c", name: "Helper", colour: ProjectInk.colour(2), points: adds([0, 0, 0, 0, 0, 0, 0, 9, 20, 18, 15, 12])),
        .init(id: "d", name: "Trailer", colour: ProjectInk.colour(3), points: adds([0, 6, 14, 9, 3, 0, 0, 8, 11, 7, 3, 4])),
        .init(id: "o", name: "Others", colour: ProjectInk.others, points: adds([3, 2, 2, 4, 1, 0, 5, 3, 2, 4, 3, 2]))]
    private static func chart(_ id: String, _ l: [RunningLine], _ caption: String, _ t: [String], at: Double? = nil, height: CGFloat = 200) -> some View {
        Card { RunningChart(id: id, lines: l, caption: caption, ticks: t.enumerated().map { .init(x: Double($0.offset) / Double(t.count - 1), text: $0.element) }, question: "", finding: "", height: height, figure: money, time: { "\(max(1, Int(($0 * 27).rounded()))) Dec" }, cursor: .init(at: at)) }
    }
    static var running: AnyView {
        let one: [RunningLine] = [.init(id: "n", name: "This week", colour: Hue.claude.solid, points: adds([18, 25, 4, 30, 19], to: 0.71)), .init(id: "l", name: "Last week", colour: ProjectInk.others, points: adds([10, 16, 22, 21, 12, 9, 44]), role: .compare)]
        return AnyView(VStack(spacing: 12) {
            chart("s1", projects, "This month", ["1 Dec", "9 Dec", "18 Dec", "Today"])
            chart("s2", projects, "This month", ["1 Dec", "9 Dec", "18 Dec", "Today"], at: 0.62)
            HStack(alignment: .top, spacing: 12) {
                chart("s3", one, "This week", ["Mon", "Wed", "Fri", "Sun"], height: 150)
                chart("s4", Array(projects.prefix(3)), "This month", ["1 Dec", "Today"], height: 150).frame(width: 330)
            }
        }.frame(width: 900).padding(20))
    }
    private static func limit(_ id: String, _ title: String, _ who: String, _ h: Hue, _ p: [UnitPoint2], _ f: UnitPoint2?, _ reset: String) -> some View {
        Card { LimitLine(id: id, title: title, caption: who, colour: h.solid, points: p, forecast: f, value: share(p.last?.y ?? 0), start: "Fri", reset: reset, spoken: "", percent: share, time: { "\(Int($0 * 7)) d" }, cursor: .init()) }
    }
    static var limits: AnyView {
        let a = adds([0.09, 0.14, 0.02, 0.11, 0.2, 0.03, 0.15], to: 0.58), b = adds([0.03, 0, 0.12, 0.14, 0, 0, 0.19], to: 0.7), c = adds([0.2, 0.3, 0.1, 0.25, 0.15], to: 0.8)
        return AnyView(Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow { limit("l1", "Used up Tue 14:00", "Personal, week", .claude, a, .init(x: 0.76, y: 1), "Fri 09:00"); limit("l2", "31% left over", "Work, week", .codex, b, .init(x: 1, y: 0.69), "Wed 18:00") }
            GridRow { limit("l3", "Used up", "Studio, five hours", .google, c, nil, "14:10"); limit("l4", "4%", "Personal, five hours", .claude, [.init(x: 0, y: 0), .init(x: 0.04, y: 0.04)], nil, "16:40") }
        }.frame(width: 700).padding(20))
    }
    private static func row(_ n: String, _ p: Provider, _ h: Hue, _ used: Double?, _ even: Double, _ plan: String, _ reset: String, chosen: Bool = false) -> some View {
        ListRow(isChosen: chosen, spoken: n, press: {}) { ProviderIcon(provider: p, size: 22) } name: { NameLabel(name: n, key: "sheet." + n, keep: { _ in true }) } under: {
            VStack(alignment: .leading, spacing: 5) { LimitBar(used: used, colour: h.solid, even: even); HStack { Text(plan); Spacer(); Text(reset).monospacedDigit() } }
        } end: { if let used { CountingText(share(used), value: used).font(.system(size: 13)) } }
    }
    static var parts: AnyView {
        Renaming.shared.open = "sheet.Field"
        return AnyView(HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 12) {
                Card { ChosenRows(chosen: "Work") {
                    row("Personal", .claude, .claude, 0.38, 0.55, "Claude Max", "14:10"); row("Work", .claude, .of(.claude, 1), 0.61, 0.3, "Claude Max", "Thu 12:54", chosen: true)
                    row("Codex", .codex, .codex, 1, 0.7, "Plus", "Sat 09:00"); row("Field", .codex, .codex, 0.12, 0.7, "Plus", "Sat 09:00"); RowShape()
                }.padding(.horizontal, -8) }.frame(width: 330)
                HStack { IconButton("", symbol: "gearshape") {}.background(.primary.opacity(0.08), in: .rect(cornerRadius: 7)); IconButton("", symbol: "ellipsis") {}; AwakeLid(open: 1).frame(width: 18); AwakeLid(open: 0.5).frame(width: 18); AwakeLid(open: 0).frame(width: 18) }
            }
            Card("Macs", answer: "mini has room") { ChosenRows(chosen: "mini") { ForEach([("mini", "Mac mini", 1, "room", [0.2, 0.3, 0.25, 0.4, 0.3]), ("Pro", "MacBook Pro", 3, "full", [0.4, 0.7, 0.9, 0.95, 0.92]), ("Air", "MacBook Air", 2, "busy", [0.1, 0.5, 0.4, 0.6, 0.65])], id: \.0) { m in
                ListRow(isChosen: m.0 == "mini", spoken: m.0, press: {}) { Image(systemName: m.0 == "mini" ? "macmini" : "macbook").font(.system(size: 18)).foregroundStyle(PanelLook.quiet) } name: { NameLabel(name: m.0, key: "sheet." + m.0) } under: { Text(m.1) } end: { HStack(spacing: 14) { TinyLine(points: m.4.enumerated().map { .init(x: Double($0.offset) / 4, y: $0.element) }, colour: Hue.mac.solid); CalmLevel(steps: m.2, word: m.3).frame(width: 60, alignment: .trailing) } }
            } }.padding(.horizontal, -8) }.frame(width: 400)
        }.padding(20))
    }
}
