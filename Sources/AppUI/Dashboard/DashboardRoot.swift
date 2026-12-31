import SwiftUI
import HelperCore

/// The main window: its pages beside a native sidebar. The panel gives the short answer; this is where the detail is.
struct DashboardRoot: View {
    @State private var store: DashStore
    @State private var columns = NavigationSplitViewVisibility.all
    /// The sidebar went by itself. What a person closed or opened stays as it is.
    @State private var madeRoom = false
    /// How wide the window is, and how wide the sidebar was when it was last seen.
    @State private var window: CGFloat = 0
    @State private var side: CGFloat = 184
    /// "Status from 01:43" and the Japanese for "Set up…" have to be whole in it. The width has to be the outermost modifier of the column: under `toolbar(removing:)` it is lost, and the sidebar was 144.
    static let least: CGFloat = 180
    /// An open chat has the room of the sidebar only where the list would lose its columns. It asks the window and never the page: while a window is being built its page is narrow for a moment.
    static func needsRoom(_ window: CGFloat, sidebar: CGFloat) -> Bool { window > 0 && window - sidebar - 381 < ChatsPage.Room.list }
    /// The sidebar goes and the chat comes in one movement. In a window that has just opened both are simply there.
    private func makeRoom(isFirst: Bool = false) {
        let needs = store.wantsRoom && Self.needsRoom(window, sidebar: side)
        func turn(_ to: NavigationSplitViewVisibility) { if isFirst { columns = to } else { Motion.run(Motion.move, still: nil) { columns = to } } }
        if needs, !madeRoom, !hasAsked { hasAsked = true; if columns != .detailOnly { madeRoom = true; turn(.detailOnly) } }
        else if !needs { hasAsked = false; if madeRoom { madeRoom = false; if columns == .detailOnly { turn(.all) } } }
    }
    private func turnSidebar() { madeRoom = false; Motion.run(Motion.move, still: nil) { columns = columns == .all ? .detailOnly : .all } }
    /// Once for each chat that opens, so a sidebar that a person brings back stays.
    @State private var hasAsked = false
    init(model: AppModel) { _store = State(initialValue: .kept(for: model)) }
    init(store: DashStore, hasSidebar: Bool = true) { _store = State(initialValue: store); _columns = State(initialValue: hasSidebar ? .all : .detailOnly) }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) { DashSidebar(store: store).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 >= 160, columns != .detailOnly { side = min(220, $0) } }.toolbar(removing: .sidebarToggle).navigationSplitViewColumnWidth(min: Self.least, ideal: 184, max: 220) } detail: { DashDetail(store: store, isAlone: columns == .detailOnly).toolbar { ToolbarItem(placement: .navigation) { Button(DashWords.sidebar, systemImage: Symbols.sidebar) { turnSidebar() }.help(DashWords.sidebar) } }.toolbar(removing: .sidebarToggle) }
            .background { DashFeed(store: store) }
            .background { DashKeys(store: store) }
            .onChange(of: store.wantsRoom) { makeRoom() }
            .onChange(of: store.sidebarTurns) { turnSidebar() }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in let isFirst = window == 0; window = w; makeRoom(isFirst: isFirst) }
            // A new window asks what size this would like to be. Answering costs one layout; working it out from the pages costs another.
            .frame(minWidth: 0, idealWidth: 1180, maxWidth: .infinity, minHeight: 0, idealHeight: 760, maxHeight: .infinity)
    }
}

