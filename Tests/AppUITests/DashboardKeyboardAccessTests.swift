import AppKit
import SwiftUI
import Testing
@testable import AppUI

@MainActor struct DashboardKeyboardAccessTests {
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    private func window() -> NSWindow {
        _ = NSApplication.shared
        let w = KeyWindow(contentRect: .init(x: -9000, y: -9000, width: 940, height: 480),
                          styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.orderFrontRegardless()
        return w
    }

    @Test func escapeOnlyDismissesThePopoverInItsOwnWindow() throws {
        let owner = window(), other = window()
        defer { other.close(); owner.close() }
        let anchor = PopoverEscape.Anchor()
        var open = true
        anchor.isOpen = Binding { open } set: { open = $0 }
        owner.contentView?.addSubview(anchor)
        defer { anchor.stop() }
        func press(_ w: NSWindow, code: UInt16 = 53, flags: NSEvent.ModifierFlags = []) throws -> Bool {
            let text = code == 53 ? "\u{1b}" : "\t"
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: w.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            return anchor.dismiss(for: key)
        }

        #expect(try press(other) == false)
        #expect(try press(owner, code: 48) == false)
        #expect(try press(owner, flags: .command) == false)
        #expect(open)
        #expect(try press(owner))
        #expect(open == false)
        #expect(try press(owner) == false)
    }

    @Test func sidebarSearchKeepsItsNameAndTheExistingTabOrderWhileTyping() throws {
        let w = window()
        defer { w.close() }
        let root = try #require(w.contentView)
        let history = NSSearchField(frame: .init(x: 300, y: 400, width: 200, height: 30))
        history.placeholderString = ChatWords.search
        history.setAccessibilityLabel(ChatWords.search)
        let sidebar = NSSearchField(frame: .init(x: 10, y: 400, width: 200, height: 30))
        let prompt = say("Find.prompt")
        sidebar.placeholderString = prompt
        sidebar.stringValue = "Synthetic query"
        root.addSubview(history)
        root.addSubview(sidebar)
        w.autorecalculatesKeyViewLoop = false
        history.nextKeyView = sidebar
        sidebar.nextKeyView = history
        try #require(w.makeFirstResponder(history))
        let before = try #require(history.currentEditor())
        #expect(w.firstResponder === before)
        #expect(SidebarSearchName.Anchor.label(in: root, prompt: prompt) === sidebar)
        #expect(w.firstResponder === before)
        #expect(history.accessibilityLabel() == ChatWords.search)
        #expect(sidebar.accessibilityLabel() == prompt)
        #expect(sidebar.stringValue == "Synthetic query")
        #expect(history.nextValidKeyView === sidebar)
        #expect(sidebar.previousValidKeyView === history)
        // While typing, the field editor handles Tab and Shift-Tab.
        before.insertTab(nil)
        let sidebarEditor = try #require(sidebar.currentEditor())
        #expect(w.firstResponder === sidebarEditor)
        #expect(history.currentEditor() == nil)
        sidebarEditor.insertBacktab(nil)
        let historyEditor = try #require(history.currentEditor())
        #expect(w.firstResponder === historyEditor)
        #expect(sidebar.currentEditor() == nil)
    }

    @Test func aLateSearchFieldJoinsTheKeyLoopWithoutStealingFocus() throws {
        let w = window()
        defer { w.close() }
        let root = try #require(w.contentView)
        let editor = NSTextField(frame: .init(x: 10, y: 300, width: 200, height: 30))
        root.addSubview(editor)
        w.autorecalculatesKeyViewLoop = false
        w.recalculateKeyViewLoop()
        try #require(w.makeFirstResponder(editor))
        let before = w.firstResponder
        let search = NSSearchField(frame: .init(x: 10, y: 400, width: 200, height: 30))
        let prompt = say("Find.prompt")
        search.placeholderAttributedString = NSAttributedString(string: prompt)
        root.addSubview(search)

        #expect(SidebarSearchName.Anchor.label(in: root, prompt: prompt) === search)
        #expect(w.firstResponder === before)
        #expect(search.previousValidKeyView != nil)
        #expect(search.nextValidKeyView != nil)
    }

    @Test func longHistoryExposesTheNativeTableAndVisibleRowsAtBothEnds() async throws {
        let store = DashPreview.months.store(at: Date(timeIntervalSince1970: 1_798_300_000))
        let w = window()
        defer { w.close() }
        let host = NSHostingView(rootView: ChatTable(store: store, chats: store.chats, width: 940))
        host.sizingOptions = []
        w.contentView = host
        func find(_ v: NSView) -> NSTableView? {
            (v as? NSTableView) ?? v.subviews.lazy.compactMap(find).first
        }
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            if let t = find(host), t.numberOfRows > 100, !t.visibleRect.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let table = try #require(find(host))
        try #require(table.numberOfRows > 100)
        #expect(table.accessibilityLabel() == DashPart.chats.title)
        #expect(table.numberOfRows == store.chats.rows.count + store.chats.groups.count)
        for row in [0, table.numberOfRows - 1] {
            table.scrollRowToVisible(row)
            host.layoutSubtreeIfNeeded()
            #expect(NSLocationInRange(row, table.rows(in: table.visibleRect)))
            let visible = try #require(table.accessibilityVisibleRows())
            #expect(visible.isEmpty == false)
            #expect(visible.count < table.numberOfRows)
            #expect(table.selectedRowIndexes.isEmpty)
        }
    }
}
