import AppKit
import QuartzCore
import SwiftUI
import AppUI

/// Hidden `--measure`: opens the panel many times almost clear, with made-up accounts, and prints how long each took, the memory
/// used and the processor time while closed. Asks the helper only for what the app always reads. `--measure popover` times an NSPopover instead.
@MainActor enum MeasureMode {
    static func start(popover: Bool) { Task { await run(popover: popover); exit(0) } }

    private static func run(popover: Bool) async {
        let given = CommandLine.arguments.last ?? "", state = AppRoots.panels.contains { $0.name == given } ? given : "busy"      // which made-up panel
        let screen = NSScreen.main, area = screen?.visibleFrame ?? .init(x: 0, y: 0, width: 1440, height: 900), anchor = NSRect(x: area.maxX - 220, y: area.maxY, width: 24, height: 24)
        say("Mac", "macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(screen?.maximumFramesPerSecond ?? 0) Hz, load \(String(format: "%.1f", load()))")
        guard let store = AppRoots.panels.first(where: { $0.name == state })?.store else { return }
        say("Panel", state); let began = CACurrentMediaTime()
        let shell: any Shell = popover ? Popover(store: store, anchor: anchor) : Panel(store: store, anchor: anchor, screen: screen)
        let made = CACurrentMediaTime() - began
        say("Window", (popover ? "NSPopover" : "NSPanel with glass") + ", \(ms(made)) to make, counted in the first open")
        try? await Task.sleep(for: .seconds(1))
        var draw: [Double] = [], seen: [Double] = [], missed = 0
        for i in 0..<31 {
            let t = CACurrentMediaTime()
            shell.show(); let put = CACurrentMediaTime(); shell.window?.displayIfNeeded(); let laid = CACurrentMediaTime(); CATransaction.flush()
            let drawn = CACurrentMediaTime()
            if i == 15 { say("One open", "\(ms(put - t)) to show, \(ms(laid - put)) to lay out, \(ms(drawn - laid)) to send") }
            let at = await Frames.next(in: shell.window); if at == nil { missed += 1 }
            if i == 0 { say("First open, nothing ready", "\(ms(drawn - t + made)) drawn, " + (at.map { "next frame at \(ms(max($0, drawn) - t + made))" } ?? "no frame seen")) } else { draw.append(drawn - t); if let at { seen.append(max(at, drawn) - t) } }
            try? await Task.sleep(for: .milliseconds(120)); shell.close(); try? await Task.sleep(for: .milliseconds(120))
        }
        say("Later opens", "drawn \(spread(draw)), next frame at \(spread(seen))\(missed > 0 ? ", \(missed) frames not seen" : "")")

        shell.show(); store.choose(account: "claude/b"); try? await Task.sleep(for: .milliseconds(500))
        if let scroll = shell.window?.contentView.flatMap(find), let doc = scroll.documentView {
            let far = max(0, doc.frame.height - scroll.contentView.bounds.height), f = Frames(window: shell.window) { p in
                scroll.contentView.scroll(to: .init(x: 0, y: far * (0.5 - 0.5 * cos(p * 4 * .pi)))); scroll.reflectScrolledClipView(scroll.contentView)
            }
            let r = await f.run(seconds: 3)
            say(f.wasInterrupted ? "Scrolling interrupted" : "Scrolling", "\(Int(far)) points, \(r.frames) frames, \(r.late) dropped, longest \(ms(r.longest))")
        }
        shell.close()
        let model = AppModel(); let item = StatusItem(model: model, links: .none); model.whenRefreshed { item.update() }; model.start()
        try? await Task.sleep(for: .seconds(5))
        say("Memory", String(format: "%.1f MB", Double(footprint()) / 1_048_576))
        let c = cpu(), w = wakes(), t = CACurrentMediaTime(); try? await Task.sleep(for: .seconds(60)); let took = CACurrentMediaTime() - t
        say("Closed for a minute", String(format: "%.3f%% processor (%.1f ms), %d wakes, helper %@", (cpu() - c) / took * 100, (cpu() - c) * 1000, wakes() - w, model.connection == .live ? "answering" : "not answering"))
        say("Memory after", String(format: "%.1f MB", Double(footprint()) / 1_048_576))
    }

