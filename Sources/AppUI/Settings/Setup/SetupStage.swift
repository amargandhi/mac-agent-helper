import AppKit
import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// How the set-up looks everywhere: the ground, its cards and its letters.
enum SetupLook {
    static func symbol(_ s: SetupStep) -> String { switch s { case .macs: Part.macs.name; case .history: Part.history.name; case .access: "key" } }
    static let card: CGFloat = 500, text: CGFloat = 520, corner: CGFloat = 13, row: CGFloat = 36, pad: CGFloat = 14
    static let title = Font.system(size: 24, weight: .semibold), body = Font.system(size: 14), note = Font.system(size: 12)
    /// The films are drawn for this ground, so the window has it too.
    static let ground = two(light: NSColor(srgbRed: 245 / 255, green: 245 / 255, blue: 247 / 255, alpha: 1), dark: .windowBackgroundColor)
    static let paper = two(light: .white, dark: NSColor(white: 1, alpha: 0.07)), line = Color.primary.opacity(0.09)
    private static func two(light: NSColor, dark: NSColor) -> Color { Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }) }
}

/// Where the picture, the words and the buttons stand in a window of any size. The drawing is 960 to 848. Pure, so it can be tested.
/// When the words need more than their part, the picture gets smaller first, and only then they scroll.
struct SetupLayout: Equatable {
    static let foot: CGFloat = 36, gap: CGFloat = 14, smallest: CGFloat = 0.5
    /// One unit of the drawing.
    let unit: CGFloat
    /// The top of the whole, the width and scale of the picture, where the words begin, the room they have, and the top of the buttons.
    let top: CGFloat, film: CGFloat, scale: CGFloat, words: CGFloat, room: CGFloat, buttons: CGFloat, scrolls: Bool
    /// `need`: the height of the words when all of them are seen. `small`: a page with the small picture.
    init(_ size: CGSize, need: CGFloat = 0, small: Bool = false) {
        unit = min(size.width / 960, size.height / 848, 0.75); film = 960 * unit
        let whole = 848 * unit, tall = (small ? 218 : 380) * unit, under = (small ? 28 : 22) * unit, end = 38 * unit + Self.foot + Self.gap
        let wanted = tall + under + need + end, all = min(size.height, max(whole, wanted)); top = ((size.height - all) / 2).rounded()
        buttons = top + all - 38 * unit - Self.foot
        let over = max(0, wanted - all); scale = max(Self.smallest, tall > 0 ? (tall - over) / tall : 1)
        words = top + tall * scale + under; room = max(0, buttons - Self.gap - words); scrolls = need > room + 0.5
    }
}
private struct SetupSizeKey: EnvironmentKey { static let defaultValue = CGSize(width: 680, height: 600) }
extension EnvironmentValues { var setupSize: CGSize { get { self[SetupSizeKey.self] } set { self[SetupSizeKey.self] = newValue } } }
/// How much height the words of a page want, so the picture over them can make room.
struct PageNeed: PreferenceKey { static let defaultValue: CGFloat = 0; static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) } }

