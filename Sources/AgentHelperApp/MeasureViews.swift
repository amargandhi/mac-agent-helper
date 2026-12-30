import AppKit
import QuartzCore
import SwiftUI
import AppUI

/// Hidden `--measure views [CHATS] [PART,PART]`: what each thing somebody does costs the main thread, in its own processor time, so another
/// program that is busy beside it changes little. Made-up data only, windows almost clear, and nothing is asked of the helper.
/// "in all" is everything the main thread did for it, "longest" the longest it was busy without a pause, which is what a person feels.
@MainActor enum MeasureViews {
    static func start() { Task { await run(); exit(0) } }

    private static var busy: [Double] = [], since = 0.0, observer: CFRunLoopObserver?
    private static func watch() {
        observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity([.afterWaiting, .beforeWaiting]).rawValue, true, .max) { _, a in
            MainActor.assumeIsolated { let t = thread(); if a == .beforeWaiting { busy.append(t - since) }; since = t }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
    static func thread() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }

    private struct Cost { var all: Double, longest: Double }
    /// Does it, and counts for a while afterwards: what follows from it belongs to it.
    private static func cost(_ after: Double = 0.4, _ act: () -> Void) async -> Cost {
        try? await Task.sleep(for: .milliseconds(30)); busy = []; let t = thread(); since = t
        act(); try? await Task.sleep(for: .seconds(after)); let all = thread() - t
        return Cost(all: all, longest: max(busy.max() ?? 0, 0))
    }
    private static func tell(_ name: String, _ c: [Cost]) {
        func mid(_ v: [Double]) -> String { let s = v.sorted(); guard !s.isEmpty else { return "-" }; return String(format: "%.1f (%.1f to %.1f)", s[s.count / 2] * 1000, s[0] * 1000, s.last! * 1000) }
        MeasureMode.say(name, "in all \(mid(c.map(\.all))) ms, longest \(mid(c.map(\.longest))) ms")
    }
    private static func run() async {
        let words = CommandLine.arguments, i = words.firstIndex(of: "views") ?? words.count, given = words.dropFirst(i + 1).filter { !$0.hasPrefix("-") }
        let chats = given.first.flatMap(Int.init) ?? 3000, only = given.dropFirst().first?.split(separator: ",").map(String.init), again = 7
        func wants(_ s: String) -> Bool { only?.contains(s) ?? true }
        MeasureMode.say("Mac", "macOS \(ProcessInfo.processInfo.operatingSystemVersionString), load \(String(format: "%.1f", MeasureMode.load())), \(chats) chats"); watch()
        let trial = DashTrial(chats: chats)
        if let h = only?.first, h.hasPrefix("hold:") { await hold(h.split(separator: ":").map(String.init), trial); return }
        if wants("open") {
            for part in ["now", "chats", "compare", "tokens"] {
                trial.go(part); var c: [Cost] = []
                for _ in 0..<again { var w: NSWindow?; c.append(await cost(0.6) { w = window(trial.view); w?.orderFrontRegardless(); w?.displayIfNeeded(); CATransaction.flush() }); w?.contentViewController = nil; w?.close(); try? await Task.sleep(for: .milliseconds(100)) }
                tell("Window made at \(part)", c)
            }
        }
        trial.go("now"); let w = window(trial.view); w.orderFrontRegardless(); try? await Task.sleep(for: .milliseconds(800))
        if wants("again") {
            var c: [Cost] = []; for _ in 0..<again { w.orderOut(nil); try? await Task.sleep(for: .milliseconds(150)); c.append(await cost { w.orderFrontRegardless(); w.displayIfNeeded(); CATransaction.flush() }) }
            tell("Kept window again", c)
        }
        for part in DashTrial.parts where only == nil || wants(part) {
            var to: [Cost] = [], read: [Cost] = [], quiet: [Cost] = [], hover: [Cost] = []
            for _ in 0..<again { trial.go(part == "now" ? "awake" : "now"); try? await Task.sleep(for: .milliseconds(350)); to.append(await cost { trial.go(part) }) }
            tell("To \(part)", to); let rest = await cost(1) {}
            for _ in 0..<again { read.append(await cost { trial.reading() }); quiet.append(await cost { trial.quiet() }) }
            tell("  new reading", read); tell("  quiet reading", quiet)
            // The working out alone, without a view: many times, because one is too short to be told from the clock.
            var alone: [Double] = []; for _ in 0..<15 { let t = thread(); for _ in 0..<10 { trial.draw() }; alone.append((thread() - t) / 10) }
            MeasureMode.say("  of it, working it out", String(format: "%.2f (%.2f to %.2f) ms", alone.sorted()[7] * 1000, alone.min()! * 1000, alone.max()! * 1000))
            if trial.hasGraph { var x = 0.1; for _ in 0..<12 { x += 0.06; hover.append(await cost(0.1) { trial.point(x) }) }; trial.point(nil); tell("  pointer on graph, a step", hover) }
            if rest.all > 0.002 { MeasureMode.say("  at rest for a second", MeasureMode.ms(rest.all)) }
            if let (steps, far) = await scroll(w) { tell("  scrolling \(far) points, a step", steps) }
            if part == "chats", trial.rows > 0 {
                var c: [Cost] = []; for k in 0..<again { c.append(await cost { trial.choose(k + 1) }) }; tell("  next chat chosen", c); trial.chooseNothing()
            }
        }
        w.contentViewController = nil; w.close()
        if wants("panel") { await panel(again) }
        if wants("down") { await down(again) }
        MeasureMode.say("Memory", String(format: "%.1f MB", Double(MeasureMode.footprint()) / 1_048_576))
    }
    /// `hold:compare:pointer`: one thing over and over for twenty seconds, so that `sample` sees only that.
    private static func hold(_ h: [String], _ trial: DashTrial) async {
        let part = h.count > 1 ? h[1] : "now", what = h.count > 2 ? h[2] : "reading"
        trial.go(part); var w = window(trial.view); w.orderFrontRegardless(); try? await Task.sleep(for: .seconds(1)); MeasureMode.say("holding", "\(part) \(what)")
        let end = Date().addingTimeInterval(20); var k = 0, c: [Cost] = []
        while Date() < end {
            k += 1
            switch what {
            case "pointer": c.append(await cost(0.05) { trial.point(0.1 + Double(k % 80) / 100) })
            case "choose": c.append(await cost(0.3) { trial.choose(k) })
            case "to": trial.go(part == "now" ? "awake" : "now"); try? await Task.sleep(for: .milliseconds(200)); c.append(await cost(0.3) { trial.go(part) })
            case "open": w.contentViewController = nil; w.close(); c.append(await cost(0.3) { w = window(trial.view); w.orderFrontRegardless(); w.displayIfNeeded(); CATransaction.flush() })
            case "scroll": if let (s, _) = await scroll(w) { c += s } else { return }
            case "quiet": c.append(await cost(0.15) { trial.quiet() })
            default: c.append(await cost(0.15) { trial.reading() })
            }
        }
        tell("\(part) \(what)", c)
    }
    /// The longest list on the page, 45 steps of 120 points, as a quick swipe.
    private static func scroll(_ w: NSWindow) async -> ([Cost], Int)? {
        func all(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(all) }
        func far(_ s: NSScrollView) -> CGFloat { (s.documentView?.frame.height ?? 0) - s.contentView.bounds.height }
        guard let s = w.contentView.map(all)?.max(by: { far($0) < far($1) }), far(s) > 120 else { return nil }
        let end = far(s), n = 45; var out: [Cost] = [], y: CGFloat = 0, way: CGFloat = 1
        for _ in 0..<n {
            y += 120 * way; if y > end { y = end; way = -1 } else if y < 0 { y = 0; way = 1 }
            out.append(await cost(0.03) { s.contentView.scroll(to: .init(x: 0, y: y)); s.reflectScrolledClipView(s.contentView); w.displayIfNeeded(); CATransaction.flush() })
        }
        s.contentView.scroll(to: .zero); s.reflectScrolledClipView(s.contentView); try? await Task.sleep(for: .milliseconds(200)); return (out, Int(end))
    }
    private static func panel(_ again: Int) async {
        let area = NSScreen.main?.visibleFrame ?? .init(x: 0, y: 0, width: 1440, height: 900), anchor = NSRect(x: area.maxX - 220, y: area.maxY, width: 24, height: 24)
        for name in ["busy", "graph-tokens", "nine-by-mac"] {
            guard let store = AppRoots.panels.first(where: { $0.name == name })?.store else { continue }
            func made() -> PanelWindow { let p = PanelWindow(store: store); p.solid = 0.01; p.window.ignoresMouseEvents = true; p.isOnIcon = { _ in true }; p.window.pressed = { _ in true }; return p }
            var first: [Cost] = [], c: [Cost] = [], opens: [Cost] = [], rests: [Cost] = [], ready: [Cost] = []
            for _ in 0..<again { var p: PanelWindow?; first.append(await cost { p = made(); p?.show(under: anchor, on: .main) }); p?.close(); try? await Task.sleep(for: .milliseconds(80)) }
            let p = made(); p.warm(); try? await Task.sleep(for: .milliseconds(200))
            for _ in 0..<again { c.append(await cost { p.show(under: anchor, on: .main) }); opens.append(await cost { AppRoots.openFirst(store) }); p.close(); try? await Task.sleep(for: .milliseconds(80))
                p.show(under: anchor, on: .main); try? await Task.sleep(for: .milliseconds(200)); rests.append(await cost { AppRoots.rest(on: store) }); ready.append(await cost { AppRoots.openFirst(store) }); p.close() }
            tell("Panel \(name), first", first); tell("  again", c); tell("  an account opens", opens); tell("  the pointer rests on it", rests); tell("  and it opens then", ready)
        }
    }
    /// A pointer goes down a list of twelve accounts, as `pace` milliseconds a row, and up again: what all of it costs, and the longest stop. By made-up events, to a window nobody sees. The person's pointer is not used.
    private static func down(_ again: Int) async {
        let store = AppRoots.twelve, host = PanelHost(rootView: PanelRoot(store: store)); host.sizingOptions = [.intrinsicContentSize]
        let w = NSPanel(contentRect: .init(x: -20000, y: -20000, width: store.width, height: host.intrinsicContentSize.height.rounded(.up)), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.acceptsMouseMovedEvents = true; w.contentView = host
        store.willOpen(); w.orderFrontRegardless(); try? await Task.sleep(for: .milliseconds(700)); let rows = AppRoots.names(store).map(\.at).filter { $0.height > 0 }; MeasureMode.say("Rows in the long list", "\(rows.count)")
        func to(_ y: CGFloat) { if let e = NSEvent.mouseEvent(with: .mouseMoved, location: .init(x: 120, y: host.bounds.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) { host.mouseMoved(with: e) } }
        for pace in [60, 100, 160, 300] where rows.count > 1 {
            var c: [Cost] = []
            for k in 0..<again {
                try? await Task.sleep(for: .milliseconds(300)); busy = []; let t = thread(); since = t; let way = k % 2 == 0 ? rows : rows.reversed()
                for r in way { for part in [0.2, 0.5, 0.8] { to(r.minY + r.height * (k % 2 == 0 ? part : 1 - part)); try? await Task.sleep(for: .milliseconds(pace / 3)) } }
                c.append(Cost(all: thread() - t, longest: busy.max() ?? 0)); to(-50)
            }
            tell("Pointer over 12 accounts, \(pace) ms a row", c)
        }
        store.didClose(); w.close()
    }
    private static func window(_ view: some View) -> NSWindow {
        let h = NSHostingController(rootView: view), size = NSSize(width: 1180, height: 760); h.sizingOptions = []; h.sceneBridgingOptions = [.title, .toolbars]
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        WindowPlace.fill(w, with: h); w.isReleasedWhenClosed = false; w.alphaValue = 0.01; w.ignoresMouseEvents = true; w.level = .floating; w.center(); return w
    }
}
