import AppKit
import SwiftUI
import AppUI

/// Hidden `--measure settings`: opens Settings each way a person can, from each state it can be in, in the app's own windows with made-up data.
/// Clicks and keys go through the app's own event queue, so the person's pointer and keys are not used. The windows are really shown, for about a minute.
@MainActor enum WindowClicks {
    static func start() { Task { await run() } }

    private static let model = AppModel.preview(), windows = Windows(model: model)
    private static var panel: KeyPanel!, store: PanelStore!
    private static var failed = 0

    private enum Way: String, CaseIterable { case sidebar, spoken, panel, keys }
    private enum Was: String, CaseIterable { case closed, open, minimised, behind, display, space }

    private static func run() async {
        // `--measure settings gear`: only the ways and states that are named.
        let only = arguments.drop { $0 != "settings" }.dropFirst(), ways = Way.allCases.filter { w in !Way.allCases.contains { only.contains($0.rawValue) } || only.contains(w.rawValue) }, states = Was.allCases.filter { x in !Was.allCases.contains { only.contains($0.rawValue) } || only.contains(x.rawValue) }
        NSApp.mainMenu = MainMenu.make(target: Asked.shared, settings: #selector(Asked.settings), dashboard: #selector(Asked.dashboard), about: #selector(Asked.dashboard), view: ViewMenu(model, isFront: { windows.isMainFront }, isOpen: { windows.main?.isVisible == true }) { windows.showDashboard() })
        SettingsLinker.opener = { windows.showSettings(tab: $0, inWindow: true) }
        store = PanelStore(model: model, links: PanelLinks(openDashboard: {}, openSettings: { tab in panel.orderOut(nil); windows.showSettings(tab: tab) }, quit: {}, close: {}))
        panel = KeyPanel(contentRect: .init(x: 0, y: 0, width: PanelStore.width, height: 600), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: PanelRoot(store: store)); panel.contentView = host; store.willOpen(); panel.isReleasedWhenClosed = false; panel.setContentSize(host.fittingSize)
        panel.level = .popUpMenu; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // `--measure settings away`: another app stays in front all the time, so that nothing here may count on being the active app.
        isAway = arguments.contains("away"); if isAway { await leave() }
        windows.showDashboard(); await rest(900)
        if only.contains("rows") { await rows(); print(failed == 0 ? "all opened" : "\(failed) did not work"); exit(failed == 0 ? 0 : 1) }
        for s in states where s != .space { for w in ways { await one(w, s) } }
        if states.contains(.space) {
            settings?.close(); front(); await rest(300); windows.showSettings(tab: ""); await rest(500)
            dash?.toggleFullScreen(nil); await rest(2500)
            for w in ways { await one(w, .space) }
            settings?.close(); dash?.toggleFullScreen(nil); await rest(2500)
        }
        // The Dock icon must not hide Settings under the main window.
        windows.showSettings(tab: ""); await rest(400); windows.reopen(); await rest(400); say("Dock icon, Settings open", settings.map(isInFront) == true)
        // The set-up opens from the sidebar as often as somebody likes, and changes nothing.
        for n in 1...2 { front(); await rest(300); await press(row(fromEnd: 1), in: dash)
            // It is the largest view of the app, so on a busy Mac it is waited for, and the time is said.
            let from = Date(); func setUp() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0 !== dash && $0 !== settings && $0 !== panel && $0.styleMask.contains(.titled) } }
            while setUp().map(isInFront) != true, Date().timeIntervalSince(from) < 4 { await rest(50) }
            let w = setUp(), isThere = w.map(isInFront) == true
            say("Set-up, time \(n)", isThere, isThere ? "after \(Int(Date().timeIntervalSince(from) * 1000)) ms" : "active \(NSApp.isActive) " + NSApp.orderedWindows.filter(\.isVisible).map { "\($0.title) \($0.frame.size) key \($0.isKeyWindow)" }.joined(separator: "; ")); w?.close(); await rest(300) }
        print(failed == 0 ? "all opened" : "\(failed) did not work"); exit(failed == 0 ? 0 : 1)
    }

    /// `--measure settings rows`: every tab of Settings, every row of the sidebar, and every link that the panel, a notification, the set-up or `MacAgentHelper` may follow. Each has to show something of its own.
    private static func rows() async {
        windows.showSettings(tab: "general"); await rest(500); var tabs: Set<String> = []
        for (n, i) in (settings?.toolbar?.items ?? []).enumerated() {
            if let a = i.action { NSApp.sendAction(a, to: i.target, from: i) }; await rest(400); let title = settings?.title ?? ""
            say("Settings tab \(n + 1): \(title)", title == i.label && settings?.toolbar?.selectedItemIdentifier == i.itemIdentifier && tabs.insert(title).inserted)
        }
        say("Settings tabs", tabs.count == AppRoots.settingsTabs.count, "\(tabs.count) of \(AppRoots.settingsTabs.count)")
        for link in AppRoots.links {
            settings?.close(); front(); await rest(200); SettingsLinker.opener?(link); await rest(500)
            let isTab = AppRoots.settingsTabs.contains(link), w = isTab ? settings : dash
            say("link \(link): \(w?.title ?? "")", w.map(isInFront) == true && (isTab || settings == nil), isTab ? "in Settings" : "in the main window")
        }
        // The sidebar. The window is made the active app's first: before that macOS takes a click on a list only as a wish to come forward.
        for (name, w) in [("sidebar", { dash })] as [(String, () -> NSWindow?)] {
            settings?.close(); front(); await rest(500)
            var seen: Set<String> = []
            for i in 0..<(w().flatMap(table)?.numberOfRows ?? 0) {
                guard let t = w().flatMap(table), t.rect(ofRow: i).height > 24 else { continue }      // the name of a group
                let opened = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init)); await press(row(i, in: w()), in: w()); await rest(600)
                let new = NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) && !opened.contains(ObjectIdentifier($0)) }, title = (new ?? w())?.title ?? ""
                say("\(name) row \(i + 1): \(title)\(new == nil ? "" : " (a window of its own)")", !title.isEmpty && seen.insert(title).inserted, "chosen row \((w().flatMap(table)?.selectedRow ?? -2) + 1), key \(w()?.isKeyWindow == true), active \(NSApp.isActive)"); if let new { new.close(); front(); await rest(300) }
            }
            if seen.isEmpty { say(name, false, "no rows") }
        }
    }
    private static func one(_ way: Way, _ was: Was) async {
        if isAway { await leave() }; front()
        switch was {
        case .closed: settings?.close()
        case .open: windows.showSettings(tab: ""); await rest(400); dash?.makeKey()
        case .minimised: windows.showSettings(tab: ""); await rest(400); settings?.miniaturize(nil); await rest(900); front()
        case .behind: windows.showSettings(tab: ""); await rest(400); if let d = dash, let s = settings { s.setFrameOrigin(.init(x: d.frame.midX - s.frame.width / 2, y: d.frame.midY - s.frame.height / 2)) }; front()
        case .display:
            guard let d = dash, let other = NSScreen.screens.first(where: { $0 !== d.screen }) else { return print("--   \(way) \(was): one display") }
            windows.showSettings(tab: ""); await rest(400); if let s = settings { s.setFrameOrigin(.init(x: other.visibleFrame.midX - s.frame.width / 2, y: other.visibleFrame.midY - s.frame.height / 2)) }; front()
        case .space: break      // the main window has a Space of its own, and Settings stands on the desktop's
        }
        await rest(400)
        let asker: NSWindow? = way == .panel ? panel : dash, on = way == .panel ? NSScreen.screens.first { $0 === dash?.screen } : dash?.screen
        switch way {
        case .sidebar: await press(row(fromEnd: 2), in: dash)
        case .spoken: await leave(); SettingsLinker.opener?("general")      // what VoiceOver's press comes down to: no click, and another app in front
        case .panel: if let f = on?.visibleFrame { panel.setFrameTopLeftPoint(.init(x: f.maxX - panel.frame.width - 20, y: f.maxY)) }; await leave(); panel.orderFrontRegardless(); panel.makeKey(); await rest(300); await press(AppRoots.settingsButton(store).map { NSPoint(x: $0.midX, y: panel.frame.height - $0.midY) }, in: panel); panel.orderOut(nil)
        case .keys: for t in [NSEvent.EventType.keyDown, .keyUp] { if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: asker?.windowNumber ?? 0, context: nil, characters: ",", charactersIgnoringModifiers: ",", isARepeat: false, keyCode: 43) { NSApp.postEvent(e, atStart: false) } }
        }
        await rest(was == .minimised || was == .space ? 1200 : 600)
        guard let s = settings else { return say("\(way) \(was)", false, "no window") }
        let ok = [("seen", s.isVisible && !s.isMiniaturized), ("this Space", s.isOnActiveSpace), ("this display", s.screen?.frame == on?.frame), ("in front", isInFront(s))]
        say("\(way) \(was)", ok.allSatisfy(\.1), (ok.filter { !$0.1 }.map { "not " + $0.0 } + [way == .spoken || way == .panel ? (left ? "from another app" : "(still in this app)") : "", NSApp.isActive ? "" : "(another app is still active)"]).filter { !$0.isEmpty }.joined(separator: ", "))
        if !ok.allSatisfy(\.1) { print("     Settings \(s.frame) on \(s.screen?.localizedName ?? "no display"), main window \(dash?.frame ?? .zero), in front: \(NSApp.orderedWindows.filter(\.isVisible).prefix(3).map(\.title))"); await rest(2500); print("     later: \(s.frame) on \(s.screen?.localizedName ?? "no display"), in front \(isInFront(s)), key \(s.isKeyWindow)") }
        if was == .space, way != Way.allCases.last { s.close(); front(); await rest(500) }
    }

    // MARK: Parts
    private static var dash: NSWindow? { windows.main }
    private static var settings: NSWindow? { windows.preferences }
    private static func front() { windows.showDashboard() }
    private static func rest(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    private static func isInFront(_ w: NSWindow) -> Bool { NSApp.orderedWindows.first { $0.isVisible && $0 !== panel } === w }
    private static func say(_ name: String, _ ok: Bool, _ more: String = "") { if !ok { failed += 1 }; print(ok ? "ok  " : "NOT ", name, more); fflush(stdout) }
    /// Somebody works in another app, as they mostly do when they press the menu bar icon.
    private static func leave() async {
        let finder = "com.apple.finder"; NSApp.yieldActivation(toApplicationWithBundleIdentifier: finder); NSRunningApplication.runningApplications(withBundleIdentifier: finder).first?.activate(from: .current); await rest(500)
        if NSApp.isActive { NSApp.deactivate(); await rest(200) }; left = !NSApp.isActive
    }
    private static var left = false, isAway = false
    private static func press(_ at: NSPoint?, in w: NSWindow?) async {
        guard let w, let at else { return print("     the button was not found") }
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { if let e = NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }; await rest(40) }
    }
    private static func table(_ w: NSWindow) -> NSTableView? {
        // The sidebar's is the one furthest to the left: a page may have a table of its own.
        func inside(_ v: NSView) -> [NSTableView] { (v as? NSTableView).map { [$0] } ?? v.subviews.flatMap(inside) }
        return w.contentView.map(inside)?.min { $0.convert(NSPoint.zero, to: nil).x < $1.convert(NSPoint.zero, to: nil).x }
    }
    private static func row(_ i: Int, in w: NSWindow?) -> NSPoint? {
        guard let t = w.flatMap(table), t.numberOfRows > i, i >= 0 else { return nil }
        let f = t.rect(ofRow: i); return t.convert(NSPoint(x: f.minX + 60, y: f.midY), to: nil)
    }
    /// Settings and the set-up are the last two rows of the sidebar.
    private static func row(fromEnd n: Int) -> NSPoint? { row((dash.flatMap(table)?.numberOfRows ?? 0) - n, in: dash) }
    private final class Asked: NSObject { @MainActor static let shared = Asked(); @objc @MainActor func settings() { windows.showSettings(tab: "") }; @objc @MainActor func dashboard() { windows.showDashboard() } }
}
