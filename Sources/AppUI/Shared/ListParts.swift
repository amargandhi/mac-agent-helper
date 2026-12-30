import SwiftUI

// The shared look of rows, cards and buttons. See DESIGN.md. LANE: these take the place of PickRow, TileButton, MeterCell and KeyValueRow, which stay until the last screen has left them.

/// Which name is open for writing. One at a time in the whole app. A key is the place and the thing, such as "panel.account.x", because a thing can stand in two lists.
@MainActor @Observable final class Renaming {
    static let shared = Renaming()
    var open: String? { didSet { if open != oldValue { draft = nil } } }
    /// What has been written so far. A list that gets other columns while the window changes is another list, with another field in it.
    @ObservationIgnored var draft: String?
}
/// A name that is changed where it stands: double-click, or `Renaming.shared.open = key` from a menu. Return keeps it, Escape puts it back, empty goes back to the given name.
struct NameLabel: View {
    let name: String, key: String; var given: String?, font = Font.system(size: 13, weight: .medium), lines = 1
    /// false when it could not be kept: the field stays open and `failed` is said under it. nil: this name cannot be changed.
    var keep: ((String) async -> Bool)?, failed: String?
    /// What a single click on the name does, usually choosing its row.
    var press: (() -> Void)?
    /// The click turns something on and off, so it waits until it is not the first half of a double-click. Without this it answers at once, and the second half does nothing.
    var isSwitch = false
    /// The place around it shows that the name is being written, so the field has no box of its own.
    var isBare = false
    /// After it is closed, kept or not.
    var closed: (() -> Void)?
    /// Undoes what the first click of a double-click did, where a click opens and closes something.
    var unpress: (() -> Void)?
    @State private var text = ""
    @State private var isBusy = false
    @State private var hasFailed = false
    @State private var presses = Presses()
    @State private var openedAt = Date.distantPast
    @State private var retaken = 0
    @FocusState private var isFocused: Bool
    private var isOpen: Bool { keep != nil && Renaming.shared.open == key }
    var body: some View {
        if isOpen { field } else {
            let words = Text(name).font(font).lineLimit(lines).truncationMode(.tail).contentShape(.rect).transition(.opacity)
            if keep != nil, isSwitch { words.gesture(TapGesture(count: 2).onEnded { Renaming.shared.open = key }.exclusively(before: TapGesture().onEnded { press?() })) }
            else {
                words.gesture(TapGesture(count: 2).onEnded { if keep != nil { unpress?(); Renaming.shared.open = key } }, including: keep == nil ? .none : .all)
                    .simultaneousGesture(TapGesture().onEnded { pressed() }, including: press == nil ? .none : .all)
            }
        }
    }
    private func pressed() {
        // When it was clicked, not when the app came to it: on a full Mac two clicks can be handled one straight after the other.
        let e = NSApp.currentEvent, at = e.flatMap { [.leftMouseDown, .leftMouseUp].contains($0.type) ? $0.timestamp : nil } ?? ProcessInfo.processInfo.systemUptime
        if !presses.isSecond(at: at) || keep == nil { press?() }
    }
    /// Which clicks are the second half of a double-click, by the times of the clicks themselves.
    struct Presses {
        private var last = -Double.infinity
        mutating func isSecond(at t: TimeInterval, within gap: TimeInterval = NSEvent.doubleClickInterval) -> Bool { let is2 = t - last < gap; last = is2 ? -.infinity : t; return is2 }
    }
    private var field: some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField("", text: Binding { text } set: { text = $0; Renaming.shared.draft = $0 }, prompt: given.map { Text($0) }).textFieldStyle(.plain).font(font).focused($isFocused).disabled(isBusy).accessibilityLabel(say("Settings.name"))
                // The field takes the exact place of the name; only its ground is new.
                .background { if !isBare { RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)).overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.tint, lineWidth: 1.5) }.padding(.horizontal, -5).padding(.vertical, -3) } }
                .onSubmit(finish).onExitCommand { close() }
                .onChange(of: isFocused) { was, now in
                    guard was, !now, !isBusy, isOpen else { return }
                    if retaken < 3, Self.wasTaken(openFor: Date().timeIntervalSince(openedAt), sinceAct: Self.sinceAct(), hasTyped: text != name) { retaken += 1; DispatchQueue.main.async { isFocused = true } } else { finish() }
                }
            if hasFailed, let failed { Text(failed).font(ChartType.small).foregroundStyle(PanelLook.quiet).padding(.top, 4) }
        }
        .onAppear { text = Renaming.shared.draft ?? name; hasFailed = false; openedAt = Date(); retaken = 0; DispatchQueue.main.async { isFocused = true } }
    }
    /// A menu that closes gives the keys back to where they were, just after the field that it opened took them. Nobody left the field, so it takes them again. How long that takes says nothing on a busy Mac: what counts is that nobody clicked or pressed a key since it opened.
    static func wasTaken(openFor open: TimeInterval, sinceAct act: TimeInterval, hasTyped: Bool) -> Bool { !hasTyped && act >= open }
    private static func sinceAct() -> TimeInterval {
        let kinds: [CGEventType] = [.leftMouseDown, .rightMouseDown, .keyDown], own: Set<NSEvent.EventType> = [.leftMouseDown, .rightMouseDown, .keyDown]
        let all = kinds.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? .infinity
        return min(all, NSApp.currentEvent.flatMap { own.contains($0.type) ? ProcessInfo.processInfo.systemUptime - $0.timestamp : nil } ?? .infinity)
    }
    private func close() { Renaming.shared.open = nil; isBusy = false; closed?() }
    private func finish() {
        guard let keep, !isBusy else { return }
        let next = text.trimmingCharacters(in: .whitespacesAndNewlines); guard next != name else { return close() }
        isBusy = true
        Task { if await keep(next) { Motion.run(Motion.fade) { close() } } else { isBusy = false; hasFailed = true; isFocused = true } }
    }
}