/// The one place that listens to the shared model, so a reading that changes nothing on screen redraws nothing.
private struct DashFeed: View {
    let store: DashStore
    var body: some View {
        WindowSight(title: store.part.windowTitle) { store.seen($0) }
            .onChange(of: store.model.readAt) { store.draw() }
            .onChange(of: store.model.panel.colours) { store.draw() }
            .onChange(of: store.model.shown) { store.providersChanged() }
            .onChange(of: store.model.tones.turn) { store.draw() }
            .onChange(of: store.model.connection) { store.draw() }
            .onChange(of: store.actions.busy) { store.draw() }
            .task { await ProviderIcons.shared.prepare() }
            .task(id: store.reading) { await store.follow() }
            .task(id: store.isSeen) { while store.isSeen, !Task.isCancelled { try? await Task.sleep(for: .seconds(30), tolerance: .seconds(5)); store.draw() } }   // "4 min ago" moves on
    }
}
/// Says when the window can be seen. Minimised, hidden and covered all count as no.
struct WindowSight: NSViewRepresentable {
    let title: String, changed: (Bool) -> Void
    func makeNSView(context: Context) -> Watcher { let v = Watcher(changed); v.title = title; return v }
    func updateNSView(_ v: Watcher, context: Context) { v.changed = changed; v.title = title }
    final class Watcher: NSView {
        var changed: (Bool) -> Void
        var title = "" { didSet { if title != oldValue { window?.title = title } } }
        init(_ c: @escaping (Bool) -> Void) { changed = c; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            NotificationCenter.default.removeObserver(self)
            guard let w = window else { return changed(false) }
            NotificationCenter.default.addObserver(self, selector: #selector(look), name: NSWindow.didChangeOcclusionStateNotification, object: w)
            // The window is made with the app's name, which would hide the page's until the first change.
            DispatchQueue.main.async { [weak self] in if let self { window?.title = title } }
            // The first frame must not wait for the window server to say so.
            changed(true)
        }
        @objc private func look() { changed(window.map { $0.occlusionState.contains(.visible) && !$0.isMiniaturized } ?? false) }
    }
}
/// Shortcuts that have no control of their own.
private struct DashKeys: View {
    let store: DashStore
    var body: some View {
        ZStack {
            ForEach(DashPage.allCases, id: \.self) { p in Button(p.title) { store.go(p) }.keyboardShortcut(KeyEquivalent(Character(p.shortcut)), modifiers: .command) }
            Button(DashWords.refresh) { store.refreshPage() }.keyboardShortcut("r", modifiers: .command)
            Button(DashWords.find) { store.find() }.keyboardShortcut("f", modifiers: .command)
            // As in Safari: Control-Tab and Shift-Command-] go on, and with Option a number picks a view of this page.
            Button("") { store.step(1) }.keyboardShortcut(.tab, modifiers: .control); Button("") { store.step(-1) }.keyboardShortcut(.tab, modifiers: [.control, .shift])
            Button("") { store.step(1) }.keyboardShortcut("]", modifiers: [.command, .shift]); Button("") { store.step(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
            ForEach(0..<9, id: \.self) { i in Button("") { store.show(tab: i) }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [.command, .option]) }
            Button(DashWords.back) { store.back() }.keyboardShortcut("[", modifiers: .command); Button(DashWords.forward) { store.forward() }.keyboardShortcut("]", modifiers: .command)
        }
        .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// An extra in the sidebar: its name, and whether it is on. The name is always whole; the state is left out where there is no room for both, and is still said and in the tooltip.
struct SidebarState: View {
    let name: String, state: String?
    var body: some View {
        if let state {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { Text(name).fixedSize(); Spacer(minLength: 0); Text(state).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).fixedSize() }
                Text(name)
            }.help(PanelWords.join([name, state])).accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue(state)
        } else { Text(name) }
    }
}

struct DashSidebar: View {
    @Bindable var store: DashStore
    /// A sidebar row leaves out a symbol taken from our own assets by name. The same symbol as an NSImage is drawn, and tinted like any other.
    private static func icon(_ p: Part, _ macs: [String]) -> Image { p == .macs ? MacsIcon.image(macs, size: 13) : NSImage(named: p.name).map { Image(nsImage: $0) } ?? Image(part: p) }
    var body: some View {
        let search = store.pageSearch, prompt = say("Find.prompt")
        Group { if search.trimmingCharacters(in: .whitespaces).isEmpty { pages } else { FindList(store: store, text: search) } }
            .searchable(text: $store.pageSearch, placement: .sidebar, prompt: Text(prompt))
            .background { SidebarSearchName(prompt: prompt) }
            .onSubmit(of: .search) { if let e = FindList.first(search) { AppFind.open(e.link, in: store) } }
    }
    @ViewBuilder private var pages: some View {
        let s = store.shell
        List(selection: Binding(get: { store.page }, set: { if let p = $0 { store.go(p) } })) {
            ForEach(DashPage.main) { p in Label { Text(p.title) } icon: { Self.icon(p.icon, s.macs) }.badge(p == .overview ? s.items : 0).tag(p) }
            Section(SettingsWords.extras) {
                ForEach(DashPage.extras) { p in Label { if p == .connections { VStack(alignment: .leading, spacing: 0) { Text(p.title); Text(say("Find.connections")).font(PanelLook.note).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85) }.accessibilityElement(children: .combine) } else { SidebarState(name: p.title, state: p == .vpn ? s.vpn : p == .awake ? s.awake : nil) } } icon: { Self.icon(p == .vpn ? s.vpnPart : p == .awake ? s.awakePart : p.icon, s.macs) }.tag(p) }
            }
            // In the list and not under it: Apple asks to keep what matters away from a sidebar's lower edge, which is often off the screen. Both open a window of their own.
            Section {
                SidebarDoor(PanelWords.settings, .general) { store.openSettings("general") }
                SidebarDoor(SettingsWords.openSetUp, .setup) { SettingsLinker.openSetup() }
            }
        }
        .listStyle(.sidebar).accessibilityLabel(DashWords.pages)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 6) {
                if s.isDown { Image(systemName: Symbols.warning).foregroundStyle(.orange).imageScale(.small).accessibilityHidden(true) }
                Text(s.status).font(PanelLook.note).foregroundStyle(PanelLook.quiet).lineLimit(1).help(DashWords.readingHelp)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }
}

/// SwiftUI gives the native sidebar search a placeholder, which disappears as soon as someone types.
/// Keep its name separate from the History search in the toolbar.
struct SidebarSearchName: NSViewRepresentable {
    let prompt: String
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ v: Anchor, context: Context) { v.prompt = prompt; v.schedule() }

