import AppKit
import SwiftUI
import UniformTypeIdentifiers
import HelperCore

/// The width of each column, so that together they are exactly as wide as the table can be seen. The name of the chat has what is left, and nothing is ever wider than its place.
struct ChatFit: Equatable {
    var project: CGFloat = 0, app: CGFloat = 0, model: CGFloat = 0, result: CGFloat = 0, tokens: CGFloat = 62, when: CGFloat = 84, name: CGFloat = 160
    /// `seen`: what can be seen of the table. `lost`: what it keeps for its edges and between its columns, by how many there are.
    init(_ seen: CGFloat, hasProjects: Bool, isShort: Bool = false, lost: (Int) -> CGFloat = ChatFit.usual) {
        // Beside an open chat in a small window: what it is called, and when. Its figures are in the chat itself.
        if seen < 540 { tokens = 0 }
        if hasProjects, seen >= 560 { project = seen > 1200 ? 140 : 112 }; if seen >= 660 { result = seen > 1200 ? 136 : 120 }; if seen >= 860 { model = seen > 1200 ? 168 : 136 }; if seen >= 1040 { app = seen > 1200 ? 130 : 96 }       // before that its icon says it, and the name of the chat has the room
        // Under the name of its day only the time is told.
        when = isShort ? 64 : seen > 1200 ? 96 : 84
        name = max(90, seen - others - lost(count)).rounded(.down)
    }
    private var there: [CGFloat] { [project, app, model, result, tokens].filter { $0 > 0 } }
    var count: Int { there.count + 2 }
    var others: CGFloat { there.reduce(0, +) + when }
    /// Which columns there is no room for. They are hidden and not taken away: a table without them is another table, and to make one anew holds the window.
    var columns: TableColumnCustomization<ChatLine> {
        var c = TableColumnCustomization<ChatLine>(); for (id, w) in [("project", project), ("app", app), ("model", model), ("tokens", tokens), ("result", result)] { c[visibility: id] = w > 0 ? .visible : .hidden }; return c
    }
    static func usual(_ n: Int) -> CGFloat { CGFloat(n) * 17 + 15 }
}

/// One row of the History table: either a non-selectable day heading or a chat row.
enum ChatTableEntry: Equatable {
    struct DayHeader: Equatable { var id: Date, title: String, note: String }
    case day(DayHeader)
    case chat(ChatLine)

    static func build(rows: [ChatLine], groups: [ChatRows.Day]) -> [ChatTableEntry] {
        if groups.isEmpty { return rows.map(Self.chat) }
        var out: [ChatTableEntry] = []
        out.reserveCapacity(groups.count + rows.count)
        for d in groups {
            out.append(.day(.init(id: d.id, title: d.title, note: d.note)))
            for r in d.rows { out.append(.chat(r)) }
        }
        return out
    }
}

/// The seven fixed columns of the History table, in order.
enum ChatTableColumn: String, CaseIterable {
    case name, project, app, model, tokens, result, when

    var identifier: NSUserInterfaceItemIdentifier { .init(rawValue) }
    var title: String {
        switch self {
        case .name: ChatWords.chat
        case .project: ChatWords.field(.project)
        case .app: ChatWords.app
        case .model: ChatWords.model
        case .tokens: ChatWords.tokens
        case .result: ChatWords.result
        case .when: ChatWords.when
        }
    }
    var headerAlignment: NSTextAlignment { self == .tokens ? .right : .left }
    var defaultAscending: Bool { self != .when && self != .tokens }
    var isAlwaysVisible: Bool { self == .name || self == .when }

    func width(in f: ChatFit) -> CGFloat {
        switch self {
        case .name: f.name
        case .project: f.project
        case .app: f.app
        case .model: f.model
        case .tokens: f.tokens
        case .result: f.result
        case .when: f.when
        }
    }

    static func sortDescriptors(from sort: [KeyPathComparator<ChatLine>]) -> [NSSortDescriptor] {
        guard let first = sort.first else { return [NSSortDescriptor(key: Self.when.rawValue, ascending: false)] }
        let col: Self = switch first.keyPath {
        case \ChatLine.title: .name
        case \ChatLine.projectName: .project
        case \ChatLine.app: .app
        case \ChatLine.model: .model
        case \ChatLine.count: .tokens
        case \ChatLine.result: .result
        default: .when
        }
        return [NSSortDescriptor(key: col.rawValue, ascending: first.order == .forward)]
    }

    static func comparator(from descriptors: [NSSortDescriptor]) -> [KeyPathComparator<ChatLine>] {
        guard let first = descriptors.first, let key = first.key, let col = Self(rawValue: key) else {
            return [KeyPathComparator(\ChatLine.date, order: .reverse)]
        }
        let order: SortOrder = first.ascending ? .forward : .reverse
        switch col {
        case .name: return [KeyPathComparator(\ChatLine.title, order: order)]
        case .project: return [KeyPathComparator(\ChatLine.projectName, order: order)]
        case .app: return [KeyPathComparator(\ChatLine.app, order: order)]
        case .model: return [KeyPathComparator(\ChatLine.model, order: order)]
        case .tokens: return [KeyPathComparator(\ChatLine.count, order: order)]
        case .result: return [KeyPathComparator(\ChatLine.result, order: order)]
        case .when: return [KeyPathComparator(\ChatLine.date, order: order)]
        }
    }
}

