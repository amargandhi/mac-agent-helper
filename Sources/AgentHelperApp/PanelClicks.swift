import AppKit
import SwiftUI
import AppUI

/// `--render <folder> --clicks`: presses in the real panel with made-up data, sent through the app's own event queue to a window away from the screen. The person's pointer and keys are not used.
@MainActor enum PanelClicks {
    static func run() async throws {
        var failed = 0
        func say(_ name: String, _ ok: Bool, _ more: String = "") { if !ok { failed += 1 }; print(ok ? "ok  " : "NOT ", name, more) }
        for (name, group) in [("by-account", false), ("busy", true)] {
            guard let s = AppRoots.panels.first(where: { $0.name == name })?.store else { continue }
            let host = PanelHost(rootView: PanelRoot(store: s)), size = host.intrinsicContentSize
            let w = KeyPanel(contentRect: .init(x: -20000, y: -20000, width: s.width, height: size.height.rounded(.up)), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.acceptsMouseMovedEvents = true; w.contentView = host; s.settle(); w.orderFrontRegardless(); w.makeKey(); try await Task.sleep(for: .milliseconds(500))
            func click(_ p: CGPoint, _ n: Int = 1, right: Bool = false) {
                let at = NSPoint(x: p.x, y: host.bounds.height - p.y)
                for t in right ? [NSEvent.EventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] { if let e = NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1) { NSApp.postEvent(e, atStart: false) } }
            }
            func wait(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
            let names = AppRoots.names(s)
            say("\(name): the names are found", names.count > 2, "\(names.count)")
            guard let one = names.first(where: { group ? $0.id.contains("mac(") : $0.id.contains("account(") }) else { continue }
            let middle = CGPoint(x: one.at.midX, y: one.at.midY), was = AppRoots.opened(s)
            let apart = Int(NSEvent.doubleClickInterval * 1000) + 200      // two clicks of their own, and not the halves of one
            click(middle); try await wait(apart); say("\(name): one click opens", AppRoots.opened(s) != was && AppRoots.renaming == nil, AppRoots.opened(s))
            click(middle); try await wait(apart); say("\(name): one more closes", AppRoots.opened(s) == was)
            click(middle, 1); try await wait(120); let half = AppRoots.opened(s); click(middle, 2); try await wait(400)
            say("\(name): a double-click opens the field", AppRoots.renaming == one.id, AppRoots.renaming ?? "-"); say("\(name): and leaves the rest as it was", half != was && AppRoots.opened(s) == was, "\(half) > \(AppRoots.opened(s))")
            say("\(name): the field has the keys", w.firstResponder is NSTextView); AppRoots.stopRenaming(); try await wait(300)
            click(CGPoint(x: one.at.maxX + 60, y: middle.y)); try await wait(500); say("\(name): beside the name opens as well", AppRoots.opened(s) != was); w.close(); try await wait(100)
        }
        try await speed(say); try await menus(say); try await links(say); try await gear(say); try await project(say)
        print(failed == 0 ? "all pressed" : "\(failed) did not work"); if failed > 0 { exit(1) }
    }

    /// One click on a Mac's name, twenty times: how long until the row answers. A press that was lost would show as one that never does.
    private static func speed(_ say: (String, Bool, String) -> Void) async throws {
        guard let s = AppRoots.panels.first(where: { $0.name == "busy" })?.store else { return }
        let w = try await open(s); defer { w.close() }
        guard let one = AppRoots.names(s).first(where: { $0.id.contains("mac(") }) else { return say("a Mac's name is there", false, "") }
        var took: [Double] = [], lost = 0
        for _ in 0..<20 {
            let was = AppRoots.opened(s), from = CACurrentMediaTime(); click(w, one.at)
            while AppRoots.opened(s) == was, CACurrentMediaTime() - from < 1.5 { try await Task.sleep(for: .milliseconds(4)) }
            if AppRoots.opened(s) == was { lost += 1 } else { took.append((CACurrentMediaTime() - from) * 1000) }
            try await Task.sleep(for: .milliseconds(Int(NSEvent.doubleClickInterval * 1000) + 200))
        }
        let sorted = took.sorted(); say("twenty clicks on a Mac's name all answer", lost == 0, "lost \(lost), middle \(sorted.isEmpty ? 0 : Int(sorted[sorted.count / 2])) ms, longest \(Int(sorted.last ?? 0)) ms, key \(w.isKeyWindow)")
    }
    private static func click(_ w: NSWindow, _ at: CGRect, right: Bool = false) {
        let p = NSPoint(x: at.midX, y: w.contentView!.bounds.height - at.midY)
        for t in right ? [NSEvent.EventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] { if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) } }
    }
    private static func open(_ s: PanelStore, at: NSPoint = .init(x: -20000, y: -20000)) async throws -> NSWindow {
        let host = PanelHost(rootView: PanelRoot(store: s)), w = KeyPanel(contentRect: .init(origin: at, size: .init(width: s.width, height: host.intrinsicContentSize.height.rounded(.up))), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentView = host; s.host = host; s.settle(); w.orderFrontRegardless(); w.makeKey(); try await Task.sleep(for: .milliseconds(500)); return w
    }
    /// What an item that can be picked must have: something it does, or a submenu with something in it.
    private static func dead(_ m: NSMenu, _ path: String = "") -> [String] {
        m.items.flatMap { i -> [String] in
            guard i.isEnabled, !i.isSeparatorItem, !i.isSectionHeader else { return [] }
            if let sub = i.submenu { return sub.items.isEmpty ? [path + i.title] : dead(sub, path + i.title + " > ") }
            return i.title.isEmpty || i.action == nil || i.target?.responds(to: i.action!) != true ? [path + i.title] : []
        }
    }
    /// Each button that opens a menu is pressed, and the menu that really comes up is read and closed again.
    private static func menus(_ say: (String, Bool, String) -> Void) async throws {
        var seen: [NSMenu] = []
        let o = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
            guard let m = n.object as? NSMenu else { return }
            MainActor.assumeIsolated { seen.append(m); RunLoop.main.perform(inModes: [.eventTracking, .common]) { MainActor.assumeIsolated { m.cancelTrackingWithoutAnimation() } } }
        }
        defer { NotificationCenter.default.removeObserver(o) }
        for (panel, buttons) in [("extras", ["dots", "eye", "shield"]), ("graph-tokens", ["graph", "used"]), ("by-account", ["used"]), ("one-mac", ["used"]), ("mac-open", ["mac dots"]), ("open-account", ["account dots"])] {
            guard let s = AppRoots.panels.first(where: { $0.name == panel })?.store else { say("\(panel) is there", false, ""); continue }
            let w = try await open(s)
            for b in buttons {
                guard let at = AppRoots.buttons(s)[b] else { say("\(panel): \(b) is there", false, ""); continue }
                seen = []; click(w, at); try await Task.sleep(for: .milliseconds(500))
                let bad = seen.first.map { dead($0) } ?? []
                say("\(panel): \(b) opens its menu and every item does something", seen.first.map { $0.items.count(where: { $0.isEnabled && !$0.isSeparatorItem }) > 0 } == true && bad.isEmpty && at.width >= 28 && at.height >= 28, "\(seen.first?.items.count ?? 0) items, \(Int(at.width)) by \(Int(at.height)) \(bad.joined(separator: ", "))")
            }
            if panel == "open-account", let one = AppRoots.names(s).first { seen = []; click(w, one.at, right: true); try await Task.sleep(for: .milliseconds(500)); say("a right click on an account opens its menu", seen.first.map { dead($0).isEmpty && !$0.items.isEmpty } == true, "\(seen.first?.items.count ?? 0) items") }
            w.close()
        }
    }
    /// The two lines that lead out of the panel. The Mac with the lost sign-in is away, so its page comes. With made-up data nothing else opens, so what is seen here is that the press lands and which one it was.
    private static func links(_ say: (String, Bool, String) -> Void) async throws {
        for (panel, spot) in [("trouble", "sign in"), ("by-account", "in app"), ("busy", "in app")] {
            guard let s = AppRoots.panels.first(where: { $0.name == panel })?.store else { say("\(panel) is there", false, ""); continue }
            let w = try await open(s), was = AppRoots.opened(s); defer { w.close() }
            guard let at = AppRoots.buttons(s)[spot] else { say("\(panel): \(spot) is there", false, ""); continue }
            click(w, at); try await Task.sleep(for: .milliseconds(400))
            say("\(panel): \(spot) is pressed and opens no row", AppRoots.lastPress(s)?.hasPrefix(spot == "sign in" ? "showMac" : "inApp") == true && AppRoots.opened(s) == was, AppRoots.lastPress(s) ?? "-")
        }
    }
    /// A project above the chats answers its first click at once. A double-click on its name opens the name, and what the first half chose is taken back.
    private static func project(_ say: (String, Bool, String) -> Void) async throws {
        PressTree.wake(); guard let s = PressScene.all.first(where: { $0.name == "window-history" }), let (w, held) = s.make() else { return say("History is there", false, "") }
        defer { w.close(); withExtendedLifetime(held) {} }
        func find(for ms: Int = 1500, _ ok: (PressNode) -> Bool) async throws -> PressNode? {
            let from = CACurrentMediaTime(); repeat { if let n = PressTree.read().first(where: ok) { return n }; try await Task.sleep(for: .milliseconds(10)) } while (CACurrentMediaTime() - from) * 1000 < Double(ms); return nil
        }
        func isChip(_ n: PressNode) -> Bool { n.role == "AXButton" && n.name.hasPrefix("Website") && n.frame.minY > n.owner.minY && n.frame.height == 30 }
        guard let n = try await find(for: 4000, isChip) else { return say("a project above the chats is there", false, "") }
        func press(_ count: Int) {
            let p = NSPoint(x: n.frame.minX + 45 - n.owner.minX, y: n.owner.maxY - n.frame.midY)
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1) { NSApp.postEvent(e, atStart: false) } }
        }
        // Looked at once, and not again and again: reading the window keeps it from answering.
        let gap = Int(NSEvent.doubleClickInterval * 1000), apart = gap + 200; press(1); try await Task.sleep(for: .milliseconds(gap * 3 / 5))
        say("history: one click on a project shows its chats, before a second click could follow", PressTree.read().contains { isChip($0) && $0.isChosen }, ""); try await Task.sleep(for: .milliseconds(apart))
        press(1); say("history: one more shows all of them again", try await find { isChip($0) && !$0.isChosen } != nil, ""); try await Task.sleep(for: .milliseconds(apart))
        press(1); try await Task.sleep(for: .milliseconds(150)); press(2); try await Task.sleep(for: .milliseconds(600))
        say("history: a double-click opens the name", AppRoots.renaming != nil, AppRoots.renaming ?? "-"); AppRoots.stopRenaming()
        say("history: and shows what was shown before", try await find { isChip($0) && !$0.isChosen } != nil, "")
    }
    /// The gear, on every screen there is: Settings comes on that screen, on top of everything of ours.
    private static func gear(_ say: (String, Bool, String) -> Void) async throws {
        let windows = Windows(model: .preview())
        for (i, screen) in NSScreen.screens.enumerated() {
            guard let s = AppRoots.panel("by-account", links: .init(openDashboard: {}, openSettings: { windows.showSettings(tab: $0) }, quit: {}, close: {})) else { continue }
            let before = Set(NSApp.windows.map(ObjectIdentifier.init)), w = try await open(s, at: .init(x: screen.visibleFrame.maxX - 380, y: screen.visibleFrame.midY - 200))
            guard let at = AppRoots.buttons(s)["gear"] else { say("the gear is there", false, ""); return }
            // Until it is there, and how long that took: on a Mac with much to do a fixed wait says more about the wait.
            var new: NSWindow?; let clock = ContinuousClock(), start = clock.now; click(w, at)
            while start.duration(to: clock.now) < .seconds(5) { try await Task.sleep(for: .milliseconds(20)); new = NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) && (i > 0 || !before.contains(ObjectIdentifier($0))) }; if new?.screen == screen { break } }
            let took = Int(start.duration(to: clock.now) / .milliseconds(1)); try await Task.sleep(for: .milliseconds(600))
            say("the gear opens Settings on screen \(i + 1) of \(NSScreen.screens.count)", new?.screen == screen, new.map { "\($0.title), after \(took) ms" } ?? "no window")
            say("and in front of our other windows", NSApp.orderedWindows.first { $0.isVisible && $0.level == .normal && $0.styleMask.contains(.titled) } === new && new != nil, new.map { "key \($0.isKeyWindow)" } ?? ""); w.close()
        }
    }
}
