import AppKit
import SwiftUI
import AppUI

/// `--render <folder> --motion`: the movements of the app in a real window, frame by frame as the window server shows them, and the frames of the menu bar face.
/// `--render <folder> --measure-icon`: the face in the real menu bar for a minute, with what it costs.
@MainActor enum Filming {
    static func films(into folder: URL) async throws {
        for dark in [false, true] {
            let end = dark ? "dark" : "light"; NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            // `--scene helper`: only the scenes whose name begins so.
            let begins = arguments.firstIndex(of: "--scene").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil } ?? ""
            for i in MotionScenes.all(MotionStage()).indices where MotionScenes.all(MotionStage())[i].name.hasPrefix(begins) {
                let stage = MotionStage(), scene = MotionScenes.all(stage)[i]
                let w = AwayWindow(contentViewController: NSHostingController(rootView: scene.view.background(Color(nsColor: .windowBackgroundColor)))); w.styleMask = .borderless; w.isReleasedWhenClosed = false; defer { w.close() }
                w.appearance = NSApp.appearance
                if arguments.contains("--on-screen"), let s = NSScreen.main { w.level = .floating; w.setFrameOrigin(.init(x: s.visibleFrame.midX - 170, y: s.visibleFrame.midY)) } else { w.setFrameOrigin(.init(x: -20000, y: -20000)) }
                w.orderFrontRegardless(); try await Task.sleep(for: .milliseconds(400))
                var n = 0, frames: [(Double, NSBitmapImageRep)] = [], start = CACurrentMediaTime()
                if let r = RenderMode.snapshot(w) { frames.append((0, r)) }
                for (to, seconds) in scene.steps {
                    stage.step = to; let from = CACurrentMediaTime(); if n == 0 { start = from }; n += 1
                    while CACurrentMediaTime() - from < seconds { try await Task.sleep(for: .milliseconds(8)); if let r = RenderMode.snapshot(w) { frames.append((CACurrentMediaTime() - start, r)) } }
                }
                for (t, r) in frames { if let png = r.representation(using: .png, properties: [:]) { try RenderMode.save(png, to: folder.appending(path: String(format: "%@-%@-%04d.png", scene.name, end, Int(t * 1000)))) } }
                print(scene.name, end, frames.count, "frames"); w.close()
            }
        }
        if arguments.contains("--scene") { return }
        try await flight(into: folder)
        for f in MotionScenes.faces {
            let all = MotionScenes.face(f); print("face", f, all.count, "frames until still")
            for (t, i) in all { if let png = face(i).representation(using: .png, properties: [:]) { try RenderMode.save(png, to: folder.appending(path: String(format: "face-%@-%04d.png", f, Int(t * 1000)))) } }
        }
    }
    /// `--render <folder> --opens`: a chat in History is opened, given a name and closed, in the usual and the least window, with its real heading and sidebar.
    static func opens(into folder: URL) async throws {
        NSApp.appearance = NSAppearance(named: arguments.contains("--dark") ? .darkAqua : .aqua)
        // The usual size twice: the first time everything is loaded, the second time shows how it moves from then on.
        for (k, size) in [NSSize(width: 1180, height: 760), .init(width: 1180, height: 760), .init(width: 900, height: 600)].enumerated() {
            let film = AppRoots.openingFilm, host = NSHostingController(rootView: film.view.background(Color(nsColor: .windowBackgroundColor))); host.sizingOptions = []; host.sceneBridgingOptions = [.title, .toolbars]
            let w = AwayWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.contentViewController = host; w.isReleasedWhenClosed = false; w.appearance = NSApp.appearance; w.setContentSize(size); w.setFrameOrigin(.init(x: -20000, y: -20000)); w.orderFrontRegardless(); defer { w.close() }
            var frames: [(Int, String, NSBitmapImageRep)] = []; let start = CACurrentMediaTime()
            func watch(_ name: String, _ seconds: Double) async throws { let t = CACurrentMediaTime(); while CACurrentMediaTime() - t < seconds { if let r = RenderMode.snapshot(w) { frames.append((Int((CACurrentMediaTime() - start) * 1000), name, r)) }; try await Task.sleep(for: .milliseconds(16)) } }
            try await watch("0-first", 1.6)
            for (i, s) in film.steps.enumerated() { s.run(); try await watch("\(i + 1)-\(s.name)", 1.1) }
            for (t, n, r) in frames { if let png = r.representation(using: .png, properties: [:]) { try RenderMode.save(png, to: folder.appending(path: String(format: "opens-%d-%d-%05d-%@.png", k, Int(size.width), t, n))) } }
            print("opens", Int(size.width), frames.count, "frames")
        }
    }
    /// The mark's way from the set-up window to the menu bar, taken from the window that really flies, on a drawn desktop.
    private static func flight(into folder: URL) async throws {
        guard let s = NSScreen.main else { return }
        let desk = NSRect(x: s.frame.midX - 450, y: s.frame.maxY - 560, width: 900, height: 560), setup = NSRect(x: desk.midX - 270, y: desk.minY + 60, width: 540, height: 380), icon = NSRect(x: desk.maxX - 230, y: desk.maxY - 25, width: 26, height: 24)
        let f = MarkFlight(), start = CACurrentMediaTime(); var shots: [(Double, NSRect, CGFloat, NSBitmapImageRep)] = [], landed: Double?
        f.seen = { w in if let r = RenderMode.snapshot(w) { shots.append((CACurrentMediaTime() - start, w.frame, w.alphaValue, r)) } }
        f.fly(from: setup, to: icon) { landed = CACurrentMediaTime() - start }
        while landed == nil, CACurrentMediaTime() - start < 4 { try await Task.sleep(for: .milliseconds(10)) }
        for (t, at, alpha, r) in shots {
            let i = NSImage(size: desk.size, flipped: false) { b in
                NSColor(white: 0.86, alpha: 1).setFill(); b.fill(); NSColor(white: 0.96, alpha: 1).setFill(); NSRect(x: 0, y: b.maxY - 25, width: b.width, height: 25).fill()
                MotionScenes.still.draw(in: icon.offsetBy(dx: -desk.minX, dy: -desk.minY).insetBy(dx: 4, dy: 3))
                NSImage(cgImage: r.cgImage!, size: at.size).draw(in: at.offsetBy(dx: -desk.minX, dy: -desk.minY), from: .zero, operation: .sourceOver, fraction: alpha); return true
            }
            if let c = i.cgImage(forProposedRect: nil, context: nil, hints: nil), let png = NSBitmapImageRep(cgImage: c).representation(using: .png, properties: [:]) { try RenderMode.save(png, to: folder.appending(path: String(format: "flight-%04d.png", Int(t * 1000)))) }
        }
        print("flight", shots.count, "frames, landed after", landed.map { String(format: "%.2f s", $0) } ?? "never")
    }
    /// The face eight times larger, and at its own size on a light and on a dark menu bar.
    private static func face(_ i: NSImage) -> NSBitmapImageRep {
        let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 208, pixelsHigh: 144, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }; NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
        func put(_ box: NSRect, _ at: NSRect, _ ground: NSColor, _ ink: NSColor) {
            ground.setFill(); box.fill()
            let c = NSImage(size: at.size, flipped: false) { b in i.draw(in: b); ink.setFill(); b.fill(using: .sourceAtop); return true }; c.draw(in: at)
        }
        put(.init(x: 0, y: 0, width: 144, height: 144), .init(x: 0, y: 0, width: 144, height: 144), NSColor(white: 0.96, alpha: 1), .black)
        put(.init(x: 144, y: 72, width: 64, height: 72), .init(x: 158, y: 90, width: 36, height: 36), NSColor(white: 0.9, alpha: 1), .black)
        put(.init(x: 144, y: 0, width: 64, height: 72), .init(x: 158, y: 18, width: 36, height: 36), NSColor(white: 0.14, alpha: 1), .white)
        return r
    }
    /// Processor time of this process, in seconds.
    private static func spent() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
    /// What the live face costs, in this process and in the window server: no face, asleep and breathing, moving all the time, and asleep in a closed window.
    static func measureFace() async throws {
        func server() -> Double {
            let p = Process(), o = Pipe(); p.executableURL = URL(filePath: "/bin/ps"); p.arguments = ["-axo", "time=,comm="]; p.standardOutput = o; guard (try? p.run()) != nil else { return 0 }
            let all = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
            return all.split(separator: "\n").first { $0.hasSuffix("/WindowServer") }.map { $0.split(separator: " ")[0].split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) } } ?? 0
        }
        let stage = MotionStage(), w = NSWindow(contentViewController: NSHostingController(rootView: MotionScenes.costs(stage).background(Color(nsColor: .windowBackgroundColor)))); w.styleMask = .borderless; w.isReleasedWhenClosed = false; w.level = .floating
        if let s = NSScreen.main { w.setFrameOrigin(.init(x: s.visibleFrame.midX, y: s.visibleFrame.midY)) }; w.orderFrontRegardless(); try await Task.sleep(for: .seconds(2))
        print("on screen:", w.occlusionState.contains(.visible))
        func watch(_ name: String, _ seconds: Double, every: Double = 1, _ each: (Int) -> Void = { _ in }) async throws {
            let c = spent(), v = server(), t = CACurrentMediaTime(); var n = 0
            while CACurrentMediaTime() - t < seconds { each(n); n += 1; try await Task.sleep(for: .seconds(every)) }
            let d = CACurrentMediaTime() - t; print(String(format: "%@: %.0f s, app %.3f %% of a core, window server (all programs) %.2f %%", name, d, 100 * (spent() - c) / d, 100 * (server() - v) / d)); fflush(stdout)
        }
        // The window server works for every program, so one reading says little: with and without the breath, turn by turn.
        if ProcessInfo.processInfo.arguments.contains("--turns") {
            for i in 1...8 { stage.step = 0; try await Task.sleep(for: .seconds(1)); try await watch("\(i) no face", 10); stage.step = 1; try await Task.sleep(for: .seconds(1)); try await watch("\(i) asleep", 10) }; return
        }
        try await watch("no face", 20)
        stage.step = 1; try await Task.sleep(for: .seconds(2)); try await watch("asleep, breathing", 40)
        try await watch("moving without a rest", 20, every: 0.3) { stage.step = 1 + $0 % 2 }
        stage.step = 1; try await Task.sleep(for: .seconds(2)); w.orderOut(nil); try await Task.sleep(for: .seconds(1)); try await watch("asleep, window closed", 20)
        w.orderFrontRegardless(); try await Task.sleep(for: .seconds(62)); try await watch("asleep, after its last breath", 20)
    }
    static func measureIcon() async throws {
        let item = NSStatusBar.system.statusItem(withLength: MenuBarIcons.width); guard let b = item.button else { return }
        let p = FacePlayer(b); p.show(MotionScenes.icon(working: false)); try await Task.sleep(for: .seconds(4))
        func watch(_ name: String, _ seconds: Double, _ each: (Int) -> Void = { _ in }) async throws {
            let c = spent(), f = p.frames, t = CACurrentMediaTime(); var n = 0
            while CACurrentMediaTime() - t < seconds { each(n); n += 1; try await Task.sleep(for: .seconds(2)) }
            let d = CACurrentMediaTime() - t; print(String(format: "%@: %.0f s, %d pictures, %.4f s of processor, %.3f %% of a core, clock %@", name, d, p.frames - f, spent() - c, 100 * (spent() - c) / d, p.isMoving ? "runs" : "is gone")); fflush(stdout)
        }
        try await watch("at rest", 20)
        p.show(MotionScenes.icon(working: true)); try await Task.sleep(for: .seconds(2))
        try await watch("agents work, the same said every 2 s", 20) { _ in p.show(MotionScenes.icon(working: true)) }
        try await watch("work starts and stops every 2 s", 20) { n in p.show(MotionScenes.icon(working: n % 2 == 1)) }
        try await watch("work starts and stops every 10 s", 60) { n in p.show(MotionScenes.icon(working: n / 5 % 2 == 1)) }
        try await watch("the panel opens and closes every 2 s", 10) { n in p.lookDown(n % 2 == 0) }
        // The row of readings: the same snapshots without it, with it and nothing new, and with a new figure each time.
        let strip = AppRoots.strip(on: item, p), before = strip.drawings()
        strip.off(); strip.next(0); try await watch("no row, a snapshot every 2 s", 30) { n in strip.next(n) }
        strip.on(); strip.next(0); try await watch("a row of 13, nothing new every 2 s", 30) { _ in strip.next(0) }
        try await watch("a row of 13, a new figure every 2 s", 30) { n in strip.next(n) }; print("the row was drawn \(strip.drawings() - before) times")
        NSStatusBar.system.removeStatusItem(item)
    }
}