/// Every chat, newest first, one line each under its day. The narrower it is, the fewer columns: the rest is in the details beside it.
/// Backed directly by an AppKit NSTableView with group rows rather than SwiftUI's sectioned Table (NSOutlineView), avoiding AppKit's reentrant delegate height caching during section expansion.
struct ChatTable: View {
    let store: DashStore
    @Bindable var chats: ChatStore
    let width: CGFloat

    var body: some View {
        ChatTableRepresentable(
            store: store,
            chats: chats,
            width: width,
            entries: ChatTableEntry.build(rows: chats.rows, groups: chats.groups),
            selected: chats.selected,
            sort: chats.sort,
            hasProjects: !chats.projects.isEmpty,
            isGrouped: !chats.groups.isEmpty,
            question: chats.rowsOf
        )
    }
}

/// The tokens of one chat alone. Where it started others, it says so under the pointer and to VoiceOver, because the open chat counts them too.
struct TokensCell: View {
    let line: ChatLine, subs: Int
    var own: String? { subs > 0 && line.count >= 0 ? PanelWords.join([say("Watch.own"), line.tokens]) : nil }
    var body: some View {
        Text(line.rest > 0 ? "" : line.count < 0 ? ChatWords.dash : line.tokens).monospacedDigit().fontWeight(.medium).foregroundStyle(line.count < 0 ? PanelLook.quiet : .primary)
            .accessibilityLabel(line.count < 0 ? ChatWords.tokensNotKnown : own ?? line.tokens).accessibilityHidden(line.rest > 0).help(own ?? "")
    }
}
private struct DayHead: View {
    let day: ChatTableEntry.DayHeader
    var body: some View {
        HStack(spacing: 8) {
            if day.id == .distantFuture { LiveDot(size: 7) }
            Text(day.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary); Text(day.note).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit(); Spacer(minLength: 0)
        }
        .textCase(nil).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

// MARK: AppKit table host

private struct ChatTableRepresentable: NSViewRepresentable {
    let store: DashStore
    let chats: ChatStore
    let width: CGFloat
    let entries: [ChatTableEntry]
    let selected: Set<String>
    let sort: [KeyPathComparator<ChatLine>]
    let hasProjects: Bool
    let isGrouped: Bool
    let question: ChatQuery?

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, chats: chats, question: question)
    }

    func makeNSView(context: Context) -> ChatScrollView {
        let c = context.coordinator
        let scroll = ChatScrollView()
        let table = ChatNSTableView()

        for col in ChatTableColumn.allCases {
            let tc = NSTableColumn(identifier: col.identifier)
            tc.title = col.title
            tc.headerCell.alignment = col.headerAlignment
            tc.resizingMask = []
            tc.isEditable = false
            tc.sortDescriptorPrototype = NSSortDescriptor(key: col.rawValue, ascending: col.defaultAscending)
            table.addTableColumn(tc)
        }

        table.style = .inset
        table.setAccessibilityLabel(DashPart.chats.title)
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.usesAlternatingRowBackgroundColors = false
        table.usesAutomaticRowHeights = false
        table.rowHeight = Coordinator.rowHeight
        table.intercellSpacing = NSSize(width: 17, height: 0)
        table.floatsGroupRows = false
        table.backgroundColor = .clear
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsColumnReordering = false
        table.allowsColumnResizing = false
        table.setDraggingSourceOperationMask(.move, forLocal: true)

        table.dataSource = c
        table.delegate = c
        table.target = c
        table.doubleAction = #selector(Coordinator.doubleClicked(_:))
        let menu = NSMenu()
        menu.delegate = c
        table.menu = menu

        table.onReturn = { [weak c] in c?.handleReturn() ?? false }
        table.onArrow = { [weak c] expand in c?.handleArrow(expand) ?? false }
        table.onEscape = { [weak c] in c?.handleEscape() ?? false }

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.horizontalScrollElasticity = .none
        scroll.autohidesScrollers = true

        c.attach(scroll: scroll, table: table)
        c.update(store: store, chats: chats, width: width, entries: entries, selected: selected, sort: sort, hasProjects: hasProjects, isGrouped: isGrouped, question: question, isInitial: true)
        return scroll
    }

    func updateNSView(_ scroll: ChatScrollView, context: Context) {
        context.coordinator.update(store: store, chats: chats, width: width, entries: entries, selected: selected, sort: sort, hasProjects: hasProjects, isGrouped: isGrouped, question: question, isInitial: false)
    }

