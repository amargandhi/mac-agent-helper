import AppKit
import Darwin
import SwiftUI
import AppUI

/// Hidden `--measure stats`: what the Stats page costs, for the app and for the helper it asks. Nothing open, then Overview, then Stats, then nothing again.
/// AGENTHELPER_MEASURE_HELPER is the helper's process, so that one with stand-ins can be measured in place of the installed one. Reads only.
@MainActor enum MeasureStats {
    static func start() { Task { await run(); exit(0) } }
    private static let helper = ProcessInfo.processInfo.environment["AGENTHELPER_MEASURE_HELPER"].flatMap(Int32.init), seconds = 60.0

    private static func run() async {
        MeasureMode.say("Mac", "macOS \(ProcessInfo.processInfo.operatingSystemVersionString), load \(String(format: "%.1f", MeasureMode.load()))")
        let model = AppModel(); model.start(); try? await Task.sleep(for: .seconds(10)); await rest("Nothing open")
        let pages = AppRoots.pages(model)
        for name in ["now", "stats"] {
            guard let page = pages.first(where: { $0.name == name }) else { continue }
            model.viewerOpened()
            let h = NSHostingController(rootView: page.view); h.sizingOptions = []; h.sceneBridgingOptions = [.title, .toolbars]
            let w = NSWindow(contentViewController: h); w.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]; w.isReleasedWhenClosed = false
            w.alphaValue = 0.01; w.ignoresMouseEvents = true; w.level = .floating; w.setContentSize(NSSize(width: 1180, height: 760)); w.center(); w.orderFrontRegardless()
            try? await Task.sleep(for: .seconds(10)); await rest("Open: \(name), helper \(model.connection == .live ? "answering" : "not answering")")
            model.viewerClosed(); w.contentViewController = nil; w.close(); try? await Task.sleep(for: .seconds(15)); await rest("Closed after \(name)")
        }
    }
    private static func rest(_ name: String) async {
        let c = MeasureMode.cpu(), h = used(), t = ContinuousClock.now; try? await Task.sleep(for: .seconds(seconds)); let took = (ContinuousClock.now - t) / .seconds(1)
        let there = zip([h?.cpu].compactMap(\.self), [used()].compactMap(\.self)).map { String(format: "helper %.3f%% of a core, %.1f MB", ($1.cpu - $0) / took * 100, $1.memory) }.first ?? "helper not read"
        MeasureMode.say(name, String(format: "app %.3f%% of a core, %.1f MB; ", (MeasureMode.cpu() - c) / took * 100, Double(MeasureMode.footprint()) / 1_048_576) + there)
    }
    /// Seconds on a core so far, and megabytes now.
    private static func used() -> (cpu: Double, memory: Double)? {
        guard let helper else { return nil }
        var i = rusage_info_v4(), b = mach_timebase_info(); mach_timebase_info(&b)
        guard withUnsafeMutablePointer(to: &i, { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(helper, RUSAGE_INFO_V4, $0) } }) == 0 else { return nil }
        return (Double(i.ri_user_time + i.ri_system_time) * Double(b.numer) / Double(b.denom) / 1e9, Double(i.ri_phys_footprint) / 1_048_576)
    }
}
