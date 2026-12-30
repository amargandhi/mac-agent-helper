import SwiftUI
import HelperCore
import struct SwiftUI.Text

enum SettingsLook {
    static let pad: CGFloat = 14, corner: CGFloat = 12
    static let toText = pad + PanelLook.icon + 10
}
/// One page: groups of lines, no wider than is easy to read. It stands in the same place on every page: a scroll bar with a width of its own takes from the right margin, never from the page.
struct SettingsPage<Content: View>: View {
    private static var ground: Color { Color(nsColor: .windowBackgroundColor) }
    var side: CGFloat = 24
    @ViewBuilder let content: Content
    /// There is more under the lower edge, so the last line there fades instead of being cut.
    @State private var hasMore = false
    /// A link can name a part of the page, by the id the part has.
    @Environment(SettingsNavigator.self) private var navigator: SettingsNavigator?
    var body: some View {
        GeometryReader { g in ScrollViewReader { way in
            let wide = min(600, max(0, g.size.width - 2 * side))
            ScrollView {
                VStack(alignment: .leading, spacing: 24) { content }
                    .frame(width: wide, alignment: .leading).padding(.leading, (g.size.width - wide) / 2).padding(.top, 14).padding(.bottom, 28).frame(maxWidth: .infinity, alignment: .leading)
            }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.containerSize.height - $0.contentInsets.bottom < $0.contentSize.height - 8 } action: { hasMore = $1 }
            .overlay(alignment: .bottom) { LinearGradient(colors: [Self.ground.opacity(0), Self.ground], startPoint: .top, endPoint: .bottom).frame(height: 32).opacity(hasMore ? 1 : 0).moves(Motion.fade, value: hasMore).allowsHitTesting(false).accessibilityHidden(true) }
            .scrollBounceBehavior(.basedOnSize).scrollIndicatorsFlash(onAppear: true)      // a card that is cut at the edge says there is more
            .task(id: navigator?.part) { guard let n = navigator, let p = n.part else { return }; try? await Task.sleep(for: .milliseconds(60)); way.scrollTo(p, anchor: .top); n.part = nil }
        } }
    }
}
/// A heading, a card of lines, and a short note under it.
struct SettingsCard<Content: View>: View {
    let heading: String?, note: String?, content: Content
    @Environment(\.colorSchemeContrast) private var contrast
    init(_ heading: String? = nil, note: String? = nil, @ViewBuilder content: () -> Content) { self.heading = heading; self.note = note; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let heading { Text(heading).font(PanelLook.heading).foregroundStyle(PanelLook.quiet).padding(.horizontal, SettingsLook.pad).accessibilityAddTraits(.isHeader) }
            // A hairline between two lines, as in System Settings. A part that draws nothing gets none.
            VStack(alignment: .leading, spacing: 0) {
                Group(subviews: content) { all in ForEach(all) { v in if v.id != all.first?.id { Divider().opacity(0.6).padding(.leading, SettingsLook.pad) }; v } }
            }
                .padding(.vertical, 3).frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.045), in: .rect(cornerRadius: SettingsLook.corner))
                .overlay { if contrast == .increased { RoundedRectangle(cornerRadius: SettingsLook.corner).strokeBorder(.primary.opacity(0.5)) } }
            if let note { Text(note).font(PanelLook.note).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true).padding(.horizontal, SettingsLook.pad) }
        }
    }
}
/// A name that is changed where it stands.
struct Naming { var key: String, given: String? = nil, keep: (String) async -> Bool }
/// The name of a line. One click opens it, because in Settings a name is there to be changed.
struct NamedTitle: View {
    let title: String, naming: Naming; var font = PanelLook.name
    @State private var isUnder = false
    var body: some View {
        HStack(spacing: 5) {
            NameLabel(name: title, key: naming.key, given: naming.given, font: font, keep: naming.keep, failed: PanelWords.nameNotKept) { Renaming.shared.open = naming.key }
                // Under the pointer the name looks like the field it opens as.
                .background { if Renaming.shared.open != naming.key { RoundedRectangle(cornerRadius: 5).fill(.primary.opacity(isUnder ? 0.07 : 0)).padding(.horizontal, -5).padding(.vertical, -2) } }
            // Always there, so it is seen that this name can be changed, and in full under the pointer.
            if Renaming.shared.open != naming.key { Button { Renaming.shared.open = naming.key } label: { Image(systemName: Symbols.rename).font(.system(size: 13, weight: .medium)).foregroundStyle(isUnder ? AnyShapeStyle(.primary) : AnyShapeStyle(PanelLook.quiet)).frame(width: 18, height: 18).contentShape(Rectangle().inset(by: -5)) }.buttonStyle(.plain).padding(.vertical, -2).accessibilityHidden(true).transition(.opacity) }
        }
        .frame(maxWidth: Renaming.shared.open == naming.key ? 260 : nil, alignment: .leading)
        .contentShape(.rect).onHover { u in Motion.run(Motion.quick) { isUnder = u } }.help(PanelWords.rename)
        .accessibilityAction(named: PanelWords.rename) { Renaming.shared.open = naming.key }
    }
}
/// What few people change, behind one line. Closed at first.
struct Deeper<Content: View>: View {
    let title: String, content: Content
    @State private var isOpen: Bool
    @Environment(\.showsDeeper) private var shows
    init(_ title: String = SettingsWords.moreOptions, starts: Bool = false, @ViewBuilder content: () -> Content) { self.title = title; self.content = content(); _isOpen = State(initialValue: starts) }
    var body: some View {
        let open = isOpen || shows
        VStack(alignment: .leading, spacing: open ? 10 : 0) {
            Button { Motion.run(Motion.move) { isOpen.toggle() } } label: {
                HStack(spacing: 6) { Image(systemName: Symbols.disclosure).font(.system(size: 10, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0)); Text(title).font(PanelLook.heading) }
                    .foregroundStyle(PanelLook.quiet).frame(minHeight: 28).contentShape(.rect)
            }
            .buttonStyle(.plain).padding(.leading, SettingsLook.pad).accessibilityValue(open ? PanelWords.expanded : PanelWords.collapsed)
            if open { VStack(alignment: .leading, spacing: 24) { content }.transition(.opacity) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).clipped()
    }
}
/// A group behind one row: its name, how it stands, and a mark that turns. The card has only this row until somebody wants the rest.
struct FoldRow: View {
    let title: String, detail: String, symbol: String, isOpen: Bool, action: () -> Void
    var body: some View {
        Button { Motion.run(Motion.move, action) } label: {
            SettingsLine(title, detail, icon: { LineSymbol(symbol) }) { Image(systemName: Symbols.disclosure).font(.system(size: 11, weight: .bold)).foregroundStyle(PanelLook.quiet).rotationEffect(.degrees(isOpen ? 90 : 0)) }.contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityValue(isOpen ? PanelWords.expanded : PanelWords.collapsed)
    }
}
/// The buttons of a card, at its right edge as on every page, the most used last.
struct CardFoot<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View { HStack(spacing: 8) { Spacer(minLength: 0); content }.frame(minHeight: 28).padding(.horizontal, SettingsLook.pad).padding(.vertical, 6) }
}
/// The last line of a card that shows only part of its list: a click shows the rest in place.
struct MoreLine: View {
    let isOpen: Bool, title: String, action: () -> Void
    init(isOpen: Bool, _ title: String, action: @escaping () -> Void) { self.isOpen = isOpen; self.title = title; self.action = action }
    var body: some View {
        Button { Motion.run(Motion.move, action) } label: {
            HStack(spacing: 6) { Text(title); Image(systemName: Symbols.disclosure).font(.system(size: 10, weight: .bold)).rotationEffect(.degrees(isOpen ? 90 : 0)); Spacer(minLength: 0) }.foregroundStyle(Look.link).frame(minHeight: 30).padding(.leading, SettingsLook.toText).padding(.trailing, SettingsLook.pad).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityValue(isOpen ? PanelWords.expanded : PanelWords.collapsed)
    }
}
extension SettingsWords { static let helperStart = say("Settings.helperStart") }
/// For pictures: every closed part open.
extension EnvironmentValues { @Entry var showsDeeper = false }
/// What it is, what it is now, and the control. Its own error sits right under it.
struct SettingsLine<Icon: View, Control: View>: View {
    let title: String, detail: String?, level: PanelPicture.Level, keys: [String], icon: Icon, control: Control
    var naming: Naming?
    @Environment(SettingsStore.self) private var store
    init(_ title: String, _ detail: String? = nil, level: PanelPicture.Level = .calm, keys: [String] = [], @ViewBuilder icon: () -> Icon, @ViewBuilder control: () -> Control) {
        self.title = title; self.detail = detail; self.level = level; self.keys = keys; self.icon = icon(); self.control = control()
    }
    private var hasIcon: Bool { Icon.self != EmptyView.self }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if hasIcon { icon.frame(width: PanelLook.icon) }
                VStack(alignment: .leading, spacing: 1) {
                    if let naming { NamedTitle(title: title, naming: naming) } else { Text(title).font(PanelLook.name).lineLimit(2) }
                    if let detail, !detail.isEmpty { Text(detail).font(PanelLook.note).foregroundStyle(PanelLook.text(level)).monospacedDigit().fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 12)
                control
            }
            .frame(minHeight: 30)
            ForEach(keys.filter { store.problems[$0] != nil }, id: \.self) { ProblemNote(store.problems[$0]!).padding(.leading, hasIcon ? PanelLook.icon + 10 : 0) }
        }
        .padding(.horizontal, SettingsLook.pad).padding(.vertical, 5)
        .contextMenu { if let naming { Button(PanelWords.rename) { Renaming.shared.open = naming.key } } }
    }
}
extension SettingsLine where Icon == EmptyView {
    init(_ title: String, _ detail: String? = nil, level: PanelPicture.Level = .calm, keys: [String] = [], @ViewBuilder control: () -> Control) { self.init(title, detail, level: level, keys: keys, icon: { EmptyView() }, control: control) }
}
extension SettingsLine where Icon == EmptyView, Control == EmptyView {
    init(_ title: String, _ detail: String? = nil, level: PanelPicture.Level = .calm, keys: [String] = []) { self.init(title, detail, level: level, keys: keys, icon: { EmptyView() }, control: { EmptyView() }) }
}
extension Image {
    /// An icon by its name, ours or Apple's, such as `Part.agents.name` or `Symbols.hardDisk`.
    @MainActor init(symbol: String) { self = Symbols.image(symbol) }
}
struct LineSymbol: View {
    let name: String, level: PanelPicture.Level
    init(_ name: String, _ level: PanelPicture.Level = .old) { self.name = name; self.level = level }
    var body: some View { Image(symbol: name).font(.system(size: 15)).foregroundStyle(level == .old ? AnyShapeStyle(PanelLook.quiet) : PanelLook.fill(level)).accessibilityHidden(true) }
}
/// The state of the whole page, first and largest. `face`: MAH in the place of the symbol, while there is something he does.
struct NowHeader<Control: View>: View {
    let symbol: String, title: String, detail: String, level: PanelPicture.Level, face: FaceAct?, control: Control
    init(_ symbol: String, _ title: String, _ detail: String, level: PanelPicture.Level = .calm, face: FaceAct? = nil, @ViewBuilder control: () -> Control) { self.symbol = symbol; self.title = title; self.detail = detail; self.level = level; self.face = face; self.control = control() }
    /// Breaks a line of short facts between two of them, never inside one.
    private static func whole(_ s: String) -> String { s.components(separatedBy: " · ").map { $0.count < 30 ? $0.replacing(" ", with: "\u{a0}") : $0 }.joined(separator: "\u{a0}· ") }
    var body: some View {
        HStack(spacing: 14) {      // 44 and 14: see `underHeader`
            ZStack { if let face { LiveFace(face, side: 44, toward: .init(dx: 0.6, dy: 1)).transition(.opacity) } else { sign.transition(.opacity) } }.frame(width: 44, height: 44).accessibilityHidden(true).moves(Motion.move, value: face == nil)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.weight(.semibold))
                if !detail.isEmpty { Text(Self.whole(detail)).font(.body).foregroundStyle(level >= .fast ? PanelLook.text(level) : PanelLook.quiet).monospacedDigit().fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            control
        }
        .padding(.bottom, -4).moves(Motion.move, value: title)
    }
    private var sign: some View {
        ZStack {
            if symbol == Part.awake.name || symbol == Part.awakeOff.name { AwakeEye(isOpen: symbol == Part.awake.name).frame(width: 28, height: 28) }      // one lid that opens and shuts
            else { Image(symbol: symbol).font(.system(size: 20, weight: .medium)).contentTransition(.symbolEffect(.replace)) }
        }
        .foregroundStyle(PanelLook.fill(level)).frame(width: 44, height: 44)
            .background { RoundedRectangle(cornerRadius: SettingsLook.corner).fill(PanelLook.fill(level)).opacity(0.14) }
    }
}
extension View {
    /// Lines up with the title of a `NowHeader` above it.
    func underHeader() -> some View { padding(.leading, 58) }
}
/// A fact worth knowing that needs nothing done, so it has no warning mark.
struct InfoNote: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View { Text(text).font(PanelLook.note).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) }
}
/// What did not happen, then the fix, with a symbol.
struct ProblemNote: View {
    let failure: Failure
    init(_ f: Failure) { failure = f }
    var body: some View { PanelNoteLine(text: Beside.sentences([failure.message, failure.fix]), level: failure.code == .unconfirmed ? .fast : .critical).textSelection(.enabled) }
}
/// Rises a little and fades in, one after another, once for each opening of the window. With Reduce Motion it only fades.
struct Arrives: ViewModifier {
    let index: Int, id: String?
    @State private var isHere = false
    @Environment(\.accessibilityReduceMotion) private var still
    func body(content: Content) -> some View {
        content.opacity(isHere ? 1 : 0).offset(y: isHere || still ? 0 : 6)
            .onAppear { guard id.map(Arrivals.isFirst) ?? true else { isHere = true; return }; withAnimation(still ? Motion.fade : Motion.quick.delay(Double(min(index, 6)) * 0.03)) { isHere = true } }
    }
}
/// `id`: the page and the thing. With it, a second visit to the page finds the line simply there.
extension View { func arrives(_ index: Int = 0, id: String? = nil) -> some View { modifier(Arrives(index: index, id: id)) } }
/// The name in this line can be changed.
extension SettingsLine { func named(_ n: Naming?) -> Self { var l = self; l.naming = n; return l } }
/// Something is being looked up. Never blocks the rest of the page.
struct WaitLine: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View { HStack(spacing: 10) { ProgressView().controlSize(.small).frame(width: PanelLook.icon); Text(text).foregroundStyle(PanelLook.quiet) }.frame(minHeight: 30).padding(.horizontal, SettingsLook.pad).padding(.vertical, 6) }
}
/// Nothing can be changed while the helper is silent, so that comes first on every page.
/// One action, the one that can work: an approval macOS waits for, or a start.
struct HelperDownCard: View {
    @Environment(SettingsStore.self) private var store
    @State private var actions: PanelActions?
    /// Nothing was ever read, so there is no page behind it and nothing to call old: the face, one line and the button have the window.
    var isAlone = false
    var body: some View {
        if store.system.helperBlocked { off } else if isAlone { bare } else { down }
    }
    private var bare: some View {
        VStack(spacing: 14) {
            face(side: 96)
            Text(SettingsWords.helperStart).font(.title3)
            start.controlSize(.large).buttonStyle(.borderedProminent)
            if let failed = actions?.problem["helper"] { PanelNoteLine(text: failed, level: .critical).textSelection(.enabled).frame(maxWidth: 420) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 40)
    }
    private var starts: Bool { actions?.busy.contains("helper") == true }
    private func face(side: CGFloat) -> some View { LiveFace(actions?.problem["helper"] != nil ? .fails : starts ? .starts : .asleep, side: side) }
    private var start: some View { Button(PanelWords.startHelper) { let a = actions ?? PanelActions(model: store.model); actions = a; a.startHelper() }.fixedSize().disabled(starts) }
    /// Switched off by a person, so it is said calmly, with the way back.
    private var off: some View {
        SettingsCard { SettingsLine(SetupWord.offTitle, SetupWord.offNote, icon: { LineSymbol("switch.2") }) { Button(SettingsWords.openLoginItems) { SystemSettings.openLoginItems() }.fixedSize() } }
    }
    private var down: some View {
        let read = store.model.readAt.map { PanelWords.lastUpdate(When.at($0)) }
        let failed = actions?.problem["helper"]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                face(side: 44)
                VStack(alignment: .leading, spacing: 1) {
                    Text(SettingsWords.helperDown).font(PanelLook.strong)
                    Text(SettingsWords.join(read, SettingsWords.helperDownDetail)).font(PanelLook.note).foregroundStyle(PanelLook.quiet).lineLimit(2)
                }
                Spacer(minLength: 12)
                start.buttonStyle(.bordered)
            }
            if let failed { PanelNoteLine(text: failed, level: .critical).textSelection(.enabled).underHeader() }
        }
        .padding(SettingsLook.pad).background(.primary.opacity(0.045), in: .rect(cornerRadius: SettingsLook.corner))
    }
}
