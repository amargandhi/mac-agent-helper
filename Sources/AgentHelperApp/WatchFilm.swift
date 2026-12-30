import AppKit
import SwiftUI
import AppUI

/// Watch over made-up readings: `--render FOLDER --watch-film` writes the start, the entrance and one look back picture by picture, `--watch-cost` measures the running page.
@MainActor enum WatchFilm {
    static func write(into folder: URL) async throws {
        for dark in [true, false] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let film = WatchTrial.film, w = window(film.view, at: .init(x: -20000, y: -20000)); w.orderFrontRegardless(); try await Task.sleep(for: .milliseconds(1200))
            for i in 0..<film.frames {
                film.show(i); try await Task.sleep(for: .milliseconds(30)); w.displayIfNeeded(); CATransaction.flush()
                guard let png = RenderMode.snapshot(w)?.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                try RenderMode.save(png, to: folder.appending(path: String(format: "film-%@-%03d.png", dark ? "dark" : "light", i)))
            }
            w.contentViewController = nil; w.close()
        }
    }

    /// A real window on the screen, almost clear. What the window server does for it is read from outside, by the script that starts this: the app starts no program.
    static func cost(into folder: URL) async throws {
        NSApp.setActivationPolicy(.accessory); var out = ["macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(ProcessInfo.processInfo.processorCount) cores, load \(String(format: "%.1f", MeasureMode.load())), Reduce Motion \(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)"]
        let trial = WatchTrial(), w = window(trial.view, at: .init(x: 60, y: 60)); w.alphaValue = 0.02; w.ignoresMouseEvents = true; w.level = .floating; w.orderFrontRegardless()
        func rest(_ name: String, _ seconds: Double) async throws {
            let c = MeasureMode.cpu(), k = MeasureMode.wakes(), d = WatchTrial.draws(in: w.contentView!).reduce(0, +), t = CACurrentMediaTime(); try await Task.sleep(for: .seconds(seconds)); let took = CACurrentMediaTime() - t
            out.append(String(format: "%@: %.2f %% processor, %.1f wakes a second, %.2f lanes drawn a second, %.1f MB, %.0f s [%@] from %.1f", name, (MeasureMode.cpu() - c) / took * 100, Double(MeasureMode.wakes() - k) / took, Double(WatchTrial.draws(in: w.contentView!).reduce(0, +) - d) / took, Double(MeasureMode.footprint()) / 1_048_576, took, trial.says + ", screen asleep \(CGDisplayIsAsleep(CGMainDisplayID()) != 0), window \(w.occlusionState.contains(.visible) ? "seen" : "not seen")", Date().timeIntervalSince1970 - took))
        }
        try await Task.sleep(for: .seconds(4)); try await rest("Overview", 20)
        trial.show(watch: true); try await Task.sleep(for: .seconds(3)); try await rest("Watch before Start", 20)
        trial.start(); try await rest("The entrance", 4); try await rest("Running", 40)
        // How old a reading is when its lane is drawn, looked at every 10 ms. The readings are made up here, so the way from the helper is not in it.
        var ages: [Double] = [], was = WatchTrial.draws(in: w.contentView!), at = trial.newest; let t = CACurrentMediaTime()
        while CACurrentMediaTime() - t < 24 { try await Task.sleep(for: .milliseconds(10)); let now = WatchTrial.draws(in: w.contentView!); if now != was { was = now; let new = trial.newest, clock = Date().timeIntervalSince1970; ages += zip(new, at).filter { $0 > $1 }.map { clock - $0.0 }; at = new } }
        ages.sort(); if !ages.isEmpty { out.append(String(format: "Age of a new reading when drawn: p50 %.0f ms, p95 %.0f ms, %d readings", ages[ages.count / 2] * 1000, ages[Int(Double(ages.count - 1) * 0.95)] * 1000, ages.count)) }
        // The made-up model counts as seen for ever, so a window laid over this one would show nothing. The page is told instead what the real window tells it. That the real one notices is for a run of the real app.
        trial.seen(false); try await Task.sleep(for: .seconds(2)); try await rest("Told that it is covered", 20); trial.seen(true); try await Task.sleep(for: .seconds(3)); try await rest("Told that it is seen again", 10)
        trial.stop(); try await Task.sleep(for: .seconds(1)); try await rest("After Stop", 20)
        w.orderOut(nil); w.contentViewController = nil; w.close()
        try out.joined(separator: "\n").write(to: folder.appending(path: "cost.txt"), atomically: true, encoding: .utf8)
    }
    private static func window(_ view: some View, at p: NSPoint) -> NSWindow {
        let h = NSHostingController(rootView: view), size = NSSize(width: 1180, height: 760); h.sizingOptions = []; h.sceneBridgingOptions = [.title, .toolbars]
        let w = Free(contentRect: NSRect(origin: p, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        WindowPlace.fill(w, with: h); w.isReleasedWhenClosed = false; w.setFrameOrigin(p); return w
    }
    private final class Free: NSWindow { override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r } }
}
