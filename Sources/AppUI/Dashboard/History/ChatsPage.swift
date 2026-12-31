import SwiftUI
import HelperCore

/// What the agents did: every chat on every Mac, by project, with what each used and how it ended.
struct ChatsPage: View {
    @Bindable var store: DashStore
    @FocusState private var isFinding: Bool
    @State private var size = CGSize(width: 900, height: 700)
    /// How the list and the chat that is open share the width. Nothing ever lies over the list: what is there can be seen.
    struct Room: Equatable {
        /// `list`: for all the columns that matter. `least`: for the names and when they were.
        static let list: CGFloat = 560, least: CGFloat = 320
        var side: CGFloat = 0, list: CGFloat, isPage = false      // isPage: no room for both, so the chat is a page of its own
        /// `isWide`: somebody gave the chat the whole width.
        init(_ width: CGFloat, hasSide: Bool, isWide: Bool = false) {
            list = width; guard hasSide else { return }; if isWide { side = width; isPage = true; return }
            if width - 381 >= Self.list { side = 380 } else if width - 353 >= Self.least { side = 352 } else { side = width; isPage = true; return }
            list = width - side - 1
        }
    }
    var body: some View {
        let c = store.chats, isLooking = store.place.scope != .titles, hasSide = c.detail != nil || c.group != nil
        let isFirst = c.isAnswered && !c.hasAny && c.rows.isEmpty, room = Room(size.width, hasSide: hasSide)
        VStack(spacing: 0) {
            if isLooking {
                beside(c, hasSide) { VStack(spacing: 0) { HitsBar(store: store); Divider(); HitsList(store: store, chats: c).frame(maxWidth: .infinity, maxHeight: .infinity) } }
            }
            else if isFirst { ChatsFirst(store: store) }
            else {
                if let s = c.saving, s.needsYou { SavingStrip(store: store, line: s).padding(.horizontal, DashLook.edge).padding(.vertical, 8); Divider() }
                // Of nothing there is no figure and no picture: what narrows the list, and the way back.
                let isNone = c.isAnswered && c.rows.isEmpty && store.search.isEmpty && store.place.chats.isNarrowed
                beside(c, hasSide) {
                    VStack(spacing: 0) {
                        if isNone { Color.clear.frame(height: 14) } else if let d = c.days { ChatHead(chats: c, days: d, width: room.list).quiet(c.isHeadOld) } else { Color.clear.frame(height: room.list >= 560 ? 130 : 76) }
                        // Its line is there from the start, so that nothing moves when the projects have been read.
                        if !isNone && c.hasProjects || c.isNaming { Group { if c.projects.isEmpty, c.archived.isEmpty, !c.isNaming { Color.clear.frame(height: ProjectStrip.high) } else { ProjectStrip(store: store, chats: c, width: room.list) } }.padding(.bottom, 6) }
                        ChatTags(store: store, chats: c, hasProject: isNone)
                        Divider()
                        content(c, room.list).frame(maxWidth: .infinity, maxHeight: .infinity)
                        if c.isAnswered { Divider(); ChatFoot(store: store, chats: c) }
                    }
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        // The window makes room by itself where it is too narrow for both.
        .onChange(of: hasSide, initial: true) { store.wantsRoom = $1 }.onDisappear { store.wantsRoom = false }
        .asksToClear(c)
        .toolbar { ToolbarItemGroup(placement: .primaryAction) { if !isLooking, !isFirst { PeriodMenu(store: store, chats: c); FilterButton(store: store, chats: c); AskMenu(store: store, showsList: true, isIcon: true) } } }
        .searchable(text: $store.search, placement: .toolbar, prompt: ChatWords.search)
        .searchScopes(Binding { store.place.scope } set: { store.pick(scope: $0) }, activation: .onSearchPresentation) { ForEach(ChatScope.allCases) { Text(ChatWords.scope($0)).tag($0) } }
        .background { SearchName(name: ChatWords.search) }
        .searchFocused($isFinding).onChange(of: store.finds, initial: true) { a, b in if a != b || b > 0 && store.search.isEmpty && store.wantsCaret { isFinding = true } }
        .onSubmit(of: .search) { store.searchMessages() }
    }
    /// The list, and the chosen chat at its right. Where there is room for one of them, the chat, with a way back.
    private func beside(_ c: ChatStore, _ hasSide: Bool, @ViewBuilder _ list: () -> some View) -> some View {
        let r = Room(size.width, hasSide: hasSide, isWide: c.isWide)
        // The list stays where it is under a chat that has the page, so it is at the same place afterwards.
        return HStack(spacing: 0) {
            // The list has its new width at once and only the chat moves. Moved together, the chips lay over the heading on their way.
            list().frame(maxWidth: .infinity).transaction(value: hasSide) { $0.animation = nil }
            if hasSide, !r.isPage { HStack(spacing: 0) { Divider(); ChatSide(store: store, chats: c) }.frame(width: r.side + 1).background(Look.ground).transition(Self.comes).zIndex(1) }
        }
        .accessibilityHidden(r.isPage)
        .overlay { if hasSide, r.isPage { ChatSide(store: store, chats: c, isPage: true).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect).transition(Self.comes) } }
        .clipped().onExitCommand(perform: hasSide ? { c.leave(isPage: r.isPage) } : nil)
    }
    /// The movement belongs to the chat alone.
    private static var comes: AnyTransition { Motion.isStill ? .opacity.animation(Motion.fade) : .move(edge: .trailing).animation(Motion.move) }
    @ViewBuilder private func content(_ c: ChatStore, _ width: CGFloat) -> some View {
        if !c.rows.isEmpty { ChatTable(store: store, chats: c, width: width).quiet(c.isWaiting) }
        else if !c.isAnswered { if let e = c.problem { PageNote(title: ChatWords.failed, detail: e, button: DashWords.retry) { store.retry() } } else { VStack(spacing: 0) { ForEach(0..<8, id: \.self) { _ in RowShape() } }.padding(.horizontal, 12).padding(.top, 8).frame(maxHeight: .infinity, alignment: .top) } }
        else if !store.search.isEmpty { PageNote(title: ChatWords.noTitle(store.search), detail: nil, button: DashWords.searchMessages, face: .notFound) { store.pick(scope: .messages) } }
        else if store.place.chats.isNarrowed { PageNote(title: ChatWords.noneWith, detail: nil, button: ChatWords.clear, face: .notFound) { c.clear() } }
        else { PageNote(title: ChatWords.none, face: .noChats) }
    }
}
/// The search in the toolbar shows what it is for only as grey words inside it, which are gone with the first letter and are no name to VoiceOver.
private struct SearchName: NSViewRepresentable {
    let name: String
    func makeNSView(context: Context) -> Watch { let v = Watch(); v.name = name; return v }
    func updateNSView(_ v: Watch, context: Context) { v.name = name; v.say() }
    final class Watch: NSView {
        var name = ""
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); say() }
        /// The toolbar has it a moment after the page.
        func say() { DispatchQueue.main.async { [weak self] in guard let self else { return }; for i in window?.toolbar?.items ?? [] { (i as? NSSearchToolbarItem)?.searchField.setAccessibilityLabel(name) } } }
    }
}
/// Nothing at all yet: what will come by itself, and the one thing to turn on.
private struct ChatsFirst: View {
    let store: DashStore
    var body: some View {
        VStack(spacing: 8) {
            Image(part: .history).font(.system(size: 30)).foregroundStyle(PanelLook.quiet).accessibilityHidden(true)
            Text(ChatWords.first).font(.title3.weight(.semibold))
            Text(ChatWords.firstDetail).foregroundStyle(PanelLook.quiet).multilineTextAlignment(.center).frame(maxWidth: 560)
            if store.chats.saving?.act == .choose { Button(ChatWords.chooseFolder) { store.openSettings("storage") }.padding(.top, 6) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(40)
    }
}

// MARK: Filters

private struct PeriodMenu: View {
    let store: DashStore, chats: ChatStore
    var body: some View {
        Picker(DashWords.period, selection: Binding { store.place.chats.span } set: { chats.span($0) }) { ForEach(ChatSpan.allCases) { Text(ChatWords.span($0)).tag($0) } }.pickerStyle(.menu).labelsHidden().fixedSize().help(DashWords.period)
    }
}
/// Everything the list can be narrowed by, in one place and at one look. No menus inside menus.
private struct FilterButton: View {
    let store: DashStore, chats: ChatStore
    @State private var isOpen = false
    var body: some View {
        let n = chats.menus.count { $0.chosen != nil && $0.id != .project }
        Button { isOpen.toggle() } label: { Label(say("Chats.filter"), systemImage: n > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease").foregroundStyle(n > 0 ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary)) }
            .help(say("Chats.filter"))
            .keyboardPopover(isPresented: $isOpen, arrowEdge: .bottom) { ChatFilters(chats: chats) }
    }
}
struct ChatFilters: View {
    let chats: ChatStore
    var body: some View {
        VStack(alignment: .trailing, spacing: 14) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                ForEach(chats.menus) { m in if m.id != .project, m.id != .mac || m.choices.count > 1 || m.chosen != nil {
                    GridRow {
                        Text(ChatWords.field(m.id)).foregroundStyle(PanelLook.quiet).fixedSize()
                        Picker(ChatWords.field(m.id), selection: Binding { m.chosen ?? "" } set: { chats.only(m.id, $0.isEmpty ? nil : $0) }) { Text(ChatWords.any(m.id)).tag(""); Divider(); ForEach(m.choices) { Text($0.title).tag($0.id) } }.pickerStyle(.menu).labelsHidden().frame(width: 210)
                    }
                } }
            }
            Button(ChatWords.clear) { chats.clear() }.disabled(!chats.menus.contains { $0.chosen != nil })
        }
        .padding(16).fixedSize()
    }
}
/// What the list is narrowed to, each with a way to take it back. Nothing when nothing is chosen.
private struct ChatTags: View {
    let store: DashStore, chats: ChatStore
    /// The row of projects is not there to show which of them was chosen.
    var hasProject = false
    var body: some View {
        let q = store.place.chats, set = chats.menus.filter { $0.chosen != nil && (hasProject || $0.id != .project) }
        if q.day != nil || q.picked != nil || !set.isEmpty {
            Flow(gap: 6) {
                if q.day != nil { RemoveChip(title: chats.days?.period ?? "") { chats.day(nil) } }
                if q.picked != nil { RemoveChip(title: q.pickedTitle) { store.narrow { $0.picked = nil; $0.pickedSpan = nil } } }
                ForEach(set) { m in RemoveChip(title: m.title ?? ChatWords.field(m.id)) { chats.only(m.id, nil) } }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, DashLook.edge).padding(.bottom, 10)
        }
    }
}
/// Something the list is narrowed to. A click takes it away.
struct RemoveChip: View {
    let title: String, remove: () -> Void
    @State private var isUnder = false
    var body: some View {
        Button(action: remove) { HStack(spacing: 6) { Text(title).lineLimit(1); Image(systemName: Symbols.close).font(.system(size: 9, weight: .semibold)).foregroundStyle(isUnder ? .primary : PanelLook.quiet) }.font(ChartType.small).padding(.horizontal, 10).frame(height: 28).background(.tint.opacity(isUnder ? 0.22 : 0.13), in: .capsule).contentShape(.capsule) }
            .buttonStyle(.plain).onHover { isUnder = $0 }.help(DashWords.remove(title)).accessibilityLabel(DashWords.remove(title))
    }
}

/// What was just done, with its way back. Otherwise how far the list is read, and what is missing behind one quiet button.
private struct ChatFoot: View {
    let store: DashStore, chats: ChatStore
    var body: some View {
        let f = chats.foot, wrong = store.actions.problem["project"]
        HStack(spacing: 10) {
            if f.isLoading { ProgressView().controlSize(.mini) }
            if let m = chats.moved { Text(m.words).lineLimit(1).help(m.words); Button(PanelWords.undo) { chats.undoMove() }.buttonStyle(.link).keyboardShortcut("z", modifiers: .command).opacity(m.act == nil && !store.model.isPreview ? 0 : 1) }
            else if let c = chats.cleared { Text(c.words).lineLimit(1); if c.isHeld { Button(PanelWords.undo) { chats.undoClear() }.buttonStyle(.link).keyboardShortcut("z", modifiers: .command) } }
            else if let e = wrong ?? chats.problem { Text(e).foregroundStyle(PanelLook.quiet).lineLimit(1).help(e) }
            else if !f.words.isEmpty { Text(f.words).foregroundStyle(PanelLook.quiet).fixedSize() }
            Spacer(minLength: 8)
            // While something can be put back, the line is for that.
            let isPlain = chats.moved == nil && chats.cleared == nil
            if isPlain {
                let gaps = f.gap.map { ChatGaps(words: $0, notes: f.notes).fixedSize() }, saving = chats.saving.map { s in SavingMark(line: s, turnOn: { store.openSettings("storage") }, open: { store.go(.saved) }, goOn: { store.openSettings("setup") }).fixedSize() }
                // Both whole, or the first of them whole: what is missing matters more than when it was last saved.
                ViewThatFits(in: .horizontal) { HStack(spacing: 10) { gaps; saving }; if let gaps { gaps } else { saving } }
            }
        }
        .font(ChartType.small).padding(.horizontal, DashLook.edge).frame(height: 34).moves(Motion.quick, value: chats.moved)
    }
}

extension View {
    /// What still stands there from the question before. It cannot be clicked, because it is not what was asked for. Only how it looks changes slowly: its place is the new one at once.
    func quiet(_ isOld: Bool) -> some View { animation(isOld ? Motion.fade.delay(0.12) : nil) { $0.opacity(isOld ? 0.45 : 1) }.allowsHitTesting(!isOld).accessibilityHidden(isOld) }
}
/// What the list does not hold, when somebody asks.
private struct ChatGaps: View {
    let words: String, notes: [String]
    @State private var isOpen = false
    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 5) { Image(systemName: "info.circle").imageScale(.small); Text(words).lineLimit(1) }.foregroundStyle(PanelLook.quiet).frame(height: 28).contentShape(.rect)
        }
        .buttonStyle(.plain).help(ChatWords.missingHelp)
        .keyboardPopover(isPresented: $isOpen, arrowEdge: .top) { VStack(alignment: .leading, spacing: 8) { ForEach(notes, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) } }.padding(14).frame(width: 320, alignment: .leading) }
    }
}

