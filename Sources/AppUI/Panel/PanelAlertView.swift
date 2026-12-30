import SwiftUI

/// The one thing that needs the owner most, with the button that deals with it. Clicking the text of a request shows all of it.
struct PanelAlertView: View {
    let store: PanelStore, alert: PanelPicture.Alert, count: Int
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            PanelAlertMark(symbol: alert.symbol, part: alert.part, level: alert.level, id: alert.items.first?.id ?? alert.id, arrived: store.arrived).frame(width: 24, height: 18)
            VStack(alignment: .leading, spacing: 3) {
                if let i = alert.items.first {
                    // The question is the news; who asks and where stands quietly under it.
                    Text(i.text).font(PanelLook.innerName).lineLimit(isOpen ? nil : 3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .contentShape(.rect).simultaneousGesture(TapGesture().onEnded { if !isOpen { store.toggleItems() } }).help(isOpen ? "" : PanelWords.showMore)
                        .accessibilityLabel(PanelWords.join([alert.title, i.text])).accessibilityAddTraits(.isHeader).accessibilityAction(named: isOpen ? PanelWords.showLess : PanelWords.showMore) { store.toggleItems() }
                    quiet(i.head)
                } else {
                    Text(alert.title).font(PanelLook.rowName).lineLimit(3).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    ForEach(alert.lines.prefix(1), id: \.self) { quiet($0).lineLimit(2) }
                }
                ViewThatFits(in: .horizontal) { HStack(spacing: 8) { first; second }; VStack(alignment: .leading, spacing: 6) { HStack(spacing: 8) { first }; HStack(spacing: 8) { second } } }.padding(.top, 6)
                ForEach(alert.items.prefix(1), id: \.row) { PanelProblem(store: store, row: $0.row) }
                PanelProblem(store: store, row: "open"); PanelProblem(store: store, row: "helper")
                if let row = linkRow { PanelProblem(store: store, row: row) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(PanelLook.pad).background { AlertGround() }
    }
    private var isOpen: Bool { store.showsItems && !alert.items.isEmpty }
    /// A linking notice's Remove: its row, so its error stays beside it and it cannot be pressed twice.
    private var linkRow: String? { switch alert.fix { case .linkRemove(let mac), .linkAllow(let mac): "link/\(mac)"; default: nil } }
    private func quiet(_ t: String) -> some View { Text(t).font(PanelLook.second).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) }
    /// One main button, and beside it the other answers behind three dots. A request that is open for reading has them in words.
    @ViewBuilder private var first: some View {
        if !isOpen {
            main(.alert, alert.button)
            if let i = alert.items.first { IconButton(PanelWords.more, symbol: Symbols.more) { PanelMenus.answers(store, i).popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }.disabled(store.actions.busy.contains(i.row)).accessibilityLabel(PanelWords.join([PanelWords.more, i.head])) }
        } else {
            if alert.app != nil { main(.app, alert.appButton) }
            PanelLink(store: store, stop: .less, text: PanelWords.showLess).fixedSize()
        }
    }
    @ViewBuilder private var second: some View {
        if isOpen, let i = alert.items.first { Group { small(.clear, PanelWords.clearItem); small(.snooze, PanelWords.snooze) }.disabled(store.actions.busy.contains(i.row)) }
        if count > 1, !isOpen { PanelLink(store: store, stop: .review, text: PanelWords.reviewAll(count)).fixedSize() }
    }
    private func small(_ s: PanelStop, _ title: String) -> some View { Button(title) { store.activate(s) }.fixedSize().modifier(PanelRing(isOn: store.cursor == s)).id(s) }
    private func main(_ s: PanelStop, _ title: String) -> some View {
        let stage = alert.issue == .helper ? store.actions.stage : nil
        return Button(stage ?? title) { store.activate(s) }
            .buttonStyle(.borderedProminent).fixedSize().disabled(stage != nil || store.isOpening || linkRow.map { store.actions.busy.contains($0) } == true)
            .modifier(PanelRing(isOn: store.cursor == s)).id(s)
    }
}
/// The helper does not answer. The Mac of the menu bar sleeps beside the button that starts it, opens one eye at a hand on the button, stretches when it is pressed,
/// and is awake once the helper has really answered. When it did not start the lid sinks again, and the reason stands in plain words.
struct PanelHelperCard: View {
    let store: PanelStore, alert: PanelPicture.Alert, isBack: Bool
    @State private var act = FaceAct.asleep
    private var stage: String? { store.actions.stage }
    var body: some View {
        // The button has the width of the card, not what the face leaves of it: a word for it is long in some languages.
        // Once the helper is back there is one thing to say, so the card is one line in the same movement: its title stays where it was and the face shrinks beside it.
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: isBack ? .center : .top, spacing: 12) {
                // Both states are whole in themselves: the old words are gone before the new ones stand there, and no two ever share a place.
                ZStack(alignment: .topLeading) { VStack(alignment: .leading, spacing: 3) {
                    Text(alert.title).font(PanelLook.rowName).lineLimit(3).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    ForEach(alert.lines.prefix(1), id: \.self) { Text($0).font(PanelLook.second).foregroundStyle(PanelLook.quiet).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
                }.id(isBack).transition(.handOver) }
                .frame(maxWidth: .infinity, alignment: .leading)
                LiveFace(isBack ? .wakes(working: store.model.menuBar.mark == .working) : act, side: isBack ? 28 : 64, toward: .init(dx: -0.9, dy: 0.5)).padding(.trailing, isBack ? 0 : 8)
            }
            if !isBack {
                VStack(alignment: .leading, spacing: 6) {
                    Button { store.activate(.alert) } label: { Text(stage ?? alert.button).lineLimit(1).minimumScaleFactor(0.9) }.buttonStyle(.borderedProminent).disabled(stage != nil)
                        .onHover { store.isAtStart = $0 }.modifier(PanelRing(isOn: store.cursor == .alert)).id(PanelStop.alert)
                    PanelProblem(store: store, row: "helper")
                }.transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
        }
        .padding(.horizontal, PanelLook.pad).padding(.vertical, isBack ? 4 : PanelLook.pad).frame(minHeight: isBack ? 28 : 84, alignment: .top).background { AlertGround() }.clipped()
        .onChange(of: store.isAtStart || store.cursor == .alert) { _, on in if stage == nil, !isBack { act = on ? .peeks : .asleep } }
        .onChange(of: stage) { _, now in if now != nil { act = .starts } else if !isBack { act = .fails } }
    }
}
/// The ground of what needs the person: seen on glass in light and in dark, with an edge of its own.
struct AlertGround: View {
    var body: some View { let s = RoundedRectangle(cornerRadius: PanelLook.corner, style: .continuous); s.fill(Color.primary.opacity(0.06)).overlay { s.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1) } }
}
/// What became of the request just answered, until the panel closes, and the way back.
struct PanelUndoLine: View {
    let store: PanelStore
    var body: some View {
        if let u = store.actions.undo {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(u.words).foregroundStyle(PanelLook.quiet).lineLimit(1); Spacer(minLength: 0)
                    if u.request != nil { Button(PanelWords.undo) { store.activate(.undo) }.disabled(store.actions.busy.contains("undo")).modifier(PanelRing(isOn: store.cursor == .undo)).id(PanelStop.undo) }
                }
                .frame(minHeight: 28)
                PanelProblem(store: store, row: "undo")
            }
            .padding(.leading, PanelLook.pad + PanelLook.indent).padding(.trailing, PanelLook.pad)
        }
    }
}
/// Requests put off until later, folded under one quiet line at the end.
struct PanelSnoozed: View {
    let store: PanelStore, items: [PanelPicture.Item]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelLink(store: store, stop: .snoozed, text: store.showsSnoozed ? PanelWords.hideSnoozed : PanelWords.showSnoozed(items.count)).padding(.leading, PanelLook.pad + PanelLook.indent - 8)
            if store.showsSnoozed {
                ForEach(items, id: \.row) { i in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(i.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        ForEach([i.head, i.until].compactMap(\.self), id: \.self) { Text($0).font(PanelLook.note).foregroundStyle(PanelLook.quiet).monospacedDigit() }
                        HStack(spacing: 8) { button(.clearLater(i.row), PanelWords.clearItem); button(.snoozeLater(i.row), PanelWords.snooze) }.disabled(store.actions.busy.contains(i.row)).padding(.vertical, 4)
                        PanelProblem(store: store, row: i.row)
                    }
                    .padding(.leading, PanelLook.pad + PanelLook.indent).padding(.trailing, PanelLook.pad).padding(.vertical, 4)
                }
            }
        }
    }
    private func button(_ s: PanelStop, _ title: String) -> some View { Button(title) { store.activate(s) }.modifier(PanelRing(isOn: store.cursor == s)).id(s) }
}
/// Which button the keys are on.
struct PanelRing: ViewModifier {
    let isOn: Bool
    func body(content: Content) -> some View { content.overlay { if isOn { Capsule().strokeBorder(.tint, lineWidth: 2).padding(-3) } } }
}
/// The bubble grows into place once, for a request that has just come in. Everything else is simply there.
struct PanelAlertMark: View {
    let symbol: String, part: Part?, level: PanelPicture.Level, id: String, arrived: String?
    @State private var plays = 0
    var body: some View {
        (part.map { Image(part: $0) } ?? Symbols.image(symbol)).font(.system(size: 17)).foregroundStyle(level == .critical ? Look.badText : Look.warnText).accessibilityHidden(true)
            .swells(on: plays)
            .onChange(of: arrived, initial: true) { if arrived == id { plays += 1 } }
    }
}
/// A quiet row of words that opens something: "Show all 5 agents", "Review all 3".
struct PanelLink: View {
    let store: PanelStore, stop: PanelStop, text: String
    var body: some View { PanelRow(store: store, stop: stop) { Text(text).foregroundStyle(Look.link).padding(.horizontal, 8).frame(minHeight: 28) } }
}
