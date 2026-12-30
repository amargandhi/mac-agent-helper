import SwiftUI

/// A whole row that does something when clicked. The same rounded shape shows the pointer, the arrow keys and a press.
struct PanelRow<Label: View>: View {
    let store: PanelStore, stop: PanelStop
    @ViewBuilder let label: Label
    @State private var isUnder = false
    var body: some View {
        Button { store.activate(stop) } label: { label }
            .buttonStyle(PanelRowStyle(isUnder: isUnder, isChosen: store.cursor == stop))
            .onHover { isUnder = $0; if $0 { store.pointerMoved() } }
            .id(stop).geometryGroup()      // words that come in while the row travels, travel with it
    }
}
struct PanelRowStyle: ButtonStyle {
    let isUnder: Bool, isChosen: Bool
    func makeBody(configuration c: Configuration) -> some View {
        c.label.contentShape(.rect(cornerRadius: PanelLook.corner))
            .background(isChosen ? AnyShapeStyle(.tint.opacity(0.2)) : AnyShapeStyle(.primary.opacity(c.isPressed ? 0.12 : isUnder ? 0.06 : 0)), in: .rect(cornerRadius: PanelLook.corner))
    }
}
extension View {
    /// Says where it is, for the run that presses it.
    func spot(_ name: String, _ store: PanelStore) -> some View { onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { if store.model.isPreview { store.spots[name] = $0 } } }
}
/// A row of the lists: the shared row, with the panel's keys. Its name can be changed where it stands.
struct PanelListRow<Icon: View, Under: View, End: View>: View {
    let store: PanelStore, stop: PanelStop, name: String, spoken: String
    /// What the name belongs to, for changing it: "account" or "mac" and its id. Nil: this name is not the owner's to change.
    var renames: (kind: String, id: String)?
    var font = PanelLook.rowName
    /// A quiet word behind the name: "This Mac", or under a Mac the product.
    var tag: String?
    var lines = 2
    /// The mark at its end for a row that opens in place. Nil: it does not.
    var opens: Opens?
    var hasLinks = false
    /// The link in it, as VoiceOver has it: an action of the row.
    var leads: (words: String, stop: PanelStop)?
    /// It stands among rows that open, so its end lines up with theirs.
    var isAmongOpeners = false
    /// `isMarked`: it is always there. Otherwise it comes with the pointer, and stays while the row is open.
    struct Opens { var isOpen: Bool, isMarked = false }
    @ViewBuilder let icon: Icon
    @ViewBuilder let under: Under
    @ViewBuilder let end: End
    @State private var isUnder = false
    private var canRename: Bool { renames != nil && !store.isInert }
    private var isWriting: Bool { canRename && Renaming.shared.open == PanelStore.nameKey(stop) }
    /// Its place is kept behind a name that takes the line for itself. A short one has room behind it as it is. So nothing moves when it comes.
    private var isLong: Bool { name.count + (tag.map { $0.count + 2 } ?? 0) >= 18 }
    private var pencil: some View { RenamePencil(isShown: isUnder || opens?.isOpen == true || store.cursor == stop || store.aimed == stop) { Renaming.shared.open = PanelStore.nameKey(stop) } }
    private func mark(_ o: Opens) -> some View {
        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(PanelLook.quiet).rotationEffect(.degrees(o.isOpen ? 90 : 0)).frame(width: PanelLook.markRoom, alignment: .trailing)
            .opacity(o.isMarked || o.isOpen || isUnder || store.cursor == stop || store.aimed == stop ? 1 : 0).allowsHitTesting(false).accessibilityHidden(true)
    }
    var body: some View {
        ListRow(isChosen: store.cursor == stop, spoken: spoken, press: { store.activate(stop) }, room: opens == nil && !isAmongOpeners ? 0 : PanelLook.markRoom, hasLinks: hasLinks) {
            icon
        } name: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                NameLabel(name: name, key: PanelStore.nameKey(stop), font: font, lines: lines, keep: renames.flatMap { r in store.isInert ? nil : { await store.model.rename(r.kind, r.id, to: $0) } }, failed: PanelWords.nameNotKept, press: { store.press(name: stop) }, unpress: { store.unpress() })
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { if store.model.isPreview { store.names[stop] = $0 } }
                if !isWriting {
                    if let tag { Text(tag).font(PanelLook.second).foregroundStyle(PanelLook.quiet).lineLimit(1).fixedSize().allowsHitTesting(false) }
                    if canRename, isLong { pencil }
                }
            }
            .overlay(alignment: .trailing) { if canRename, !isLong, !isWriting { pencil.offset(x: 22) } }
        } under: { under } end: { HStack(alignment: .firstTextBaseline, spacing: 0) { end; if let opens { mark(opens) } }.padding(.trailing, opens == nil ? 0 : -PanelLook.markRoom) }
        .onHover { isUnder = $0; if $0 { store.pointerMoved() } }
        .padding(.horizontal, 2).id(stop)
        // One thing for VoiceOver: what is given to the row, its value and its help, would else be given to each word and picture in it, the hidden pencil too.
        .accessibilityElement(children: isWriting ? .contain : .ignore).accessibilityLabel(spoken).accessibilityAddTraits(isWriting ? [] : .isButton)
        .accessibilityAction { if !isWriting { store.activate(stop) } }
        .accessibilityActions {
            if canRename { Button(PanelWords.rename) { Renaming.shared.open = PanelStore.nameKey(stop) } }
            if let leads { Button(leads.words) { store.activate(leads.stop) } }
        }
    }
}
/// The small pencil behind a name that can be changed, on every row alike: under the pointer, with the keys on the row, and while the row is open. The menu, a double-click and VoiceOver do the same.
private struct RenamePencil: View {
    let isShown: Bool, press: () -> Void
    @State private var isUnder = false
    var body: some View {
        Button(action: press) { Image(systemName: Symbols.rename).font(.system(size: 12, weight: .medium)).foregroundStyle(isUnder ? AnyShapeStyle(.primary) : AnyShapeStyle(PanelLook.quiet)).frame(width: 28, height: 14).contentShape(Rectangle().inset(by: -5)) }
            .buttonStyle(.plain).padding(.horizontal, -6).onHover { isUnder = $0 }.help(PanelWords.rename)
            .opacity(isShown ? 1 : 0).allowsHitTesting(isShown).accessibilityHidden(true)
    }
}
/// The name of a list, for the lists that have no switch above them.
struct PanelHeading: View {
    let text: String, end: String?, menu: PanelStore?, overOpeners: Bool
    @Environment(\.panelSizes) private var sizes
    /// `menu`: the word at its end is the menu that changes the figures. `overOpeners`: the rows under it have a mark at their end, and the word stands over what is before it.
    init(_ text: String, end: String? = nil, menu: PanelStore? = nil, overOpeners: Bool = false) { self.text = text; self.end = end; self.menu = menu; self.overOpeners = overOpeners }
    var body: some View {
        HStack(spacing: 8) { Text(text).font(PanelLook.heading).lineLimit(1).fixedSize(horizontal: true, vertical: false); if let end { Spacer(minLength: 0); if let menu { PanelColumn(store: menu, text: end) } else { Text(end).font(PanelLook.second).monospacedDigit().lineLimit(1) } } }
            .foregroundStyle(PanelLook.quiet).padding(.horizontal, PanelLook.pad).padding(.trailing, overOpeners ? PanelLook.markRoom : 0).frame(minHeight: sizes.heading)
            .accessibilityElement(children: menu == nil ? .combine : .contain).accessibilityAddTraits(.isHeader)
    }
}
/// What the figures under it are, as the menu that changes it.
struct PanelColumn: View {
    /// `short`: beside the switch, where the whole of it has no room.
    let store: PanelStore, text: String; var short: String?
    var body: some View {
        PanelRow(store: store, stop: .column) { ViewThatFits(in: .horizontal) { label(text); if let short { label(short) } } }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { store.places[.column] = $0 }
        .padding(.vertical, -4).padding(.trailing, -6).help(GraphWords.change).accessibilityLabel(GraphWords.change).accessibilityValue(text)
    }
    private func label(_ t: String) -> some View {
            // The word ends where the figures under it end, and its mark stands over the marks of the rows.
            HStack(spacing: 0) { Text(t).font(PanelLook.second).monospacedDigit(); Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).frame(width: PanelLook.markRoom, alignment: .trailing) }
                .foregroundStyle(PanelLook.quiet).lineLimit(1).fixedSize().padding(.leading, 8).padding(.trailing, 6).frame(minHeight: 28)
    }
}
/// Something wrong, said in words with a symbol.
struct PanelNoteLine: View {
    let text: String, level: PanelPicture.Level
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: Symbols.warning).font(.system(size: 10)).accessibilityHidden(true)
            Text(text).lineLimit(4).fixedSize(horizontal: false, vertical: true).help(text)
        }
        .font(PanelLook.note).foregroundStyle(PanelLook.text(level)).monospacedDigit()
    }
}
/// A sign-in that ended, on its own line under the list. Orange, because only the person can do it. A press leads to it: the maker's own sign-in in a terminal, or that Mac's page when it is away.
struct PanelSignIn: View {
    let store: PanelStore, it: PanelPicture.SignIn; var isUnderMac = false
    var open = OpenAccountStore.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelRow(store: store, stop: it.stop) {
                HStack(spacing: 5) { Text(it.text).lineLimit(2).fixedSize(horizontal: false, vertical: true); LeadsOut() }
                    .font(PanelLook.second).foregroundStyle(Look.warnText).padding(.horizontal, 8).frame(minHeight: 28)
            }
            .disabled(open.busy.contains(it.id)).spot("sign in", store)
            if let p = open.problem[it.id] { PanelNoteLine(text: p, level: .critical).textSelection(.enabled).padding(.leading, 8).padding(.bottom, 6) }
        }
        .padding(.leading, PanelLook.pad + (isUnderMac ? 56 : 26)).padding(.trailing, PanelLook.pad)
    }
}
/// Behind words that open another app.
struct LeadsOut: View { var body: some View { Image(systemName: "arrow.up.forward").font(.system(size: 8, weight: .semibold)).accessibilityHidden(true) } }
/// Where a figure would be: the way to the maker's app, which has it.
struct PanelInApp: View {
    let store: PanelStore, stop: PanelStop, text: String
    @State private var isUnder = false
    var body: some View {
        Button { store.activate(stop) } label: { HStack(spacing: 4) { Text(text).underline(isUnder); LeadsOut() }.font(PanelLook.second).foregroundStyle(Look.link).lineLimit(1).fixedSize().contentShape(Rectangle().inset(by: -7)) }
            .buttonStyle(.plain).onHover { isUnder = $0 }.modifier(PanelRing(isOn: store.cursor == stop)).id(stop).spot("in app", store)
    }
}
/// An error from the last try, in place.
struct PanelProblem: View {
    let store: PanelStore, row: String
    var body: some View { if let p = store.actions.problem[row] { PanelNoteLine(text: p, level: .critical).textSelection(.enabled) } }
}