// MARK: Inside chats

private struct HitsBar: View {
    let store: DashStore
    var body: some View {
        let p = store.history
        HStack(spacing: 10) {
            Button(DashWords.backToHistory, systemImage: Symbols.back) { store.endSearch() }.controlSize(.small)
            if !p.hitsFor.isEmpty { Text(p.isSaved ? DashWords.savedWith(p.hitsFor) : DashWords.messagesWith(p.hitsFor)).font(PanelLook.strong).lineLimit(1) }
            Spacer(minLength: 8)
            if store.place.scope == .messages { MacPicker(macs: p.macs, mac: p.mac, all: nil) { store.pick(runsMac: $0); store.searchMessages() }.controlSize(.small) }
        }
        .padding(.horizontal, DashLook.edge).padding(.vertical, 10)
    }
}
/// Messages with the words looked for, each one a way into its chat, which opens beside them. A search that did not finish never says there are none.
struct HitsList: View {
    let store: DashStore, chats: ChatStore
    @FocusState private var isFocused: Bool
    @State var found = FoundPlay()
    var body: some View {
        let p = store.history
        if p.hitsFor.isEmpty { PageNote(title: ChatWords.pressReturn(store.place.scope), detail: ChatWords.pressReturnDetail(store.place.scope)) }
        else if p.isSearching { PageNote(title: DashWords.searching) }
        else if let e = p.problem { PageNote(title: DashWords.searchFailed, detail: e, button: DashWords.retry) { store.retry() } }
        else if let h = p.hits {
            if h.isEmpty { PageNote(title: p.isWhole ? (p.isSaved ? DashWords.noSaved : DashWords.noMessages) : DashWords.searchFailed, detail: p.hitsNote, face: p.isWhole ? .notFound : nil) }
            else {
                ScrollViewReader { r in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if let n = p.hitsNote { if p.isWhole { Text(n).font(PanelLook.note).foregroundStyle(PanelLook.quiet) } else { PanelNoteLine(text: n, level: .fast) } }
                            // Two messages of one chat are two rows, and the one that was clicked is chosen.
                            ChosenRows(chosen: store.hit) { ForEach(h) { x in HitRow(store: store, chats: chats, hit: x, words: p.hitsFor, isSaved: p.isSaved, found: found) { isFocused = true; found.clicked(x.id, seen: store.isSeen); store.open(hit: x) }.id(x.id) } }
                        }
                        .padding(.horizontal, DashLook.edge - 8).padding(.vertical, 10)
                    }
                    .focusable().focused($isFocused).focusEffectDisabled()
                    .onKeyPress(.downArrow) { step(1, h, r) }.onKeyPress(.upArrow) { step(-1, h, r) }.onKeyPress(.return) { open(store.hit ?? h.first?.id, h) }.onKeyPress(.escape) { guard store.hit != nil else { return .ignored }; store.open(hit: nil); return .handled }
                }
                // The search is asked, so the arrows are for what it found.
                .task(id: h.map(\.id)) { isFocused = true }.onAppear { found.arrived(p, seen: store.isSeen && !store.model.isPreview) }.onDisappear { found.stop() }
                .task(id: h.compactMap(\.chat)) { await chats.look(for: h.compactMap(\.chat)) }
            }
        }
    }
    private func open(_ id: String?, _ h: [HistoryPicture.Hit]) -> KeyPress.Result { guard let x = h.first(where: { $0.id == id }) else { return .ignored }; found.stepped(to: x.id); store.open(hit: x); return .handled }
    private func step(_ n: Int, _ h: [HistoryPicture.Hit], _ r: ScrollViewProxy) -> KeyPress.Result {
        let at = h.firstIndex { $0.id == store.hit }, i = at.map { min(h.count - 1, max(0, $0 + n)) } ?? 0; found.stepped(to: h[i].id); store.open(hit: h[i]); Motion.run(Motion.quick) { r.scrollTo(h[i].id) }; return .handled
    }
}
struct HitRow: View {
    let store: DashStore, chats: ChatStore, hit: HistoryPicture.Hit, words: String, isSaved: Bool, found: FoundPlay, press: () -> Void
    var body: some View {
        let x = hit, l = x.chat.flatMap { chats.found[$0] }, project = l?.project, title = l.flatMap { $0.isUntitled ? nil : $0.title } ?? x.title
        let text = FoundText.marked(x.text, words)
        let canRestore = isSaved && x.isHere, room = ChartType.width(ChatWords.restore) + 36
        ListRow(isChosen: store.hit == x.id, isTop: true, spoken: PanelWords.join([title, x.under, x.text]), press: press) {
            if let l { ChatIcon(brands: l.brands, size: 20) } else if let p = x.provider { ProviderIcon(provider: p, size: 20) } else { Image(systemName: "text.bubble").font(.system(size: 15)).foregroundStyle(PanelLook.quiet) }
        } name: {
            if let project { Circle().fill(chats.colour(of: project)).frame(width: 9, height: 9).help(project).allowsHitTesting(false) }
            Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1).allowsHitTesting(false)
        } under: {
            VStack(alignment: .leading, spacing: 5) {
                Text(text).font(.system(size: 13)).lineLimit(3).foregroundStyle(.primary.opacity(0.85)).fixedSize(horizontal: false, vertical: true).found(x, words, found, l?.provider ?? x.provider).frame(maxWidth: .infinity, minHeight: canRestore ? 22 : nil, alignment: .topLeading).padding(.trailing, canRestore ? room : 0)
                if let e = store.actions.problem["copy/\(x.id)"] { PanelNoteLine(text: e, level: .fast) }
            }
        } end: { Text(x.under).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1) }
        // At the end of the row, on the first line of what was found.
        .overlay(alignment: .topTrailing) {
            if canRestore { Button(ChatWords.restore) { store.openCopy(x.id, x.title) }.controlSize(.small).help(ChatWords.restoreHelp).accessibilityLabel(PanelWords.join([ChatWords.restore, title])).disabled(store.actions.busy.contains("copy/\(x.id)")).padding(.trailing, 8).padding(.top, 26) }
        }
    }
}
enum FoundText {
    /// The words that were looked for stand out in what was found.
    static func marked(_ s: String, _ words: String) -> AttributedString {
        var a = AttributedString(s)
        for w in Set(words.split(whereSeparator: \.isWhitespace).map { String($0).trimmingCharacters(in: .punctuationCharacters) }) where !w.isEmpty {
            var from = s.startIndex
            while from < s.endIndex, let r = s.range(of: w, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], range: from..<s.endIndex) {
                if let x = Range(r, in: a) { a[x].font = .system(size: 13, weight: .bold); a[x].foregroundColor = .primary }; from = r.upperBound
            }
        }
        return a
    }
}
