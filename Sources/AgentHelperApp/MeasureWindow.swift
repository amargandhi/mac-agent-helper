import AppKit
import QuartzCore
import SwiftUI
import AppUI

/// Hidden `--measure window`: opens the main window many times almost clear, goes round its pages, then leaves it open and covered with what
/// the helper on this Mac says. Reads only.
@MainActor enum MeasureWindow {
    static func start() { Task { await run(); exit(0) } }

    private static func run() async {
        MeasureMode.say("Mac", "macOS \(ProcessInfo.processInfo.operatingSystemVersionString), load \(String(format: "%.1f", MeasureMode.load()))")
        let trial = AppRoots.trial
        let empty = AppRoots.windows.first { $0.name == "reading" }!.view
        var opens: [Double] = [], seen: [Double] = []
        // As the app makes it, then with nothing on the page, which is what the sidebar and toolbar cost, then one that was kept.
        for bare in [false, true] {
            opens = []; seen = []
            for i in 0..<21 {
                let t = CACurrentMediaTime(), w = window(bare ? empty : trial.view()); w.orderFrontRegardless(); w.displayIfNeeded(); CATransaction.flush()
                let drawn = CACurrentMediaTime(), at = max(drawn, await Frames.next(in: w) ?? drawn)
                if i == 0, !bare { MeasureMode.say("First open", "\(MeasureMode.ms(drawn - t)) drawn, \(MeasureMode.ms(at - t)) on screen") } else { opens.append(drawn - t); seen.append(at - t) }
                try? await Task.sleep(for: .milliseconds(150)); w.contentViewController = nil; w.close(); try? await Task.sleep(for: .milliseconds(100))
            }
            MeasureMode.say(bare ? "With an empty page" : "Later opens", "drawn \(MeasureMode.spread(opens)), on screen \(MeasureMode.spread(seen))")
        }
        let w = window(trial.view()); w.orderFrontRegardless(); try? await Task.sleep(for: .milliseconds(500)); opens = []; seen = []
        for _ in 0..<20 {
            w.orderOut(nil); try? await Task.sleep(for: .milliseconds(150)); let t = CACurrentMediaTime(); w.orderFrontRegardless(); w.displayIfNeeded(); CATransaction.flush()
            let drawn = CACurrentMediaTime(); opens.append(drawn - t); seen.append(max(drawn, await Frames.next(in: w) ?? drawn) - t)
        }
        MeasureMode.say("Kept and shown again", "drawn \(MeasureMode.spread(opens)), on screen \(MeasureMode.spread(seen))")
        for (i, name) in trial.pages.enumerated() {
            var took: [Double] = []
            for _ in 0..<9 {
                trial.go((i + 1) % trial.pages.count); try? await Task.sleep(for: .milliseconds(120))
                let t = CACurrentMediaTime(); trial.go(i); await Task.yield(); w.displayIfNeeded(); CATransaction.flush(); took.append(max(CACurrentMediaTime(), await Frames.next(in: w) ?? 0) - t); try? await Task.sleep(for: .milliseconds(80))
            }
            MeasureMode.say("To \(name)", MeasureMode.spread(took))
        }
        w.contentViewController = nil; w.close()

        let model = AppModel(); model.viewerOpened(); model.start(); let live = window(AppRoots.dashboard(model)); live.orderFrontRegardless(); try? await Task.sleep(for: .seconds(6))
        MeasureMode.say("Memory open", String(format: "%.1f MB, helper %@", Double(MeasureMode.footprint()) / 1_048_576, model.connection == .live ? "answering" : "not answering"))
        await rest("Open for a minute", 60)
        model.viewerClosed(); live.orderOut(nil); try? await Task.sleep(for: .seconds(2)); await rest("Hidden for a minute", 60)
        live.contentViewController = nil; live.close(); try? await Task.sleep(for: .seconds(2)); MeasureMode.say("Memory closed", String(format: "%.1f MB", Double(MeasureMode.footprint()) / 1_048_576))
    }
    private static func rest(_ name: String, _ seconds: Double) async {
        let c = MeasureMode.cpu(), k = MeasureMode.wakes(), t = CACurrentMediaTime(); try? await Task.sleep(for: .seconds(seconds)); let took = CACurrentMediaTime() - t
        MeasureMode.say(name, String(format: "%.3f%% processor (%.1f ms), %d wakes", (MeasureMode.cpu() - c) / took * 100, (MeasureMode.cpu() - c) * 1000, MeasureMode.wakes() - k))
    }
    private static func window(_ view: some View) -> NSWindow {
        let h = NSHostingController(rootView: view), size = NSSize(width: 1180, height: 760); h.sizingOptions = []; h.sceneBridgingOptions = [.title, .toolbars]
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        WindowPlace.fill(w, with: h); w.isReleasedWhenClosed = false; w.alphaValue = 0.01; w.ignoresMouseEvents = true; w.level = .floating; w.center(); return w
    }
}