    static func dismantleNSView(_ scroll: ChatScrollView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        static let rowHeight: CGFloat = 38
        static let groupHeight: CGFloat = 28
        private static let dayIdentifier = NSUserInterfaceItemIdentifier("day")

        private struct CellStyle: Equatable {
            var showsMark: Bool, showsProject: Bool, modelWidth: CGFloat, isGrouped: Bool
        }

        private var store: DashStore
        private var chats: ChatStore
        private weak var scrollView: ChatScrollView?
        private weak var tableView: ChatNSTableView?

        private var entries: [ChatTableEntry] = []
        private var rowIndexByID: [String: Int] = [:]
        private var lastWidth: CGFloat = 0
        private var lastHasProjects = false
        private var lastIsGrouped = false
        private var lastFit = ChatFit(0, hasProjects: false)
        private var lastCellStyle = CellStyle(showsMark: false, showsProject: false, modelWidth: 0, isGrouped: false)
        private var lastQuestion: ChatQuery?
        private var measuredEach: CGFloat?
        private var measuredEdges: CGFloat?

        private var isSyncingSelection = false
        private var isSyncingSort = false
        private var layoutSyncScheduled = false
        private let slow = SlowClick()

        init(store: DashStore, chats: ChatStore, question: ChatQuery?) {
            self.store = store
            self.chats = chats
            self.lastQuestion = question
            super.init()
        }

        func attach(scroll: ChatScrollView, table: ChatNSTableView) {
            scrollView = scroll
            tableView = table
            scroll.onLayout = { [weak self] in self?.scheduleLayoutSync() }
            scroll.onWindowChange = { [weak self] window in self?.windowChanged(window) }
        }

        func teardown() {
            slow.stop()
            scrollView?.onLayout = nil
            scrollView?.onWindowChange = nil
            tableView?.dataSource = nil
            tableView?.delegate = nil
            tableView?.target = nil
            tableView?.menu?.delegate = nil
            tableView?.menu = nil
            tableView?.onReturn = nil
            tableView?.onArrow = nil
            tableView?.onEscape = nil
        }

        private func windowChanged(_ window: NSWindow?) {
            slow.isStill = { [weak scrollView] in scrollView?.window?.isKeyWindow == true }
            if window == nil {
                slow.stop()
            } else {
                slow.start { [weak tableView] in tableView }
                scheduleLayoutSync()
            }
        }

        func update(
            store: DashStore,
            chats: ChatStore,
            width: CGFloat,
            entries: [ChatTableEntry],
            selected: Set<String>,
            sort: [KeyPathComparator<ChatLine>],
            hasProjects: Bool,
            isGrouped: Bool,
            question: ChatQuery?,
            isInitial: Bool
        ) {
            self.store = store
            self.chats = chats
            self.lastWidth = width
            self.lastHasProjects = hasProjects
            self.lastIsGrouped = isGrouped
            updateSlowClick()

            guard let tableView else { return }
            if tableView.effectiveStyle != .inset { tableView.style = .inset }
            if let scrollView, scrollView.hasHorizontalScroller {
                scrollView.hasHorizontalScroller = false
                scrollView.horizontalScrollElasticity = .none
            }

            syncSort(sort)

            let seen = currentSeenWidth()
            let fit = computeFit(seen: seen, hasProjects: hasProjects, isGrouped: isGrouped)
            let (visibilityChanged, widthChanged) = applyColumns(fit: fit, on: tableView)
            let style = CellStyle(showsMark: fit.result == 0, showsProject: fit.project == 0, modelWidth: fit.model, isGrouped: isGrouped)
            let styleChanged = style != lastCellStyle
            lastFit = fit
            lastCellStyle = style

            let entriesChanged = isInitial || entries != self.entries
            if entriesChanged {
                self.entries = entries
                var map: [String: Int] = [:]
                map.reserveCapacity(entries.count)
                for (i, entry) in entries.enumerated() {
                    if case .chat(let r) = entry { map[r.id] = i }
                }
                rowIndexByID = map
                let wasSyncing = isSyncingSelection
                isSyncingSelection = true
                tableView.reloadData()
                syncSelection(selected, force: true)
                isSyncingSelection = wasSyncing
            } else {
                if visibilityChanged || styleChanged {
                    refreshVisibleCells(on: tableView, reloadColumns: visibilityChanged)
                } else if widthChanged {
                    tableView.tile()
                }
                syncSelection(selected, force: false)
            }

            if !isInitial, question != lastQuestion {
                lastQuestion = question
                scrollToTop()
            } else if isInitial {
                lastQuestion = question
            }

            measureEdgesIfReady()
        }

        private func updateSlowClick() {
            let chats = self.chats
            slow.ask = .init(
                only: { [weak chats] in chats.flatMap { $0.chosen.count == 1 ? $0.chosen.first : nil } },
                isName: { [weak p = chats.pointed] at in p?.name?.holds(at) == true },
                act: { [weak chats] in chats?.slowClick(on: $0) }
            )
        }

        private func currentSeenWidth() -> CGFloat {
            let clipW = scrollView?.contentView.bounds.width ?? 0
            return clipW > 0 ? clipW : lastWidth
        }

        private func computeFit(seen rawSeen: CGFloat, hasProjects: Bool, isGrouped: Bool) -> ChatFit {
            let seen = max(1, rawSeen.rounded(.down))
            return ChatFit(seen, hasProjects: hasProjects, isShort: isGrouped, lost: { n in
                if let measuredEach, let measuredEdges {
                    return measuredEach * CGFloat(n) + measuredEdges
                }
                return ChatFit.usual(n)
            })
        }

        private func applyColumns(fit: ChatFit, on tableView: NSTableView) -> (visibilityChanged: Bool, widthChanged: Bool) {
            var visibilityChanged = false
            var widthChanged = false
            for (idx, col) in ChatTableColumn.allCases.enumerated() {
                let tc = tableView.tableColumns[idx]
                let w = col.width(in: fit)
                let hidden = !col.isAlwaysVisible && w <= 0
                let targetWidth = max(20, w)
                if tc.isHidden != hidden {
                    tc.isHidden = hidden
                    visibilityChanged = true
                }
                if abs(tc.width - targetWidth) > 0.25 {
                    tc.width = targetWidth
                    widthChanged = true
                }
            }
            return (visibilityChanged, widthChanged)
        }

        private func refreshVisibleCells(on tableView: NSTableView, reloadColumns: Bool) {
            tableView.tile()
            let range = tableView.rows(in: tableView.visibleRect)
            guard range.length > 0 else { return }
            var chatRows = IndexSet()
            for r in range.location..<(range.location + range.length) where entries.indices.contains(r) {
                if case .chat = entries[r] { chatRows.insert(r) }
            }
            guard !chatRows.isEmpty else { return }
            if reloadColumns {
                tableView.reloadData(forRowIndexes: chatRows, columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns))
            } else {
                tableView.enumerateAvailableRowViews { rowView, row in
                    guard !rowView.isGroupRowStyle, entries.indices.contains(row), case .chat(let line) = entries[row] else { return }
                    for (idx, col) in ChatTableColumn.allCases.enumerated() where !tableView.tableColumns[idx].isHidden {
                        if let cell = tableView.view(atColumn: idx, row: row, makeIfNecessary: false) as? ChatCellHost {
                            configure(cell: cell, column: col, line: line)
                        }
                    }
                }
            }
        }