    final class Anchor: NSView {
        var prompt = ""
        private weak var named: NSSearchField?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); schedule() }
        func schedule() {
            guard window != nil, !prompt.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window else { return }
                if let named, named.window === window, named.accessibilityLabel() == prompt { return }
                // Stay in the sidebar. Looking for its search must never walk the chat list.
                var root: NSView = self
                while let parent = root.superview, !(parent is NSSplitView), root !== window.contentView { root = parent }
                named = Self.label(in: root, prompt: prompt)
            }
        }

        static func label(in view: NSView, prompt: String) -> NSSearchField? {
            if let field = view as? NSSearchField, field.placeholderString == prompt || field.placeholderAttributedString?.string == prompt {
                field.setAccessibilityLabel(prompt)
                // A search added after the key loop was built may have no neighbours. Leave an
                // existing loop and its current first responder alone.
                if field.previousKeyView == nil, field.nextKeyView == nil, field.canBecomeKeyView {
                    field.window?.recalculateKeyViewLoop()
                }
                return field
            }
            guard !(view is NSTableView) else { return nil }
            for child in view.subviews {
                if let field = label(in: child, prompt: prompt) { return field }
            }
            return nil
        }
    }
}

/// A row that opens a window instead of a page, so it is pressed and never stays chosen.
private struct SidebarDoor: View {
    let title: String, part: Part, open: () -> Void
    init(_ title: String, _ part: Part, _ open: @escaping () -> Void) { self.title = title; self.part = part; self.open = open }
    var body: some View { Button(action: open) { Label { Text(title) } icon: { Image(part: part) }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }.buttonStyle(.plain) }
}