    // MARK: Windows to compare
    @MainActor protocol Shell { var window: NSWindow? { get }; func show(); func close() }
    @MainActor private final class Panel: Shell {
        let p: PanelWindow, anchor: NSRect, screen: NSScreen?
        init(store: PanelStore, anchor: NSRect, screen: NSScreen?) { p = PanelWindow(store: store); self.anchor = anchor; self.screen = screen; p.solid = 0.01; p.window.ignoresMouseEvents = true; p.isOnIcon = { _ in true }; p.window.pressed = { _ in true } }
        var window: NSWindow? { p.window }
        func show() { p.show(under: anchor, on: screen) }
        func close() { p.close() }
    }
    @MainActor private final class Popover: Shell {
        let base: NSWindow, pop = NSPopover(), store: PanelStore
        init(store: PanelStore, anchor: NSRect) {
            self.store = store; base = NSWindow(contentRect: anchor, styleMask: .borderless, backing: .buffered, defer: false); base.alphaValue = 0.01; base.level = .popUpMenu; base.ignoresMouseEvents = true; base.orderFrontRegardless()
            let h = NSHostingController(rootView: PanelRoot(store: store)); h.sizingOptions = .preferredContentSize; pop.contentViewController = h; pop.animates = false; pop.behavior = .applicationDefined
        }
        var window: NSWindow? { pop.contentViewController?.view.window }
        func show() { store.willOpen(); pop.show(relativeTo: base.contentView!.bounds, of: base.contentView!, preferredEdge: .minY); window?.alphaValue = 0.01; window?.ignoresMouseEvents = true }
        func close() { pop.close(); store.didClose() }
    }

    // MARK: Figures
    static func say(_ a: String, _ b: String) { print("\(a): \(b)"); fflush(stdout) }
    static func ms(_ s: Double) -> String { String(format: "%.1f ms", s * 1000) }
    static func spread(_ v: [Double]) -> String { guard !v.isEmpty else { return "no samples" }; let s = v.sorted(); return "\(ms(s[0])) best, \(ms(s[s.count / 2])) middle, \(ms(s[Int(Double(s.count) * 0.95)])) 95th, \(ms(s.last!)) worst" }
    static func load() -> Double { var l = [0.0]; getloadavg(&l, 1); return l[0] }
    private static func usage() -> rusage { var r = rusage(); getrusage(RUSAGE_SELF, &r); return r }
    static func cpu() -> Double { let r = usage(); return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }
    static func wakes() -> Int { var i = task_power_info(), n = mach_msg_type_number_t(MemoryLayout<task_power_info>.size / MemoryLayout<natural_t>.size); _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO), $0, &n) } }; return Int(i.task_interrupt_wakeups + i.task_platform_idle_wakeups) }
    static func footprint() -> UInt64 { var i = task_vm_info(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info>.size / MemoryLayout<natural_t>.size); _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }; return i.phys_footprint }
    private static func find(_ v: NSView) -> NSScrollView? { (v as? NSScrollView) ?? v.subviews.lazy.compactMap(find).first }
}

/// Counts frames as the screen asks for them.
@MainActor final class Frames: NSObject {
    private var link: CADisplayLink?, step: (Double) -> Void, begin = 0.0, last = 0.0, length = 1.0
    private var result = (frames: 0, late: 0, longest: 0.0), done: CheckedContinuation<Void, Never>?
    private weak var window: NSWindow?
    init(window: NSWindow?, step: @escaping (Double) -> Void) { self.window = window; self.step = step }
    func run(seconds: Double) async -> (frames: Int, late: Int, longest: Double) {
        length = seconds; link = window?.contentView?.displayLink(target: self, selector: #selector(tick)); guard let link else { return result }
        await withCheckedContinuation { c in done = c; link.add(to: .main, forMode: .common); DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 1) { [weak self] in self?.finish(interrupted: true) } }
        return result
    }
    /// A hidden window gets no frames, so the wait also ends by the clock.
    private(set) var wasInterrupted = false
    private func finish(interrupted: Bool) { guard let d = done else { return }; done = nil; wasInterrupted = interrupted; link?.invalidate(); d.resume() }
    @objc private func tick(_ l: CADisplayLink) {
        guard done != nil else { return }
        if begin == 0 { begin = l.timestamp } else { let d = l.timestamp - last; result.frames += 1; result.longest = max(result.longest, d); if d > l.duration * 1.5 { result.late += Int((d / l.duration).rounded()) - 1 } }
        last = l.timestamp; let p = (l.timestamp - begin) / length
        if p >= 1 { finish(interrupted: false) } else { step(p); CATransaction.flush() }
    }
    /// When the next frame is due. macOS does not say when its light reaches the eye.
    static func next(in w: NSWindow?) async -> Double? {
        guard let v = w?.contentView else { return nil }
        let n = Next(); let l = v.displayLink(target: n, selector: #selector(Next.tick)); l.add(to: .main, forMode: .common)
        return await withCheckedContinuation { n.done = $0; DispatchQueue.main.asyncAfter(deadline: .now() + 1) { n.finish(nil); l.invalidate() } }
    }
    @MainActor private final class Next: NSObject {
        var done: CheckedContinuation<Double?, Never>?
        func finish(_ d: Double?) { done?.resume(returning: d); done = nil }
        @objc func tick(_ l: CADisplayLink) { finish(l.targetTimestamp); l.invalidate() }
    }
}