        private func scheduleLayoutSync() {
            guard !layoutSyncScheduled else { return }
            layoutSyncScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.layoutSyncScheduled = false
                self.syncLayout()
            }
        }

        private func syncLayout() {
            guard let tableView, let scrollView else { return }
            if scrollView.hasHorizontalScroller {
                scrollView.hasHorizontalScroller = false
                scrollView.horizontalScrollElasticity = .none
            }
            if tableView.effectiveStyle != .inset { tableView.style = .inset }
            measureEdgesIfReady()
            let seen = currentSeenWidth()
            guard seen > 0 else { return }
            let fit = computeFit(seen: seen, hasProjects: lastHasProjects, isGrouped: lastIsGrouped)
            guard fit != lastFit else { return }
            let (visibilityChanged, widthChanged) = applyColumns(fit: fit, on: tableView)
            let style = CellStyle(showsMark: fit.result == 0, showsProject: fit.project == 0, modelWidth: fit.model, isGrouped: lastIsGrouped)
            let styleChanged = style != lastCellStyle
            lastFit = fit
            lastCellStyle = style
            if visibilityChanged || styleChanged {
                refreshVisibleCells(on: tableView, reloadColumns: visibilityChanged)
            } else if widthChanged {
                tableView.tile()
            }
        }

        private func measureEdgesIfReady() {
            guard let tableView, tableView.window != nil else { return }
            let there = tableView.tableColumns.indices.filter { !tableView.tableColumns[$0].isHidden }
            guard let one = there.first, let end = there.last else { return }
            let a = tableView.rect(ofColumn: one), z = tableView.rect(ofColumn: end)
            guard z.maxX > a.minX else { return }
            let sum = there.reduce(CGFloat(0)) { $0 + tableView.tableColumns[$1].width }
            let each = tableView.intercellSpacing.width
            let edges = max(0, (z.maxX - a.minX - sum - each * CGFloat(there.count)) + 2 * a.minX)
            if measuredEach != each || measuredEdges != edges {
                measuredEach = each
                measuredEdges = edges
                scheduleLayoutSync()
            }
        }

        private func scrollToTop() {
            guard let scrollView else { return }
            let clip = scrollView.contentView
            let top = clip.constrainBoundsRect(NSRect(origin: .init(x: clip.bounds.minX, y: -clip.contentInsets.top), size: clip.bounds.size)).origin
            clip.scroll(to: top)
            scrollView.reflectScrolledClipView(clip)
        }

        private func syncSelection(_ selected: Set<String>, force: Bool) {
            guard let tableView else { return }
            var desired = IndexSet()
            for id in selected {
                if let idx = rowIndexByID[id] { desired.insert(idx) }
            }
            guard force || desired != tableView.selectedRowIndexes else { return }
            let wasSyncing = isSyncingSelection
            isSyncingSelection = true
            defer { isSyncingSelection = wasSyncing }
            tableView.selectRowIndexes(desired, byExtendingSelection: false)
        }

        private func syncSort(_ sort: [KeyPathComparator<ChatLine>]) {
            guard let tableView else { return }
            let target = ChatTableColumn.sortDescriptors(from: sort)
            if tableView.sortDescriptors != target {
                isSyncingSort = true
                defer { isSyncingSort = false }
                tableView.sortDescriptors = target
            }
        }

        // MARK: Keyboard & double-click

        func handleReturn() -> Bool {
            guard let id = chats.chosen.first, chats.chosen.count == 1, chats.canName(id) else { return false }
            Renaming.shared.open = ChatStore.rowKey(id)
            return true
        }

        func handleArrow(_ expand: Bool) -> Bool {
            let c = chats.chosenRows
            guard !c.isEmpty else { return false }
            c.forEach { chats.unfold($0, expand) }
            return true
        }

        func handleEscape() -> Bool {
            guard !store.place.runs.isEmpty else { return false }
            chats.choose([])
            return true
        }

        @objc func doubleClicked(_ sender: Any?) {
            guard let tableView else { return }
            let row = tableView.clickedRow
            guard entries.indices.contains(row), case .chat(let r) = entries[row] else { return }
            if tableView.selectedRowIndexes.count <= 1 {
                chats.unfold(r.id)
            }
        }

        // MARK: NSTableViewDataSource

        func numberOfRows(in tableView: NSTableView) -> Int {
            entries.count
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !isSyncingSort else { return }
            let next = ChatTableColumn.comparator(from: tableView.sortDescriptors)
            if next != chats.sort {
                chats.sort = next
            }
        }

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard entries.indices.contains(row), case .chat(let r) = entries[row],
                  chats.canSort, !r.isSub, r.rest == 0 else { return nil }
            _ = chats.drag(r.id)
            let item = NSPasteboardItem()
            item.setData(Data(), forType: NSPasteboard.PasteboardType(UTType.chats.identifier))
            return item
        }

        // MARK: NSTableViewDelegate

        func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
            guard entries.indices.contains(row) else { return false }
            if case .day = entries[row] { return true }
            return false
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard entries.indices.contains(row) else { return Self.rowHeight }
            if case .day = entries[row] { return Self.groupHeight }
            return Self.rowHeight
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            guard entries.indices.contains(row) else { return false }
            if case .day = entries[row] { return false }
            return true
        }

        func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet) -> IndexSet {
            var allowed = IndexSet()
            for row in proposedSelectionIndexes where entries.indices.contains(row) {
                if case .chat = entries[row] { allowed.insert(row) }
            }
            return allowed
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let rv = ChatTableRowView()
            rv.drawsBottomLine = true
            return rv
        }

        func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
            guard row >= max(0, entries.count - 41), entries.indices.contains(row), case .chat(let r) = entries[row] else { return }
            let id = r.id
            DispatchQueue.main.async { [weak chats] in chats?.reached(id) }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard entries.indices.contains(row) else { return nil }
            switch entries[row] {
            case .day(let d):
                let cell = (tableView.makeView(withIdentifier: Self.dayIdentifier, owner: self) as? ChatCellHost) ?? ChatCellHost(identifier: Self.dayIdentifier)
                cell.set(DayHead(day: d))
                return cell
            case .chat(let r):
                guard let colID = tableColumn?.identifier, let col = ChatTableColumn(rawValue: colID.rawValue) else { return nil }
                let cell = (tableView.makeView(withIdentifier: colID, owner: self) as? ChatCellHost) ?? ChatCellHost(identifier: colID)
                configure(cell: cell, column: col, line: r)
                return cell
            }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isSyncingSelection, let tableView else { return }
            var ids: Set<String> = []
            for row in tableView.selectedRowIndexes where entries.indices.contains(row) {
                if case .chat(let r) = entries[row] { ids.insert(r.id) }
            }
            if ids != chats.selected {
                chats.choose(rows: ids)
            }
        }

        private func configure(cell: ChatCellHost, column: ChatTableColumn, line r: ChatLine) {
            let style = lastCellStyle
            switch column {
            case .name:
                cell.set(ChatCell(chats: chats, line: r, showsMark: style.showsMark, showsProject: style.showsProject).id(r.id).pointed(chats, r))
            case .project:
                cell.set(ProjectCell(chats: chats, line: r).pointed(chats, r))
            case .app:
                cell.set(PlainCell(r.same.contains(.app) ? "" : r.app).pointed(chats, r))
            case .model:
                cell.set(ModelCell(line: r, width: style.modelWidth).pointed(chats, r))
            case .tokens:
                cell.set(TokensCell(line: r, subs: r.rest > 0 || !r.fold.isEmpty ? 0 : chats.subs(of: r.id) ?? 0).pointed(chats, r, .trailing))
            case .result:
                cell.set(ResultCell(line: r).pointed(chats, r))
            case .when:
                cell.set(Text(style.isGrouped ? r.clock : r.when).foregroundStyle(PanelLook.quiet).lineLimit(1).pointed(chats, r))
            }
        }

        // MARK: NSMenuDelegate

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let tableView else { return }
            let clicked = tableView.clickedRow
            guard entries.indices.contains(clicked), case .chat(let clickedLine) = entries[clicked] else { return }
            let rowIDs: Set<String>
            if tableView.selectedRowIndexes.contains(clicked) {
                var set: Set<String> = []
                for r in tableView.selectedRowIndexes where entries.indices.contains(r) {
                    if case .chat(let l) = entries[r] { set.insert(l.id) }
                }
                rowIDs = set
            } else {
                rowIDs = [clickedLine.id]
            }
            let ids = chats.chats(rowIDs)
            guard !ids.isEmpty else { return }
            let rows = chats.lines(ids), places = Set(rows.map(\.project))
            let now: String? = places.count == 1 ? places.first ?? nil : nil
            if chats.canSort, rows.contains(where: { !$0.isSub }) {
                let moveItem = NSMenuItem(title: say("Chats.moveTo"), action: nil, keyEquivalent: "")
                let sub = NSMenu(title: say("Chats.moveTo"))
                for p in chats.projects.filter({ !$0.isFolder }).prefix(40) {
                    sub.addItem(menuItem(p.name, checked: now == p.name) { [weak chats] in chats?.put(ids, into: p) })
                }
                let folders = Array(chats.projects.filter(\.isFolder).prefix(20))
                if !folders.isEmpty {
                    sub.addItem(.sectionHeader(title: say("Chats.folders")))
                    for p in folders {
                        sub.addItem(menuItem(p.name, checked: now == p.name) { [weak chats] in chats?.put(ids, into: p) })
                    }
                }
                sub.addItem(.separator())
                sub.addItem(menuItem(say("Chats.newProject")) { [weak chats] in chats?.startProject(ids) })
                if now != nil || ids.count > 1 {
                    sub.addItem(menuItem(say("Chats.takeOut")) { [weak chats] in chats?.put(ids, into: nil) })
                }
                moveItem.submenu = sub
                menu.addItem(moveItem)
            }
            if ids.count == 1, let id = ids.first, chats.canName(id) {
                if !menu.items.isEmpty { menu.addItem(.separator()) }
                menu.addItem(menuItem(say("Chats.rename")) { Renaming.shared.open = ChatStore.rowKey(id) })
                if chats.isNamed(id) {
                    menu.addItem(menuItem(say("Chats.firstTitle")) { [weak chats] in Task { _ = await chats?.rename(chat: id, to: "") } })
                }
            }
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(menuItem(ChatWords.askAbout(ids.count)) { [weak store, weak chats] in
                guard let store, let chats else { return }
                store.copyRequest(chats.request(ids))
            })
            if chats.canClear(ids) {
                menu.addItem(.separator())
                menu.addItem(menuItem(say("Chats.clear.menu")) { [weak chats] in chats?.askToClear(ids) })
            }
        }

        private func menuItem(_ title: String, checked: Bool = false, action: @escaping @MainActor () -> Void) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(performMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action
            if checked { item.state = .on }
            return item
        }

        @objc private func performMenuAction(_ sender: NSMenuItem) {
            (sender.representedObject as? @MainActor () -> Void)?()
        }
    }
}