struct DashDetail: View {
    @Bindable var store: DashStore
    /// Without the sidebar the window buttons stand here too.
    var isAlone = false
    @State private var width: CGFloat = 1000
    var body: some View {
        WholeRoom { VStack(spacing: 0) {
            if store.shell.isDown, store.shell.hasFleet { DownBar(store: store) }
            if store.shell.hasFleet, store.part == .compare, store.macs.tabs.count > 1 { MacTabs(store: store) }
            Group {
                if !store.shell.hasFleet, store.shell.isDown { HelperDownNote(store: store) }
                else if !store.shell.hasFleet { PageNote(title: PanelWords.reading) }
                else { switch store.part {
                case .now: OverviewPage(store: store); case .watch: WatchPage(store: store); case .activity: ActivityPage(store: store)
                case .chats: ChatsPage(store: store); case .saved: HistoryPage(store: store)
                case .look: LookPage(store: store)
                case .findings: ReviewsPage(store: store); case .stopped: StoppedPage(store: store); case .changed: ModelsPage(store: store)
                case .compare: MacsPage(store: store)
                case .limits: AccountsPage(store: store); case .tokens: UsagePage(store: store)
                case .stats: StatsPage(store: store)
                case .vpn, .awake, .speed, .connections, .historySettings, .macSettings, .providerSettings: ChoicesPage(store: store, tab: store.part.settings!).id(store.part)
                } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } }
        .overlay(alignment: .bottom) {
            if store.part.offersUsageRefresh { UsageRefreshFeedback(store: store).id(store.part) }
        }
        .background(Look.side).monospacedDigit().onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .navigationTitle(store.part.windowTitle).navigationSubtitle(!store.shell.hasFleet || store.part == .now && width >= (isAlone ? 1000 : 860) || !store.page.tabs.contains(store.part) && !(store.part == .chats && width < (isAlone ? 1000 : 860)) ? store.shell.subtitle : "")      // the views of a page and a search field need its room
        .toolbar { DashTools(store: store, isShort: width < 520 + PartPicker.width(store.page.tabs),
                             compactUsage: store.part == .tokens && width < 910) }
    }
}
/// A page of choices. What it leads to opens where that is: here, or as a tab of Settings.
private struct ChoicesPage: View {
    let store: DashStore, tab: SettingsTab
    var body: some View {
        SettingsDetail(store: store.settings, navigator: store.extras, tab: tab, saysDown: false).onAppear { store.extras.tab = tab }
            .onChange(of: store.extras.tab) { _, t in if t != tab { store.extras.tab = tab; store.openSettings(t.rawValue) } }
    }
}
/// The views of a page, side by side in the middle of the toolbar. In a small window one button with the name of the one that is shown.
private struct PartPicker: View {
    let store: DashStore, isShort: Bool
    static func width(_ all: [DashPart]) -> CGFloat { all.reduce(0) { $0 + ChartType.width($1.title) + 28 } }
    var body: some View {
        let all = Picker(DashWords.show, selection: Binding(get: { store.part }, set: { store.go($0) })) { ForEach(store.page.tabs) { Text($0.title).tag($0) } }.labelsHidden()
        if isShort { all.pickerStyle(.menu).fixedSize() } else { all.pickerStyle(.segmented).fixedSize() }
    }
}
/// The controls of the page on screen, all in the window's own toolbar and always in this order: the period, the Mac, a review from an agent, and reading it again.
private struct DashTools: ToolbarContent {
    @Bindable var store: DashStore
    let isShort: Bool, compactUsage: Bool
    var body: some ToolbarContent {
        let isRead = store.shell.hasFleet
        ToolbarItemGroup(placement: .navigation) {
            Button(DashWords.back, systemImage: Symbols.back) { store.back() }.disabled(!store.canGoBack).help(DashWords.back)
            Button(DashWords.forward, systemImage: Symbols.forward) { store.forward() }.disabled(!store.canGoForward).help(DashWords.forward)
        }
        if isRead, store.page.tabs.contains(store.part) { ToolbarItem(placement: .principal) { PartPicker(store: store, isShort: isShort) } }
        if isRead {
            ToolbarItemGroup(placement: .primaryAction) {
                // At minimum width keep the dates visible before macOS overflows the secondary actions.
                if store.part == .tokens { UsagePeriodButton(store: store) }
                if store.part.offersUsageRefresh { UsageRefreshButton(store: store, compact: isShort || compactUsage) }
                if let d = store.page.door, store.part != d {
                    if compactUsage {
                        Button(d.title, systemImage: Symbols.settings) { store.go(d) }.labelStyle(.iconOnly).help(d.title)
                    } else {
                        Button(d.title, systemImage: Symbols.settings) { store.go(d) }.labelStyle(.titleAndIcon).help(d.title)
                    }
                }
                switch store.part {
                case .activity:
                    Picker(DashWords.period, selection: Binding(get: { store.activity.span }, set: { store.pick(days: $0) })) { ForEach([RunDays.day, .week]) { Text(DashWords.days($0)).tag($0) } }.pickerStyle(.segmented).fixedSize()
                case .stopped:
                    Picker(DashWords.period, selection: Binding(get: { store.agents.days }, set: { store.pick(days: $0) })) { ForEach([RunDays.week, .month, .quarter]) { Text(DashWords.days($0)).tag($0) } }.pickerStyle(.menu).labelsHidden().fixedSize().help(DashWords.period)
                    MacPicker(macs: store.agents.macs, mac: store.agents.mac, all: nil) { store.pick(runsMac: $0) }
                case .findings where store.reviews.picture.shown != nil: AskMenu(store: store, isIcon: isShort)
                case .changed: Button(DashWords.scanAgain, systemImage: Symbols.refresh) { store.retry() }.disabled(store.models.isScanning).help(DashWords.scanAgain)
                default: EmptyView()
                }
            }
        }
    }
}
private struct UsageRefreshButton: View {
    let store: DashStore, compact: Bool
    var body: some View {
        let busy = store.refreshingUsage != nil || store.model.isRefreshingUsage
        let label = say("Dash.refreshUsage")
        let feedback = busy ? say("Dash.refreshingUsage") : store.model.usageRefreshNote
        Button { store.refreshPage() } label: {
            HStack(spacing: 5) {
                Group {
                    if busy { ProgressView().controlSize(.small) }
                    else { Image(systemName: Symbols.refresh) }
                }
                .frame(width: 16, height: 16).accessibilityHidden(true)
                if !compact { Text(store.part == .limits ? DashWords.refresh : label).lineLimit(1) }
            }
        }
        .disabled(busy)
        .help(PanelWords.join(["\(label) ⌘R", feedback]))
        .accessibilityLabel(label)
        .accessibilityValue(feedback ?? "")
    }
}

/// Keep the result readable without changing the height of the Watch timeline.
private struct UsageRefreshFeedback: View {
    let store: DashStore
    var body: some View {
        if let message = store.usageFeedback {
            Text(message).font(PanelLook.note).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(.regularMaterial, in: .rect(cornerRadius: 12))
                .padding(12)
                .allowsHitTesting(false)
                .task(id: message) {
                    AccessibilityNotification.Announcement(message).post()
                    do { try await Task.sleep(for: .seconds(7)) } catch { return }
                    if store.usageFeedback == message { store.usageFeedback = nil }
                }
        }
    }
}

private struct DownBar: View {
    let store: DashStore
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: Symbols.warning).foregroundStyle(.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(store.shell.downTitle).font(PanelLook.strong)
                Text(store.actions.problem["helper"] ?? store.shell.status).font(PanelLook.note).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button(store.shell.downButton) { store.startHelper() }.disabled(store.actions.busy.contains("helper"))
        }
        .padding(.horizontal, DashLook.edge).padding(.vertical, 10).background(.orange.opacity(0.12)).accessibilityElement(children: .contain)
    }
}
private struct HelperDownNote: View {
    let store: DashStore
    /// Asleep while nobody answers, stretching while it is started, asleep again when it did not start. An answer that cannot be read is another matter, without a face.
    private var face: FaceAct? { store.model.isUnreadable ? nil : store.actions.stage != nil ? .starts : store.actions.problem["helper"] != nil ? .fails : .asleep }
    var body: some View { PageNote(title: store.shell.downTitle, detail: store.actions.problem["helper"] ?? DashWords.helperDownDetail, button: store.shell.downButton, face: face) { store.startHelper() } }
}
