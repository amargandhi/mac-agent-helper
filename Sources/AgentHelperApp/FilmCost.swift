import AppKit
import QuartzCore
import SwiftUI
import AppUI

/// AGENTHELPER_FILM_SHOTS=FOLDER keeps pictures of its window as well, which costs something itself.
/// `--measure film`: the set-up films in a window on the real display, and what each costs, also at rest, covered and closed.
@MainActor enum FilmCost {
    static func start() { Task { await run(); exit(0) } }
    private static func run() async {
        MeasureMode.say("Mac", "macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(NSScreen.main?.maximumFramesPerSecond ?? 0) Hz, load \(String(format: "%.1f", MeasureMode.load()))")
        func memory() -> String { String(format: "%.1f MB", Double(MeasureMode.footprint()) / 1_048_576) }
        func cost(_ name: String, _ seconds: Double) async {
            let c = MeasureMode.cpu(), k = MeasureMode.wakes(), t = CACurrentMediaTime(); try? await Task.sleep(for: .seconds(seconds)); let took = CACurrentMediaTime() - t
            MeasureMode.say(name, String(format: "%.1f s, %.2f%% of a core, %d wakes, ", took, (MeasureMode.cpu() - c) / took * 100, MeasureMode.wakes() - k) + memory())
        }
        await cost("Before", 2)
        let host = NSHostingController(rootView: FilmPreview.view.background(Color(nsColor: .windowBackgroundColor))), w = NSWindow(contentViewController: host)
        w.styleMask = .borderless; w.isReleasedWhenClosed = false; w.ignoresMouseEvents = true; w.level = .floating; w.setContentSize(FilmPreview.size)
        if let v = NSScreen.main?.visibleFrame { w.setFrameOrigin(.init(x: v.maxX - FilmPreview.size.width - 20, y: v.minY + 20)) }; w.orderFrontRegardless()
        let folder = ProcessInfo.processInfo.environment["AGENTHELPER_FILM_SHOTS"].map { URL(fileURLWithPath: $0, isDirectory: true) }, begun = CACurrentMediaTime()
        let shots = folder.map { f in Task { try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
            while !Task.isCancelled { let ms = Int((CACurrentMediaTime() - begun) * 1000); try? RenderMode.snapshot(w)?.representation(using: .png, properties: [:])?.write(to: f.appending(path: String(format: "%06d.png", ms))); try? await Task.sleep(for: .milliseconds(250)) } } }
        defer { shots?.cancel() }
        for a in FilmPreview.acts { a.act(); await cost(a.name, a.seconds); if a.name == "Hello" || a.name == "Agents" { try? await Task.sleep(for: .seconds(1.2)); await cost("At rest", 10) } }
        await cost("At rest", 10); w.orderOut(nil); await cost("Not on the screen", 5); w.close(); MeasureMode.say("Rested", FilmPreview.rested.joined(separator: " "))
    }
}