private final class ChatScrollView: NSScrollView {
    var onLayout: (() -> Void)?
    var onWindowChange: ((NSWindow?) -> Void)?
    override func layout() {
        super.layout()
        onLayout?()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window)
    }
}

private final class ChatNSTableView: NSTableView {
    var onReturn: (() -> Bool)?
    var onArrow: ((Bool) -> Bool)?
    var onEscape: (() -> Bool)?

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty {
            switch event.keyCode {
            case 36, 76:
                if onReturn?() == true { return }
            case 124:
                if onArrow?(true) == true { return }
            case 123:
                if onArrow?(false) == true { return }
            case 53:
                if onEscape?() == true { return }
            default:
                break
            }
        }
        super.keyDown(with: event)
    }
}

private final class ChatTableRowView: NSTableRowView {
    var drawsBottomLine = true { didSet { if drawsBottomLine != oldValue { needsDisplay = true } } }
    override var isSelected: Bool { didSet { if isSelected != oldValue { needsDisplay = true } } }
    override var isNextRowSelected: Bool { didSet { if isNextRowSelected != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard drawsBottomLine, !isSelected, !isNextRowSelected else { return }
        let h = 1 / max(1, window?.backingScaleFactor ?? 2)
        NSColor.separatorColor.setFill()
        NSRect(x: 16, y: bounds.maxY - h, width: max(0, bounds.width - 32), height: h).fill()
    }
}

@MainActor @Observable private final class CellEmphasis {
    var isEmphasized = false
}

private struct EmphaticHost<Content: View>: View {
    let emphasis: CellEmphasis
    let content: Content
    var body: some View {
        content.environment(\.backgroundProminence, emphasis.isEmphasized ? .increased : .standard)
    }
}

private final class ChatCellHost: NSTableCellView {
    let emphasis = CellEmphasis()
    let hostingView: NSHostingView<AnyView>