/// A list with one chosen row. There is one fill behind the rows, and it slides from the old row to the new one.
struct ChosenRows<Content: View>: View {
    /// What is chosen now, so that only this moves.
    let chosen: String?; var spacing: CGFloat = 2
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }.environment(\.sharesGround, true)
            .backgroundPreferenceValue(ChosenPlace.self) { at in GeometryReader { g in if let at { let r = g[at]; ChosenFill().frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY) } } }
            .moves(Motion.quick, value: chosen)
    }
}
/// Where the chosen row of a list is. The first one found counts: a list has one.
private struct ChosenPlace: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}
extension EnvironmentValues { @Entry var sharesGround = false }
/// The ground of a row: the whole row once, accent in the front window and grey behind.
struct RowGround: View {
    let isChosen: Bool, isUnder: Bool
    @Environment(\.sharesGround) private var shares
    var body: some View {
        ZStack {
            Color.clear
            if isUnder, !isChosen { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.06)) }
            if isChosen, !shares { ChosenFill() }
        }
        .anchorPreference(key: ChosenPlace.self, value: .bounds) { isChosen && shares ? $0 : nil }
    }
}
private struct ChosenFill: View {
    @Environment(\.appearsActive) private var isFront
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        shape.fill(isFront ? Color.accentColor.opacity(scheme == .dark ? 0.24 : 0.14) : .primary.opacity(0.1)).overlay { if contrast == .increased { shape.strokeBorder(.primary.opacity(0.6)) } }
    }
}
/// Picture, name, one figure at the right and at most one quiet line, with an optional bar across the text. All of it is one target.
struct ListRow<Icon: View, Name: View, Under: View, End: View>: View {
    var isChosen = false
    /// The picture stands beside the name, and not in the middle of all the lines.
    var isTop = false
    /// For VoiceOver: the whole row in one sentence.
    let spoken: String, press: () -> Void
    /// Room kept at the right end, for a mark that comes and goes there.
    var room: CGFloat = 0
    /// There is something of its own to press beside the name or under it. Everything else there leaves its clicks to the row.
    var hasLinks = false
    @ViewBuilder let icon: Icon
    @ViewBuilder let name: Name
    @ViewBuilder let under: Under
    @ViewBuilder let end: End
    @State private var isUnder = false
    @FocusState private var isFocused: Bool
    var body: some View {
        HStack(alignment: isTop ? .top : .center, spacing: 10) {
            icon.frame(width: 24).frame(height: isTop ? 17 : nil).allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) { name; Spacer(minLength: 0); end.allowsHitTesting(hasLinks) }
                under.font(ChartType.small).foregroundStyle(PanelLook.quiet).allowsHitTesting(hasLinks)
            }
        }
        .padding(.trailing, room).padding(.horizontal, 8).padding(.vertical, 6).frame(minHeight: 28).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).clipped()
        .background { Button(action: press) { RowGround(isChosen: isChosen, isUnder: isUnder).contentShape(.rect) }.buttonStyle(RowPress()).focused($isFocused).focusEffectDisabled().accessibilityLabel(spoken).accessibilityAddTraits(isChosen ? .isSelected : []) }
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.tint, lineWidth: 2).opacity(isFocused ? 1 : 0).allowsHitTesting(false) }
        .onHover { isUnder = $0 }.geometryGroup()      // words that come in while the row travels, travel with it
    }
}
/// The press answers at once, before anything it starts.
private struct RowPress: ButtonStyle { func makeBody(configuration c: Configuration) -> some View { c.label.frame(maxWidth: .infinity, maxHeight: .infinity).background(.primary.opacity(c.isPressed ? 0.08 : 0), in: .rect(cornerRadius: 8, style: .continuous)) } }