/// One page: a title, a sentence or two, then what can be chosen, and the buttons. The picture is not here, because it goes on from page to page.
struct SetupPage<Content: View, Foot: View>: View {
    let title: String, sentence: String?, small: Bool, content: Content, foot: Foot
    @State private var need: CGFloat = 0
    /// There is more under the lower edge, so the last row there fades instead of being cut, as in Settings.
    @State private var hasMore = false
    @Environment(\.setupSize) private var size
    @AccessibilityFocusState private var isRead: Bool
    /// `small`: the page has the small picture, not a film.
    init(_ title: String, _ sentence: String? = nil, small: Bool = false, @ViewBuilder content: () -> Content, @ViewBuilder foot: () -> Foot) { self.title = title; self.sentence = sentence; self.small = small; self.content = content(); self.foot = foot() }
    var body: some View {
        let l = SetupLayout(size, need: need, small: small)
        ZStack(alignment: .top) {
            PageKeyboardStart()
            ScrollView {
                VStack(spacing: 0) {
                    Text(title).font(SetupLook.title).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader).accessibilityFocused($isRead)
                    if let sentence, !sentence.isEmpty { Text(sentence).foregroundStyle(PanelLook.quiet).lineSpacing(2).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 5).frame(maxWidth: SetupLook.text) }
                    VStack(spacing: 9) { content }.padding(.top, 13)
                }
                .font(SetupLook.body).frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.bottom, 3).onGeometryChange(for: CGFloat.self, of: \.size.height) { need = $0 }
            }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.containerSize.height - $0.contentInsets.bottom < $0.contentSize.height - 8 } action: { hasMore = $1 }
            .scrollBounceBehavior(.basedOnSize).scrollIndicators(l.scrolls ? .visible : .never).scrollIndicatorsFlash(onAppear: l.scrolls).frame(height: l.room)
            .overlay(alignment: .bottom) { LinearGradient(colors: [SetupLook.ground.opacity(0), SetupLook.ground], startPoint: .top, endPoint: .bottom).frame(height: 32).opacity(hasMore && l.scrolls ? 1 : 0).moves(Motion.fade, value: hasMore).allowsHitTesting(false).accessibilityHidden(true) }
            .offset(y: l.words)
            HStack(spacing: 10) { foot }.buttonBorderShape(.capsule).controlSize(.extraLarge).frame(height: SetupLayout.foot).offset(y: l.buttons)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background { SetupBar() }.preference(key: PageNeed.self, value: need)
        .accessibilityElement(children: .contain)
        // Let the window choose the heading at entry, without moving VoiceOver after someone has navigated.
        .accessibilityDefaultFocus($isRead, true)
    }
}
/// The bar over a page is part of it, and the page says its name itself.
private struct SetupBar: NSViewRepresentable {
    final class Bar: NSView { override func viewDidMoveToWindow() { window?.titlebarAppearsTransparent = true; window?.titleVisibility = .hidden } }
    func makeNSView(context: Context) -> Bar { Bar() }
    func updateNSView(_ v: Bar, context: Context) {}
}
/// Settings and set-up start without editing a field. Only offer a default, never request a focus change.
/// Once Tab leaves this spot it drops out of the key loop for the rest of this page.
struct PageKeyboardStart: View {
    @FocusState private var isHere: Bool
    @State private var isLeft = false
    var body: some View {
        Color.clear.frame(width: 1, height: 1)
            .focusable(!isLeft, interactions: .edit).focused($isHere)
            .focusEffectDisabled().accessibilityHidden(true)
            .defaultFocus($isHere, true)
            .onChange(of: isHere) { was, now in if was, !now { isLeft = true } }
    }
}
/// The words of the page before go out while the new ones come in, so only the picture carries on. Never two pages of words at once.
struct SetupTurn: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var isStill
    func body(content: Content) -> some View { content.transition(.asymmetric(insertion: .opacity.animation(isStill ? Motion.fade : Motion.wordsCome), removal: .opacity.animation(isStill ? Motion.fade : Motion.wordsGo))) }
}

// MARK: Buttons
/// A button at the foot of a page. The main one answers to Return. Tab reaches each of them, also when macOS lets Tab go only to fields, so the set-up never needs a pointer.
struct FootButton: View {
    let title: String; var isMain = false, isBusy = false, busy: String?, key: KeyboardShortcut?; let action: () -> Void
    init(_ title: String, isMain: Bool = false, isBusy: Bool = false, busy: String? = nil, key: KeyboardShortcut? = nil, action: @escaping () -> Void) { self.title = title; self.isMain = isMain; self.isBusy = isBusy; self.busy = busy; self.key = key; self.action = action }
    var body: some View {
        let b = Button(action: action) { Text(title).lineLimit(1).opacity(isBusy ? 0 : 1).overlay { if isBusy { ProgressView().controlSize(.small) } }.frame(minWidth: 58) }.disabled(isBusy).accessibilityLabel(title).accessibilityValue(isBusy ? busy ?? SettingsWords.running : "")
        Group { if isMain { b.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) } else { b.buttonStyle(.bordered).keyboardShortcut(key) } }.modifier(KeyStop(shape: Capsule(), isControl: true, act: { if !isBusy { action() } }))
    }
}
/// A small button in a row, with the same stop for Tab.
struct RowButton: View {
    let title: String, action: () -> Void
    init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }
    var body: some View { Button(title, action: action).fixedSize().modifier(KeyStop(shape: .rect(cornerRadius: 6), isControl: true, act: action)) }
}
/// Something Tab stops at and Space presses, with a ring that shows it. Arrow keys go through what belongs together.
/// It is the same with "Keyboard navigation" on and off in System Settings: macOS's own stop at a button is taken away, so there is never one more or one fewer.
struct KeyStop<S: InsettableShape>: ViewModifier {
    let shape: S; var isControl = false, act: () -> Void, move: ((Int) -> Void)? = nil
    @FocusState private var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled
    func body(content: Content) -> some View {
        Group { if isControl { content.focusable(false) } else { content } }
            .focusable(isEnabled, interactions: .edit).focused($isOn).focusEffectDisabled()
            .onKeyPress(.space) { act(); return .handled }
            .onKeyPress(keys: [.upArrow, .downArrow]) { p in guard let move else { return .ignored }; move(p.key == .upArrow ? -1 : 1); return .handled }
            .overlay { shape.inset(by: -2).stroke(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3).opacity(isOn ? 1 : 0).allowsHitTesting(false) }
    }
}

