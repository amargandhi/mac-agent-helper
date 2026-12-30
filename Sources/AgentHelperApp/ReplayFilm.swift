import AppKit
import QuartzCore
import SwiftUI
import AppUI

/// `--render <folder> --replay [name]`: a replay of each graph in a real window beside the screen, as the window server shows it. `--on-screen` puts it on the screen, `--dark` for dark, `--still` for Reduce Motion, `--acts` for a pause, a loop and a jump.
/// `--measure replay`: nine lines over 30 days on the real display: what a replay costs, whether its head keeps an even pace, and that nothing runs when nothing plays.
@MainActor enum ReplayFilm {
    private static func window(_ s: ReplayScene, onScreen: Bool) -> NSWindow {
        let host = NSHostingController(rootView: s.view.frame(width: s.size.width, height: s.size.height, alignment: .top).background(Color(nsColor: .windowBackgroundColor))), w = AwayWindow(contentViewController: host)
        w.styleMask = .borderless; w.isReleasedWhenClosed = false; w.ignoresMouseEvents = true; w.level = .floating; w.setContentSize(s.size)
        if !onScreen { w.setFrameOrigin(.init(x: -20000, y: -20000)) } else if let v = NSScreen.main?.visibleFrame { w.setFrameOrigin(.init(x: v.maxX - s.size.width - 20, y: v.minY + 20)) }; w.orderFrontRegardless(); return w
    }
    static func films(into folder: URL) async throws {
        let i = arguments.firstIndex(of: "--replay")!, only = i + 1 < arguments.count && !arguments[i + 1].hasPrefix("--") ? arguments[i + 1] : nil, dark = arguments.contains("--dark")
        ReplayScene.filmed(); NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        for s in ReplayScene.all where only == nil || only == s.name {
            let w = window(s, onScreen: arguments.contains("--on-screen")); defer { w.close() }; w.appearance = NSApp.appearance; try await Task.sleep(for: .milliseconds(900))
            var shots: [(String, NSBitmapImageRep)] = []; let start = CACurrentMediaTime()
            func shot(_ mark: String) { if let r = RenderMode.snapshot(w) { shots.append((String(format: "%05d-%@", Int((CACurrentMediaTime() - start) * 1000), mark), r)) } }
            func watch(_ mark: String, _ seconds: Double) async throws { let t = CACurrentMediaTime(); while CACurrentMediaTime() - t < seconds, s.isOn || mark == "rest" { shot(mark); try await Task.sleep(for: .milliseconds(24)) } }
            try await watch("rest", 0.4)
            if arguments.contains("--still") { s.still(); try await watch("still", 0.2); for _ in 0..<4 { s.step(1); try await watch("step", 0.15) }; s.seek(0.6); try await watch("drag", 0.3); s.stop(); try await watch("rest", 0.3) }
            else {
                s.play(); let long = s.seconds
                if arguments.contains("--acts") { try await watch("play", long * 0.4); s.pause(); try await watch("pause", 0.6); s.resume(); s.loop(); try await watch("loop", long * 0.6 + 2) ; s.seek(0.5); try await watch("seek", 0.5); s.stop() } else { try await watch("play", long + 1) }
                try await watch("rest", 0.5)
            }
            for (n, r) in shots { if let png = r.representation(using: .png, properties: [:]) { try RenderMode.save(png, to: folder.appending(path: "\(s.name)-\(n).png")) } }
            print(s.name, dark ? "dark" : "light", shots.count, "frames")
        }
    }

    static func measure() { Task { await run(); exit(0) } }
    private static func run() async {
        guard let s = ReplayScene.all.first(where: { $0.name == "nine" }) else { return }
        MeasureMode.say("Mac", "macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(NSScreen.main?.maximumFramesPerSecond ?? 0) Hz, load \(String(format: "%.1f", MeasureMode.load()))")
        let w = window(s, onScreen: true); try? await Task.sleep(for: .seconds(3))
        func memory() -> String { String(format: "%.1f MB", Double(MeasureMode.footprint()) / 1_048_576) }
        func cost(_ name: String, _ work: () async -> Void) async {
            let c = MeasureMode.cpu(), k = MeasureMode.wakes(), t = CACurrentMediaTime(); await work(); let took = CACurrentMediaTime() - t
            MeasureMode.say(name, String(format: "%.1f s, %.2f%% of a core (%.1f ms), %d wakes, ", took, (MeasureMode.cpu() - c) / took * 100, (MeasureMode.cpu() - c) * 1000, MeasureMode.wakes() - k) + memory())
        }
        func whole() async { while s.isOn { try? await Task.sleep(for: .milliseconds(200)) } }
        await cost("At rest before") { try? await Task.sleep(for: .seconds(10)) }
        for i in 1...3 { await cost("Replay \(i)") { s.play(); await whole() }; try? await Task.sleep(for: .seconds(1)) }
        // The head as the screen has it, asked at each frame: is it where the clock says, and does it move in every one?
        s.play(); var was: Double?, stood = 0, off = 0.0, jump = 0.0, seen = 0; let wide = s.size.width
        let f = Frames(window: w) { _ in
            guard s.isOn, let x = s.shown else { return }; seen += 1; if seen > 6 { off = max(off, abs(x - s.share)); if let was { if x - was < 1e-6 { stood += 1 }; jump = max(jump, x - was) } }; was = x
        }
        let r = await f.run(seconds: s.seconds - 0.2)
        MeasureMode.say(f.wasInterrupted ? "Frames interrupted" : "Frames", String(format: "%d in %.1f s, %d late, longest %@; head stood still in %d, largest step %.2f points, furthest from the clock %.2f points (of about %.0f)", r.frames, s.seconds - 0.2, r.late, MeasureMode.ms(r.longest), stood, jump * wide, off * wide, wide)); await whole()
        await cost("At rest after") { try? await Task.sleep(for: .seconds(10)) }
        w.close(); try? await Task.sleep(for: .seconds(1)); MeasureMode.say("Memory closed", memory())
    }
}
