import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

@MainActor struct PageFocusAndStripContextTests {
    private func window() -> NSWindow {
        let w = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 740, height: 680),
                         styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.setFrameOrigin(.init(x: -20000, y: -20000))
        w.orderFrontRegardless()
        return w
    }

    /// An edit outside the page can be beside it in the dashboard, or in a separate titled window.
    @Test(arguments: [false, true], [false, true])
    func openingPagePreservesAnEdit(setup: Bool, inAnotherWindow: Bool) async throws {
        _ = NSApplication.shared
        let editing = window(), settings = inAnotherWindow ? window() : editing
        defer { if inAnotherWindow { settings.close() }; editing.close() }
        let editor = NSTextView(frame: .init(x: 0, y: 620, width: 300, height: 40))
        editing.contentView?.addSubview(editor)
        editor.string = "Unfinished edit"
        try #require(editing.makeFirstResponder(editor))
        let selection = NSRange(location: 3, length: 5)
        editor.setSelectedRange(selection)

        var appeared = false
        let page = Group {
            if setup {
                SetupPage("Synthetic heading") { EmptyView() } foot: { FootButton("Continue", isMain: true) {} }
            } else {
                SettingsRoot(model: .preview(), tab: .about)
            }
        }.onAppear { appeared = true }
        let host = NSHostingView(rootView: page)
        host.sizingOptions = []
        host.frame = .init(x: 0, y: 0, width: 720, height: 600)
        settings.contentView?.addSubview(host)
        host.layoutSubtreeIfNeeded()
        for _ in 0..<100 where !appeared { try await Task.sleep(for: .milliseconds(10)) }
        try #require(appeared)
        // Let any responder changes queued by onAppear run before checking the edit.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(editing.firstResponder === editor)
        #expect(editor.selectedRange() == selection)
    }

    @Test func matchingTooltipDoesNotHideAStaleAccessibilityLabel() {
        let button = NSButton(frame: .zero), state = MenuBarState()
        let plain = StripPicture(cells: [StripCell(item: .init(.face))])
        button.toolTip = state.words
        button.setAccessibilityLabel("Earlier reading")
        StatusStrip.describe(button, state, plain)
        #expect(button.accessibilityLabel() == state.words)
        #expect(button.toolTip == state.words)
    }

    @Test func unavailableReadingReplacesZeroInBothDescriptions() {
        let button = NSButton(frame: .zero), model = AppModel.preview()
        model.panel.strip = MenuStrip([.init(.face), .init(.cpu)])
        model.fleet?.macs[0].host?.cpuPercent = 0
        let now = Date()
        StatusStrip.describe(button, model.menuBar(now: now), StripFacts(model, now: now).picture)
        #expect(button.accessibilityLabel()?.contains(PanelWords.percent(0)) == true)
        model.connection = .down("Synthetic failure")
        let state = model.menuBar(now: now), picture = StripFacts(model, now: now).picture
        StatusStrip.describe(button, state, picture)
        let words = PanelWords.join([state.words, picture.spoken])
        #expect(words.contains(PanelWords.unknown))
        #expect(words.contains(PanelWords.percent(0)) == false)
        #expect(button.accessibilityLabel() == words)
        #expect(button.toolTip == words)
    }

    enum AfterRequest: CaseIterable {
        case same, unconfirmed, hiddenAtStart, hiddenAtEnd, otherWindow, otherTab, otherDashboardPage, otherSetupStep, cleared, newerAction
    }

    /// Use the injected read path so the reply can arrive after navigation, without opening a socket or speaking.
    @Test(arguments: AfterRequest.allCases)
    func failureSpeechStaysWithTheCurrentAction(_ change: AfterRequest) async {
        let store = SettingsStore(model: AppModel(socket: ""))
        let first = NSObject(), second = NSObject()
        let origin = SettingsStore.AnnouncementPage(window: ObjectIdentifier(first), title: "Settings", tab: "general")
        var page: SettingsStore.AnnouncementPage? = change == .hiddenAtStart ? nil : origin
        var spoken: [String] = []
        store.announcementPage = { _ in page }
        store.announce = { spoken.append($0) }
        if change == .otherSetupStep { store.window = SetupWindow(.ask, group: "macs") }
        let detail = "Synthetic private Mac name", fix = "Synthetic folder name"
        store.readAnswer = { [weak store] _, args in
            if args["later"] == true { return Answer(req: "later") }
            switch change {
            case .same, .unconfirmed: break
            case .hiddenAtStart: page = origin
            case .hiddenAtEnd: page = nil
            case .otherWindow: page = .init(window: ObjectIdentifier(second), title: origin.title, tab: origin.tab)
            case .otherTab: page = .init(window: origin.window, title: origin.title, tab: "about")
            case .otherDashboardPage: page = .init(window: origin.window, title: "Other page", tab: origin.tab)
            case .otherSetupStep: store?.window = SetupWindow(.ask, group: "history")
            case .cleared: store?.clear("first")
            case .newerAction: _ = await store?.run("later", "config", ["later": true], reloads: false)
            }
            throw Failure(change == .unconfirmed ? .unconfirmed : .failed, detail, fix: fix)
        }

        let result = await store.run("first", "config", reloads: false)
        #expect(result == nil)
        #expect(store.running.isEmpty)
        #expect(store.problems["first"]?.fix == fix)
        #expect(store.problems["first"]?.message == (change == .unconfirmed ? SettingsWords.unconfirmed("config") : detail))
        switch change {
        case .same: #expect(spoken == [SettingsWords.notDone])
        case .unconfirmed: #expect(spoken == [SettingsWords.unconfirmed("config")])
        default: #expect(spoken.isEmpty)
        }
    }
}