// MARK: Cards and rows
/// White on the ground, one line between its rows.
struct SetupCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(spacing: 0) { Group(subviews: content) { all in ForEach(Array(all.enumerated()), id: \.element.id) { i, v in if i > 0 { SetupLook.line.frame(height: 1).padding(.leading, SetupLook.pad) }; v } } }
            .background(SetupLook.paper, in: .rect(cornerRadius: SetupLook.corner)).frame(maxWidth: SetupLook.card)
    }
}
/// A mark, a name with a line under it, and something at the end.
struct SetupRow<Mark: View, End: View>: View {
    let title: String, note: String?, mark: Mark, end: End; var naming: Naming?, level = PanelPicture.Level.calm
    /// What a click beside the name does, when the name itself opens to be changed.
    var beside: (() -> Void)?
    init(_ title: String, _ note: String? = nil, level: PanelPicture.Level = .calm, naming: Naming? = nil, @ViewBuilder mark: () -> Mark = { EmptyView() }, @ViewBuilder end: () -> End = { EmptyView() }) { self.title = title; self.note = note; self.level = level; self.naming = naming; self.mark = mark(); self.end = end() }
    func pressed(_ f: (() -> Void)?) -> Self { var r = self; r.beside = f; return r }
    var body: some View {
        HStack(spacing: 11) {
            mark.contentShape(.rect).gesture(TapGesture().onEnded { beside?() }, including: beside == nil ? .none : .all)
            VStack(alignment: .leading, spacing: 1) {
                if let naming { SetupName(title: title, naming: naming) } else { Text(title).lineLimit(1).truncationMode(.middle) }
                if let note { Text(note).font(SetupLook.note).foregroundStyle(level == .calm ? AnyShapeStyle(PanelLook.quiet) : AnyShapeStyle(PanelLook.text(level))).fixedSize(horizontal: false, vertical: true) }
            }
            .layoutPriority(1)
            HStack(spacing: 0) { Spacer(minLength: 8); end.fixedSize().foregroundStyle(PanelLook.quiet) }.modifier(Beneath(act: beside))
        }
        .padding(.horizontal, SetupLook.pad).padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: SetupLook.row, alignment: .leading).contentShape(.rect)
    }
}
/// A name that can be changed: one stop for Tab, and none of its own while it is a field.
private struct SetupName: View {
    let title: String, naming: Naming
    var body: some View {
        let name = NamedTitle(title: title, naming: naming, font: SetupLook.body)
        if Renaming.shared.open == naming.key { name } else { name.modifier(KeyStop(shape: .rect(cornerRadius: 5), isControl: true, act: { Renaming.shared.open = naming.key })) }
    }
}
/// A row that can be clicked everywhere. One that cannot is left as it is: a menu in it then says where the menu really is, and VoiceOver's click meets it.
private struct Beneath: ViewModifier {
    let act: (() -> Void)?
    func body(content: Content) -> some View { if let act { content.contentShape(.rect).onTapGesture(perform: act) } else { content } }
}
/// The mark of a choice, and of something that can be ticked.
struct RadioMark: View { let isOn: Bool; var body: some View { Image(systemName: isOn ? "largecircle.fill.circle" : "circle").font(.system(size: 16)).foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(PanelLook.quiet)).contentTransition(.symbolEffect(.replace)).frame(width: 18).accessibilityHidden(true) } }
struct TickMark: View { let isOn: Bool; var body: some View { Image(systemName: isOn ? "checkmark.square.fill" : "square").font(.system(size: 16)).foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(PanelLook.quiet)).contentTransition(.symbolEffect(.replace)).frame(width: 18).accessibilityHidden(true) } }