/// A picture button with a target of 28 and a ground under the pointer.
struct IconButton: View {
    let name: String, symbol: String, action: () -> Void
    init(_ name: String, symbol: String, action: @escaping () -> Void) { self.name = name; self.symbol = symbol; self.action = action }
    @State private var isUnder = false
    var body: some View { Button(name, systemImage: symbol, action: action).labelStyle(.iconOnly).buttonStyle(IconPress(isUnder: isUnder)).onHover { isUnder = $0 }.help(name) }
}
private struct IconPress: ButtonStyle {
    let isUnder: Bool
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 14)).foregroundStyle(isUnder ? .primary : PanelLook.quiet).frame(width: 28, height: 28).background(.primary.opacity(c.isPressed ? 0.16 : isUnder ? 0.08 : 0), in: .rect(cornerRadius: 7, style: .continuous)).contentShape(.rect)
    }
}

/// One idea: a small title, its answer, its picture. No sentence that explains it.
struct Card<Content: View, End: View>: View {
    let title: String?, answer: String?, end: End, content: Content
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.cardFills) private var fills
    init(_ title: String? = nil, answer: String? = nil, @ViewBuilder content: () -> Content, @ViewBuilder end: () -> End = { EmptyView() }) { self.title = title; self.answer = answer; self.content = content(); self.end = end() }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if title != nil || answer != nil {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) { if let title { Text(title).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader) }; Spacer(minLength: 0); end }
                    if let answer { Text(answer).font(ChartType.answer).monospacedDigit().fixedSize(horizontal: false, vertical: true) }
                }
            }
            content
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
        .background(Look.ground, in: .rect(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.09)) }
    }
}
/// Two cards side by side end at the same height: `.environment(\.cardFills, true)` around them.
extension EnvironmentValues { @Entry var cardFills = false }
/// The shape of a row while its first reading is on its way. It waits a moment, so a quick answer never flashes.
struct RowShape: View {
    @State private var isShown = false
    var body: some View {
        HStack(spacing: 10) { Circle().frame(width: 22, height: 22); VStack(alignment: .leading, spacing: 6) { Capsule().frame(width: 110, height: 8); Capsule().frame(height: 4) } }
            .foregroundStyle(Color.primary.opacity(0.12)).padding(.horizontal, 8).frame(height: 44).opacity(isShown ? 1 : 0).accessibilityHidden(true)
            .task { try? await Task.sleep(for: .milliseconds(150)); isShown = true }
    }
}
