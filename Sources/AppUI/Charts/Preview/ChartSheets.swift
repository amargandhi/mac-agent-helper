import SwiftUI
import HelperCore

/// The charts from made-up data, for the drawing mode: `--render DIR --charts [prefix] [--lang zh|ja|long|ar]`.
@MainActor public enum ChartSheets {
    private typealias S = ChartSamples
    public static var all: [(name: String, view: AnyView)] {
        let sheets: [(name: String, view: AnyView)] = [("usage-900", usage(900, .days)), ("usage-1180", usage(1180, .parts)), ("usage-1720", usage(1720, .running)),
         ("usage-projects", usage(1180, .columns, .usage)), ("usage-hours", usage(1180, .columns, .hours)),
         ("0-running", PartSheets.running), ("0-limits", PartSheets.limits), ("0-parts", PartSheets.parts),
         ("4-colours", at(620, colours(S.colours("usual"), nil))), ("4-colours-own", at(620, colours(S.colours("own"), 0x14235C))),
         ("5-mac", at(860, VStack(spacing: DashLook.gap) { MacDayChart(day: { var d = S.mac("day"); d.picked = "memory"; return d }(), cursor: .init()) })), ("5-mac-small", at(600, MacDayChart(day: S.mac("day"), cursor: .init(at: 0.9), isNarrow: true))),
         ("5-drive", two([("soon", AnyView(DriveChart(space: S.drive("soon"), cursor: .init(), height: 110))), ("below", AnyView(DriveChart(space: S.drive("below"), cursor: .init(), height: 110)))], 540))]
        let activity: [(name: String, view: AnyView)] = [
            ("activity-page", at(956, ActivitySheet())), ("activity-provider", at(956, ActivitySheet(provider: .claude, measure: .cost))),
            ("activity-720", at(720, ActivitySheet())), ("activity-calendar", at(956, ActivitySheet(year: 2024))),
            ("activity-midyear", at(956, ActivitySheet(year: 2024, first: 182, measure: .chats))),
            ("activity-panel", at(PanelStore.width, ActivitySheet(compact: true)))]
        return sheets + activity + S.usageClocks.flatMap { now in
            S.usageRanges.map { range in
                let time = String(format: "%02d%02d", Calendar.current.component(.hour, from: now), Calendar.current.component(.minute, from: now))
                return ("usage-clock-\(time)-\(range.rawValue)", at(1192, UsageClockSheet(range: range, now: now)))
            }
        }
    }
    /// Allow the same room for the sidebar and margins as the main window.
    private static func usage(_ window: CGFloat, _ way: UsagePicture.Way, _ example: DashPreview = .byModel) -> AnyView {
        let store = example.store(at: S.now)
        if example != .hours { store.pick(range: .days30) }
        store.measure = .tokens; store.usageWay = way
        if way == .columns { store.usageCursor.pinned = 0.5 }
        var p = store.usage
        let counts = [219, 160, 41]
        for i in p.providers.indices where counts.indices.contains(i) { p.providers[i].figures.chats = counts[i] }
        return at(min(1480, window - 184) - 2 * DashLook.edge, VStack(alignment: .leading, spacing: DashLook.gap) {
            UsageMain(store: store, picture: p)
            UsageTotals(picture: p)
            UsageRows(store: store, picture: p)
        })
    }
    private static func at(_ w: CGFloat, _ v: some View) -> AnyView { AnyView(v.frame(width: w).padding(20).environment(\.chartAct, {}).environment(\.layoutDirection, Language.current.isRightToLeft ? .rightToLeft : .leftToRight).environment(\.locale, F.locale)) }
    private static func two(_ v: [(String, AnyView)], _ width: CGFloat) -> AnyView {
        AnyView(Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 16) { ForEach(0..<(v.count + 1) / 2, id: \.self) { i in GridRow { ForEach(v[(i * 2)..<min(v.count, i * 2 + 2)], id: \.0) { c in c.1.frame(width: width, alignment: .topLeading) } } } }.padding(20).environment(\.chartAct, {}))
    }
    /// The picked colour is only in force while its picture is drawn.
    private static func colours(_ c: ColourChoices, _ codex: UInt32?) -> some View { ColourPage(choices: c).onAppear { Colours.picked = codex.map { [.codex: $0] } ?? [:] }.onDisappear { Colours.picked = [:] } }
}

/// Built only for the requested render prefix. Each picture compares all six charts for one report.
private struct UsageClockSheet: View {
    let range: UsageRange, now: Date
    var body: some View {
        switch Result(catching: { try ChartSamples.usage(range, at: now) }) {
        case .failure(let error): Text(AppModel.words(error))
        case .success(let report):
            let model = AppModel(previewFleet: DashPreview.fleet(now, trouble: false), series: [:])
            let picture = UsagePicture(report, rows: report.rows, left: 0, group: .project, isOld: false,
                                       problem: nil, isDown: false, me: nil, now: now)
            Grid(horizontalSpacing: 32, verticalSpacing: 24) {
                GridRow { chart(.parts, picture, model); chart(.running, picture, model) }
                GridRow { chart(.days, picture, model); chart(.columns, picture, model) }
                GridRow { chart(.split, picture, model); chart(.total, picture, model) }
            }
        }
    }
    private func chart(_ way: UsagePicture.Way, _ picture: UsagePicture, _ model: AppModel) -> some View {
        let store = DashStore(model: model, part: .tokens)
        store.clock = { now }; store.usageWay = way
        return UsageMain(store: store, picture: picture).chart.frame(width: 580)
    }
}