    init(identifier: NSUserInterfaceItemIdentifier) {
        hostingView = NSHostingView(rootView: AnyView(EmptyView()))
        hostingView.sizingOptions = []
        super.init(frame: .zero)
        self.identifier = identifier
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            let on = backgroundStyle == .emphasized
            if emphasis.isEmphasized != on { emphasis.isEmphasized = on }
        }
    }

    func set<Content: View>(_ content: Content) {
        hostingView.rootView = AnyView(EmphaticHost(emphasis: emphasis, content: content))
    }
}
/// The second, slow click on a name, as in the Finder. It only listens: every click still goes to the table, which chooses, drags and opens as before.
@MainActor final class SlowClick {
    /// `only`: the one row that is chosen, now. `isName`: whether a place in the window is on that row's name.
    struct Ask { var only: () -> String?, isName: (NSPoint) -> Bool, act: (String) -> Void }
    var ask: Ask?
    var wait = NSEvent.doubleClickInterval
    /// Whether somebody still looks at this window when the wait is over.
    var isStill: () -> Bool = { true }
    private var monitor: Any?, down: (id: String, at: NSPoint)?, waiting: Task<Void, Never>?
    func start(_ table: @escaping () -> NSTableView?) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .keyDown]) { [weak self] e in
            MainActor.assumeIsolated {
                guard let self else { return }; if e.type == .keyDown || e.type == .rightMouseDown { return self.cancel() }
                guard let t = table(), t.window === e.window else { return self.cancel() }
                // What lies over the list, as the open chat does in a small window, has its own clicks.
                let p = e.locationInWindow, all = t.window?.contentView, isTable = all.flatMap { v in v.hitTest(v.superview?.convert(p, from: nil) ?? p) }?.isDescendant(of: t) == true
                if e.type == .leftMouseDown { let row = isTable ? t.row(at: t.convert(p, from: nil)) : -1; self.press(isChosen: row >= 0 && t.selectedRowIndexes == [row], at: p, count: e.clickCount, isPlain: e.modifierFlags.isDisjoint(with: [.command, .shift, .control, .option])) } else { self.lift(at: e.locationInWindow) }
            }
            return e
        }
    }
    func stop() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil; cancel() }
    func cancel() { waiting?.cancel(); waiting = nil; down = nil }
    /// The table has not heard of this click yet, so what is chosen is what was chosen before it.
    func press(isChosen: Bool, at p: NSPoint, count: Int, isPlain: Bool = true) {
        cancel(); guard isChosen, isPlain, count == 1, let ask, let id = ask.only(), ask.isName(p) else { return }; down = (id, p)
    }
    func lift(at p: NSPoint) {
        guard let d = down else { return }; down = nil; guard hypot(p.x - d.at.x, p.y - d.at.y) < 4 else { return }
        // It could still be the first half of a double-click.
        waiting = Task { [weak self, wait] in try? await Task.sleep(for: .seconds(wait)); guard !Task.isCancelled, let self, let ask, isStill(), ask.only() == d.id else { return }; ask.act(d.id) }
    }
}
/// The row under the pointer, and the place of the chosen one's name. Each row hears only of itself: every cell is a view tree of its own, so a change that all of them hear of costs a frame.
@MainActor @Observable final class PointedRow {
    @MainActor @Observable final class Row { fileprivate(set) var isOn = false; fileprivate(set) var isOnly = false }
    private(set) var id: String? { didSet { guard id != oldValue else { return }; if let o = oldValue { rows[o]?.isOn = false }; if let id { rows[id]?.isOn = true } } }
    /// The one row that is chosen. nil: none or several.
    @ObservationIgnored var only: String? { didSet { guard only != oldValue else { return }; if let o = oldValue { rows[o]?.isOnly = false }; if let only { rows[only]?.isOnly = true } } }
    /// Kept as long as the window is: a cell on screen may hold on to its own, and a new one beside it would say nothing to it.
    @ObservationIgnored private var rows: [String: Row] = [:]
    func row(_ id: String) -> Row { if let r = rows[id] { return r }; let r = Row(); r.isOn = self.id == id; r.isOnly = only == id; rows[id] = r; return r }
    @ObservationIgnored weak var name: NameSpot.Spot?
    func on(_ r: String) { if id != r { id = r } }
    /// Between two columns the pointer is on no cell for a moment.
    func off(_ r: String) { guard id == r else { return }; turn += 1; let mine = turn; Task { try? await Task.sleep(for: .milliseconds(50)); if mine == turn, id == r, !isIn.contains(r) { id = nil } } }
    @ObservationIgnored private var turn = 0
    @ObservationIgnored fileprivate var isIn: [String] = []
}
private extension View {
    /// The whole cell, and not only its words, is the row.
    func pointed(_ chats: ChatStore, _ r: ChatLine, _ side: Alignment = .leading) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side).contentShape(.rect).onHover { h in let p = chats.pointed; if h { p.isIn.append(r.id); p.on(r.id) } else { if let i = p.isIn.firstIndex(of: r.id) { p.isIn.remove(at: i) }; p.off(r.id) } }
    }
}
/// Where the name of the chosen chat stands in the window, for the click on it. It lies behind the name and takes nothing itself.
struct NameSpot: NSViewRepresentable {
    let row: PointedRow
    func makeNSView(context: Context) -> Spot { let v = Spot(); row.name = v; return v }
    func updateNSView(_ v: Spot, context: Context) { row.name = v }
    final class Spot: NSView {
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
        func holds(_ p: NSPoint) -> Bool { window != nil && bounds.contains(convert(p, from: nil)) }
    }
}
/// Says that a name can be changed. Its place is always kept, so nothing moves when it comes.
private struct RowPencil: View {
    let row: PointedRow.Row, id: String
    @State private var isUnder = false
    var body: some View {
        let isOn = row.isOn
        Button(say("Chats.rename"), systemImage: Symbols.rename) { Renaming.shared.open = ChatStore.rowKey(id) }.labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(isUnder ? .primary : PanelLook.quiet)
            .frame(width: 22, height: 26).contentShape(.rect).onHover { isUnder = $0 }.opacity(isOn ? 1 : 0).animation(Motion.fade, value: isOn).allowsHitTesting(isOn).help(say("Chats.rename")).accessibilityHidden(true)
    }
}
/// An agent is on it now.
struct LiveDot: View {
    var size: CGFloat = 8
    var body: some View { Circle().fill(Color.green).frame(width: size, height: size).background { Circle().fill(Color.green.opacity(0.22)).frame(width: size + 6, height: size + 6) } }
}
private struct ChatCell: View {
    /// `showsMark`: the column that says how it ended has no room, and what broke or waits for the person must still be seen. `showsProject`: neither has the one with the project, which is a dot then.
    let chats: ChatStore, line: ChatLine, showsMark: Bool, showsProject: Bool
    var body: some View {
        let r = line, n = r.fold.isEmpty ? r.isSub ? 0 : chats.subs(of: r.id) ?? 0 : r.fold.count, isOpen = chats.open.contains(r.id), key = ChatStore.rowKey(r.id), isOnly = chats.pointed.row(r.id).isOnly
        if r.rest > 0 {
            Button(r.title) { chats.showRest(under: r.id) }.buttonStyle(.plain).font(ChartType.small.weight(.medium)).foregroundStyle(Color.accentColor).padding(.leading, 52).frame(height: 30).onAppear { chats.reached(r.id) }
        } else { HStack(spacing: 8) {
            ChatIcon(brands: r.brands, size: r.isSub || r.isInFold ? 14 : 18).frame(width: 18).padding(.leading, r.isSub || r.isInFold ? 26 : 0)
            if showsProject, !r.isSub, let p = r.project { Circle().fill(chats.colour(of: p)).frame(width: 9, height: 9).help(p).accessibilityLabel(p) }
            if Renaming.shared.open == key { NameLabel(name: r.isUntitled ? "" : r.title, key: key, given: r.title, font: .system(size: 13), keep: { await chats.rename(chat: r.id, to: $0) }).padding(.horizontal, 5) }
            else {
                Text(r.part ?? r.title).lineLimit(1).accessibilityLabel(r.title).foregroundStyle(r.isUntitled || r.isSub ? PanelLook.quiet : .primary)
                    .background { if isOnly { NameSpot(row: chats.pointed).padding(.vertical, -6) } }
            }
            if showsMark, r.mark == .bad || r.mark == .asks || r.mark == .live && chats.groups.isEmpty { ResultDot(mark: r.mark).help(r.reason).accessibilityLabel(r.reason) }
            if n > 0 {
                Button { chats.unfold(r.id) } label: { HStack(spacing: 3) { Text(Figures.number(n)).monospacedDigit(); Image(systemName: Symbols.disclosure).font(.system(size: 8, weight: .semibold)).rotationEffect(.degrees(isOpen ? 90 : 0)) }.font(ChartType.axis).foregroundStyle(PanelLook.quiet).padding(.horizontal, 7).frame(height: 18).background(.primary.opacity(0.07), in: .capsule).frame(height: 28).contentShape(.rect) }
                    .buttonStyle(.plain).fixedSize().help(r.fold.isEmpty ? ChatWords.subagents(n) : say("Chats.alike", n)).accessibilityLabel(PanelWords.join([r.fold.isEmpty ? isOpen ? ChatWords.hideSub : ChatWords.showSub : say("Chats.alike", n), r.title])).accessibilityValue(isOpen ? DashWords.shownNow : DashWords.hiddenNow).moves(Motion.quick, value: isOpen)
            }
            // After the marks, so the place it keeps is no hole between a name and its mark.
            if r.fold.isEmpty, !r.isSub, chats.canName(r.id), Renaming.shared.open != key { RowPencil(row: chats.pointed.row(r.id), id: r.id).padding(.leading, -4) }
        }
        .frame(height: 30).help(PanelWords.join([r.title, r.app])).onAppear { chats.reached(r.id) } }
    }
}
private struct ProjectCell: View {
    let chats: ChatStore, line: ChatLine
    var body: some View {
        if line.same.contains(.project) { Color.clear.accessibilityHidden(true) }
        else if let p = line.project { HStack(spacing: 6) { Circle().fill(chats.colour(of: p)).frame(width: 9, height: 9); Text(p).lineLimit(1) }.accessibilityElement(children: .combine) }
        else if !line.isSub { Text(ChatWords.dash).foregroundStyle(PanelLook.quiet).accessibilityLabel(say("Chats.noProject")) }
    }
}
/// Colour only for what waits for the person, broke or is at work. An ordinary ending is plain words, and one that says nothing is quieter still.
private struct ResultCell: View {
    let line: ChatLine
    var body: some View {
        let r = line, isMarked = r.mark == .bad || r.mark == .asks || r.mark == .live
        if r.same.contains(.result) { Color.clear.accessibilityHidden(true) }
        else { HStack(spacing: 6) {
            if isMarked { ResultDot(mark: r.mark).accessibilityHidden(true) }
            if r.mark == .unknown { Text(r.fold.isEmpty && r.rest == 0 ? ChatWords.dash : "").foregroundStyle(PanelLook.quiet).accessibilityLabel(r.result) } else { Text(r.result).lineLimit(1).foregroundStyle(isMarked ? .primary : PanelLook.quiet) }
        }
        .help(r.reason) }
    }
}
private struct ResultDot: View { let mark: ChatLine.Mark; var body: some View { if mark == .live { LiveDot(size: 7) } else { Circle().fill(mark == .bad ? ChartInk.fault : .orange).frame(width: 7, height: 7) } } }
private struct ModelCell: View {
    let line: ChatLine, width: CGFloat
    var body: some View {
        let r = line
        if r.same.contains(.model) { Color.clear.accessibilityHidden(true) }
        else if r.model == ChatWords.notKnown { Text(ChatWords.dash).foregroundStyle(PanelLook.quiet).accessibilityLabel(r.model) }
        else {
            // The strength is there whole or not at all.
            HStack(spacing: 6) { Text(r.short).lineLimit(1); if !r.strength.isEmpty, ChartType.width(r.short, size: 13) + 6 + ChartType.width(r.strength) <= width { Text(r.strength).foregroundStyle(PanelLook.quiet).font(ChartType.small).lineLimit(1) } }.help(PanelWords.join([r.model, r.effort]))
        }
    }
}
private struct PlainCell: View { let s: String; init(_ s: String) { self.s = s }
    var body: some View { Text(s == ChatWords.notKnown ? ChatWords.dash : s).foregroundStyle(s == ChatWords.notKnown ? PanelLook.quiet : .primary).lineLimit(1).accessibilityLabel(s) } }