/// Choices of which one counts: one stop for Tab, and the arrow keys go through them, as with every group of radio buttons on a Mac.
struct SetupChoices<ID: Hashable, Mark: View, End: View>: View {
    struct Choice { var id: ID, title: String, note: String? = nil, level = PanelPicture.Level.calm, isShut = false }
    let all: [Choice], chosen: ID?; var shows = true
    let mark: (ID) -> Mark, end: (ID) -> End, pick: (ID) -> Void
    /// A click or Space, for a list that is left with it. The arrow keys only choose.
    var press: ((ID) -> Void)?
    @State private var under: ID?
    init(_ all: [Choice], chosen: ID?, @ViewBuilder mark: @escaping (ID) -> Mark, @ViewBuilder end: @escaping (ID) -> End, press: ((ID) -> Void)? = nil, pick: @escaping (ID) -> Void) { self.all = all; self.chosen = chosen; self.mark = mark; self.end = end; self.pick = pick; self.press = press }
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(all.enumerated()), id: \.element.id) { i, c in
                if i > 0 { SetupLook.line.frame(height: 1).padding(.leading, SetupLook.pad) }
                SetupRow(c.title, c.note, level: c.level) { HStack(spacing: 11) { RadioMark(isOn: c.id == chosen); mark(c.id) } } end: { end(c.id) }
                    .opacity(c.isShut ? 0.45 : 1).background(Color.primary.opacity(under == c.id && !c.isShut && c.id != chosen ? 0.04 : 0)).onHover { under = $0 ? c.id : under == c.id ? nil : under }
                    .onTapGesture { act(c) }.disabled(c.isShut)
                    .accessibilityElement(children: .combine).accessibilityAddTraits(c.id == chosen ? [.isButton, .isSelected] : .isButton).accessibilityRemoveTraits(c.isShut ? .isButton : []).accessibilityAction { act(c) }
            }
        }
        .background(SetupLook.paper, in: .rect(cornerRadius: SetupLook.corner)).clipShape(.rect(cornerRadius: SetupLook.corner))
        .modifier(KeyStop(shape: .rect(cornerRadius: SetupLook.corner), act: { if let c = all.first(where: { $0.id == chosen }) ?? open.first { act(c) } }, move: step))
        .frame(maxWidth: SetupLook.card).accessibilityElement(children: .contain)
    }
    private var open: [Choice] { all.filter { !$0.isShut } }
    private func act(_ c: Choice) { guard !c.isShut else { return }; (press ?? pick)(c.id) }
    private func step(_ by: Int) { let l = open; guard !l.isEmpty else { return }; let at = l.firstIndex { $0.id == chosen }.map { min(max($0 + by, 0), l.count - 1) } ?? 0; if l[at].id != chosen { pick(l[at].id) } }
}
/// A row that is pressed: it opens something, or ticks.
struct PressRow<Mark: View, End: View>: View {
    let row: SetupRow<Mark, End>, spoken: String?, isOn: Bool?, act: () -> Void
    @State private var isUnder = false
    /// `isOn`: it is ticked or not. `act` alone: it leads somewhere.
    init(_ row: SetupRow<Mark, End>, spoken: String? = nil, isOn: Bool? = nil, act: @escaping () -> Void) { self.row = row; self.spoken = spoken; self.isOn = isOn; self.act = act }
    var body: some View {
        row.background(Color.primary.opacity(isUnder ? 0.04 : 0)).onHover { isUnder = $0 }.onTapGesture(perform: act)
            .modifier(KeyStop(shape: .rect(cornerRadius: SetupLook.corner).inset(by: 3), act: act))
            .accessibilityElement(children: .combine).accessibilityAddTraits(isOn == nil ? .isButton : [.isButton, .isToggle]).accessibilityValue(isOn.map { $0 ? SettingsWords.on : SettingsWords.off } ?? "").accessibilityAction(.default, act)
            .modifier(Says(words: spoken))
    }
}
/// What VoiceOver says of a row, where its own words leave something out.
private struct Says: ViewModifier { let words: String?; func body(content: Content) -> some View { if let words { content.accessibilityLabel(words) } else { content } } }
/// What leads to another page, at the end of a row.
struct Onward: View { let text: String; var body: some View { HStack(spacing: 5) { Text(text).lineLimit(1).truncationMode(.middle).frame(maxWidth: 200, alignment: .trailing); Image(systemName: "chevron.forward").font(.system(size: 11, weight: .semibold)) } } }
/// One line under the choices: what stands in the way, or what happens by itself.
struct SetupNote: View {
    let text: String; var level = PanelPicture.Level.calm, isBusy = false, leads = false
    /// `leads`: one of several notes, so all begin at the same edge as the words in the card above.
    init(_ text: String, level: PanelPicture.Level = .calm, isBusy: Bool = false, leads: Bool = false) { self.text = text; self.level = level; self.isBusy = isBusy; self.leads = leads }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            if isBusy { ProgressView().controlSize(.mini) } else if level != .calm { Image(systemName: Symbols.warning).font(.system(size: 12)).foregroundStyle(PanelLook.text(level)) }
            Text(text).font(SetupLook.note).foregroundStyle(level == .calm ? AnyShapeStyle(PanelLook.quiet) : AnyShapeStyle(.primary)).multilineTextAlignment(level == .calm && !isBusy && !leads ? .center : .leading).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, leads ? SetupLook.pad : 0).frame(maxWidth: SetupLook.card, alignment: leads ? .leading : .center).accessibilityElement(children: .combine)
    }
}
extension SetupChoices where Mark == EmptyView, End == EmptyView {
    init(_ all: [Choice], chosen: ID?, pick: @escaping (ID) -> Void) { self.init(all, chosen: chosen, mark: { _ in EmptyView() }, end: { _ in EmptyView() }, pick: pick) }
}
