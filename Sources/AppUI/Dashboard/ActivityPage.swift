import SwiftUI
import HelperCore

/// What the helper noted on every Mac, newest first.
struct ActivityPage: View {
    let store: DashStore
    var body: some View {
        let p = store.activity
        if p.days.isEmpty { if let e = p.problem { PageNote(title: DashWords.eventsFailed, detail: e, button: DashWords.retry) { store.retry() } } else { PageNote(title: p.isReading ? DashWords.readingEvents : DashWords.noEvents) } }
        else {
            DashScroll {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let e = p.problem { PanelNoteLine(text: PanelWords.join([DashWords.eventsFailed, e]), level: .fast) }
                    ForEach(p.days) { d in
                        Card(d.title) {
                            VStack(spacing: 2) { ForEach(d.events) { e in EventRow(event: e) { store.open(e) }.transition(.row) } }.padding(.horizontal, -8).moves(Motion.move, value: d.events.map(\.id))
                        }
                    }
                    if let n = p.note { Text(n).font(ChartType.small).foregroundStyle(PanelLook.quiet).padding(.horizontal, 8) }
                }
            }
        }
    }
}
private struct EventRow: View {
    let event: ActivityPicture.Event, press: () -> Void
    var body: some View {
        let e = event
        ListRow(spoken: e.spoken, press: press) {
            if let p = e.provider { ProviderIcon(provider: p, size: 18) }
            else if let p = e.part { Image(part: p).foregroundStyle(PanelLook.quiet) }
            else if let s = e.symbolName { Image(symbol: s).foregroundStyle(PanelLook.quiet) }
            else if let s = e.symbol { MacPicture(code: e.code, symbol: s, size: 22) }
        } name: { Text(e.line).lineLimit(2) } under: { MacTag(name: e.mac, code: e.code, symbol: e.symbol) } end: { Text(e.time).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit() }
    }
}

/// A small drawing of the Mac before its name.
private struct MacTag: View {
    let name: String, code: String?, symbol: String?
    var body: some View { HStack(spacing: 4) { if let symbol { MacPicture(code: code, symbol: symbol, size: 14) }; Text(name).lineLimit(1) } }
}
