import AppKit
import Darwin
import Foundation
import SwiftUI
import Testing
@testable import AppUI
@testable import HelperCore

/// Verifies the History grouped table avoids AppKit's reentrant NSTableView delegate warning while preserving day grouping, selection, sorting, keyboard control and table identity.
@MainActor @Suite(.serialized) struct HistoryTableDelegateTests {
    private let now = Date(timeIntervalSince1970: 1_798_300_000)

    private func findTable(_ v: NSView) -> NSTableView? {
        (v as? NSTableView) ?? v.subviews.lazy.compactMap(findTable).first
    }

    private final class KeyWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
    }

    private func hosted(_ store: DashStore, size: CGSize = .init(width: 1180, height: 760), appearance: NSAppearance.Name = .aqua) -> (NSWindow, NSHostingView<AnyView>) {
        _ = NSApplication.shared
        let w = KeyWindow(contentRect: .init(origin: .init(x: -9000, y: -9000), size: size), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: AnyView(ChatsPage(store: store).frame(width: size.width, height: size.height, alignment: .topLeading)))
        host.sizingOptions = []
        w.contentView = host
        w.orderFrontRegardless()
        w.setContentSize(size)
        w.makeKey()
        return (w, host)
    }

    private func soon(_ host: NSView, _ predicate: () -> Bool) async throws -> Bool {
        for _ in 0..<150 {
            host.layoutSubtreeIfNeeded()
            if predicate() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return predicate()
    }

    private func sendKey(_ w: NSWindow, code: UInt16, text: String, flags: NSEvent.ModifierFlags = []) async throws {
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            let e = try #require(NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            w.sendEvent(e)
        }
        try await Task.sleep(for: .milliseconds(60))
    }

    /// Captures process stderr across an async block without risking a full pipe buffer.
    private func captureStderr(_ body: () async throws -> Void) async rethrows -> String {
        fflush(stderr)
        let saved = dup(STDERR_FILENO)
        var fds: [Int32] = [0, 0]
        guard saved >= 0, pipe(&fds) == 0 else {
            if saved >= 0 { close(saved) }
            try await body()
            return ""
        }
        let readFD = fds[0], writeFD = fds[1]
        dup2(writeFD, STDERR_FILENO)
        close(writeFD)

        let reader = Task.detached(priority: .utility) { () -> String in
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = read(readFD, &buf, buf.count)
                if n > 0 { data.append(contentsOf: buf[0..<n]) } else { break }
            }
            close(readFD)
            return String(decoding: data, as: UTF8.self)
        }

        do {
            try await body()
        } catch {
            fflush(stderr)
            dup2(saved, STDERR_FILENO)
            close(saved)
            _ = await reader.value
            throw error
        }
        fflush(stderr)
        dup2(saved, STDERR_FILENO)
        close(saved)
        return await reader.value
    }

    @Test func groupedEntriesPreserveDayHeadersAndFlattenWhenUnsorted() {
        let s = DashPreview.agents.store(at: now), c = s.chats
        #expect(c.groups.count >= 2)
        let grouped = ChatTableEntry.build(rows: c.rows, groups: c.groups)
        #expect(grouped.count == c.groups.count + c.rows.count)
        let headers = grouped.compactMap { entry -> ChatTableEntry.DayHeader? in
            if case .day(let h) = entry { return h }
            return nil
        }
        #expect(headers.map(\.id) == c.groups.map(\.id))
        #expect(headers.map(\.title) == c.groups.map(\.title))

        c.sort = [KeyPathComparator(\ChatLine.count, order: .reverse)]
        #expect(c.groups.isEmpty)
        let flat = ChatTableEntry.build(rows: c.rows, groups: c.groups)
        #expect(flat.count == c.rows.count)
        #expect(flat.allSatisfy { if case .chat = $0 { return true }; return false })
    }

    @Test func sortDescriptorsRoundTripEveryColumn() {
        for col in ChatTableColumn.allCases {
            for asc in [true, false] {
                let input = [NSSortDescriptor(key: col.rawValue, ascending: asc)]
                let comparator = ChatTableColumn.comparator(from: input)
                let back = ChatTableColumn.sortDescriptors(from: comparator)
                #expect(back.first?.key == col.rawValue && back.first?.ascending == asc, "\(col.rawValue) asc=\(asc)")
            }
        }
        let fallback = ChatTableColumn.comparator(from: [])
        #expect(fallback == [KeyPathComparator(\ChatLine.date, order: .reverse)])
    }

    @Test func groupedHistoryTableUsesPlainTableViewAndSkipsHeadersOnSelection() async throws {
        let s = DashPreview.runFlow.store(at: now), c = s.chats
        #expect(c.groups.count >= 2)
        let (w, host) = hosted(s)
        defer { w.close() }

        #expect(try await soon(host) { findTable(host)?.numberOfRows == c.groups.count + c.rows.count })
        let t = try #require(findTable(host))
        #expect(!(t is NSOutlineView), "grouped table must not use SwiftUI's NSOutlineView path")
        #expect(t.effectiveStyle == .inset)
        #expect(t.rowView(atRow: 0, makeIfNecessary: false)?.isGroupRowStyle == true)

        // Day headers must never be selectable, including via Select All.
        let delegate = try #require(t.delegate)
        #expect(delegate.tableView?(t, shouldSelectRow: 0) == false)
        let all = IndexSet(integersIn: 0..<t.numberOfRows)
        let allowed = try #require(delegate.tableView?(t, selectionIndexesForProposedSelection: all))
        #expect(allowed.count == c.rows.count && !allowed.contains(0))
    }

    @Test func groupedTableKeyboardAndSortControlPreserveTableIdentity() async throws {
        let s = DashPreview.agents.store(at: now), c = s.chats
        let (w, host) = hosted(s)
        defer { w.close(); Renaming.shared.open = nil }

        #expect(try await soon(host) { c.canSort && (findTable(host)?.numberOfRows ?? 0) == c.groups.count + c.rows.count })
        let t = try #require(findTable(host))
        let target = try #require(c.rows.first { $0.fold.isEmpty && !$0.isSub && c.canName($0.id) })
        w.makeFirstResponder(t)
        c.choose([target.id])
        #expect(try await soon(host) { t.selectedRowIndexes.count == 1 })

        // Return starts inline rename for the chosen chat.
        try await sendKey(w, code: 36, text: "\r")
        #expect(try await soon(host) { Renaming.shared.open == ChatStore.rowKey(target.id) })
        Renaming.shared.open = nil

        // Escape clears the selection.
        w.makeFirstResponder(t)
        try await sendKey(w, code: 53, text: "\u{1B}")
        #expect(try await soon(host) { s.place.runs.isEmpty && t.selectedRowIndexes.isEmpty })

        // Column sorting switches between flat and day-grouped on the same NSTableView instance.
        t.sortDescriptors = [NSSortDescriptor(key: ChatTableColumn.tokens.rawValue, ascending: false)]
        #expect(try await soon(host) { c.groups.isEmpty && t.numberOfRows == c.rows.count })
        #expect(findTable(host) === t)

        t.sortDescriptors = [NSSortDescriptor(key: ChatTableColumn.when.rawValue, ascending: false)]
        #expect(try await soon(host) { !c.groups.isEmpty && t.numberOfRows == c.groups.count + c.rows.count })
        #expect(findTable(host) === t)
    }

    @Test func groupedTableEmitsNoReentrantDelegateWarningInLightAndDark() async throws {
        let output = try await captureStderr {
            for preview in [DashPreview.runFlow, .runWide, .narrowed, .agents] {
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    let s = preview.store(at: now), c = s.chats
                    let (w, host) = hosted(s, size: .init(width: 1180, height: 760), appearance: appearance)
                    defer { w.close() }
                    #expect(try await soon(host) { findTable(host)?.numberOfRows == c.groups.count + c.rows.count })
                    // Exercise resizing and flat <-> grouped transitions under both appearances.
                    w.setContentSize(.init(width: 900, height: 600))
                    try await Task.sleep(for: .milliseconds(80))
                    host.layoutSubtreeIfNeeded()
                    if let t = findTable(host) {
                        t.sortDescriptors = [NSSortDescriptor(key: ChatTableColumn.tokens.rawValue, ascending: false)]
                        try await Task.sleep(for: .milliseconds(60))
                        host.layoutSubtreeIfNeeded()
                        t.sortDescriptors = [NSSortDescriptor(key: ChatTableColumn.when.rawValue, ascending: false)]
                        try await Task.sleep(for: .milliseconds(60))
                        host.layoutSubtreeIfNeeded()
                    }
                }
            }
        }
        #expect(!output.contains("reentrant operation in its NSTableView delegate"), "Unexpected AppKit delegate warning:\n\(output)")
    }
}
