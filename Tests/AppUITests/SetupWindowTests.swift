import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// The set-up in a real window: what fits, what Return does, and what a Mac is called.
@Suite(.serialized) @MainActor struct SetupWindowTests {
    private func window(_ v: some View, _ size: CGSize = AppRoots.setupSize) async throws -> NSWindow {
        let h = NSHostingController(rootView: v); h.sizingOptions = []
        let w = NSWindow(contentViewController: h); w.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]; w.isReleasedWhenClosed = false
        w.setContentSize(size); w.setFrameOrigin(.init(x: -20000, y: -20000)); w.orderFrontRegardless(); try await Task.sleep(for: .milliseconds(700))
        w.contentView!.layoutSubtreeIfNeeded(); return w
    }
    private func scrollers(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrollers) }
    private func root(_ page: SetupGuide.Page, _ p: SettingsPreview, isAgain: Bool = false, others: InstallGuide? = nil) -> (SetupRoot, SetupGuide) {
        var p = p, d = SetupDraft(); d.keeps = true
        // The most there is to say: chats on three Macs.
        p.report?.chats = ["pro": ChatsFound(count: 4812, oldest: .distantPast), "mini": ChatsFound(count: 96, oldest: .distantPast), "air": ChatsFound(count: 7, oldest: .distantPast)]; p.config?.peers = isAgain ? [SettingsPreview.mini, SettingsPreview.air] : []
        let s = SettingsStore(model: .preview(.calm), preview: p), g = SetupGuide(page: page, draft: d, others: others, known: isAgain ? [] : s.newMacs ?? [], isAgain: isAgain)
        return (SetupRoot(store: s, guide: g), g)
    }

    /// The usual window has room for every question. In the smallest one too, the picture makes room before the words scroll.
    @Test(arguments: [AppRoots.setupSize, AppRoots.setupLeast]) func everyQuestionShowsWholeWithoutScrolling(_ size: CGSize) async throws {
        for (page, isAgain) in [(.ask(.macs), false), (.ask(.history), false), (.ask(.access), false), (.last, false), (.ask(.macs), true), (.ask(.history), true)] as [(SetupGuide.Page, Bool)] {
            let w = try await window(root(page, isAgain ? .agentChose : .first, isAgain: isAgain).0, size); defer { w.close() }
            let s = try #require(scrollers(w.contentView!).max { $0.frame.height < $1.frame.height }), d = try #require(s.documentView)
            let room = s.contentView.bounds.height - s.contentInsets.top - s.contentInsets.bottom
            #expect(d.frame.height <= room + 0.5, "\(page) \(size): \(d.frame.height) in \(room)"); #expect(w.frame.size == size, "\(page): the window keeps its size")
        }
    }
    private func pressReturn(_ w: NSWindow) async throws {
        let e = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(w.performKeyEquivalent(with: e)); try await Task.sleep(for: .milliseconds(300))
    }
    @Test func returnInstallsAndGoesOn() async throws {
        var installs = 0; let first = try await window(Welcome(need: .install, start: { installs += 1; return InstallRun.made(up: []) })); defer { first.close() }
        try await pressReturn(first); #expect(installs == 1)
        let (start, g) = root(.ask(.history), .first), w = try await window(start); defer { w.close() }
        try await pressReturn(w); #expect(g.page == .side(.drive) && g.draft.place == "/Volumes/Shuttle/AgentHelper")      // this Mac has no room, so the SSD. macOS is about to ask, and that is said first
        var asked: [String] = []; let (macs, other) = root(.ask(.macs), .first, others: InstallGuide(start: { asked.append($0.id); return InstallRun.made(up: []) })), m = try await window(macs); defer { m.close() }
        try await pressReturn(m); #expect(asked == ["mini", "air"] && other.page == .ask(.history))
    }
    /// Dragged to Applications and installed there by an agent: no other copy opens, so the first window goes on by itself. Not before the helper replies, unless only the person's switch is missing.
    @Test func whatAnAgentInstalledInPlaceIsNoticed() async {
        for (need, answers, held, done) in [(InstallNeed.none, true, false, true), (.none, false, true, true), (.none, false, false, false), (.install, true, true, false), (.repair, true, true, false)] {
            #expect(await InstalledCopy.isPutRight(need, answers: { answers }, isHeld: { held }) == done, "\(need) \(answers) \(held)")
        }
    }
    @Test func aMacIsCalledWhatItIsNotByItsAddresses() {
        #expect(MacLook.line(SettingsPreview.mini) == "Mac mini"); #expect(MacLook.line(SettingsPreview.air) == "Found on your network")
        #expect(MacLook.line(PeerSpec(id: "x", title: "X", hosts: ["x.local"], modelCode: "Mac999,1")) == "Found on your network"); #expect(MacLook.line(PeerSpec(id: "studio", title: "studio", hosts: ["studio"])) == "Added by its SSH name")
        var far = MacSnapshot(id: "air", title: "Air"); far.modelCode = "Mac16,12"; #expect(MacLook.line(SettingsPreview.air, far) == "MacBook Air")      // its own reading comes first
        #expect(MacLook.addresses(SettingsPreview.mini) == "Tried in this order: mini.local, mini"); #expect(MacPicture.picture(SettingsPreview.mini.modelCode) != nil)
    }
    /// Quotation marks belong to a sentence of ours, not to a name that stands by itself.
    @Test func aMacsOwnRowHasNoQuotationMarks() {
        #expect(SettingsWords.mac("mini") == "mini"); #expect(SettingsWords.foundOn("Pro", ChatsFound(count: 1, oldest: nil)) == "Pro: 1 chat"); #expect(SettingsWords.installOn([SettingsPreview.mini]) == "Install on “mini”")
        let rows = PermissionRow.rows(me: nil, isDown: false, login: .on, alerts: .on, roots: [], peers: [SettingsPreview.mini, SettingsPreview.air]); #expect(rows.filter { $0.group == .macs }.map(\.title) == ["mini", "Air"])
    }
    /// The first window and the set-up after it look like one.
    @Test func bothWindowsAreAsLarge() { let w = AppRoots.setupSize; #expect(AppRoots.welcomeSize == w && AppRoots.setupLeast.width < w.width && AppRoots.setupLeast.height < w.height) }
}
