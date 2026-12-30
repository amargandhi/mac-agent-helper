import AppKit
import SwiftUI
import Testing
@testable import AppUI
@testable import HelperCore

/// The limit graph as it was beside the one of today, and an account's movement turned round half way. A trial for looking at, not a check: it writes pictures and figures and runs
/// the scripts in "run", so it only starts when AGENTHELPER_SIDE names its folder. "lang" in it says the language.
private let side = URL(filePath: ProcessInfo.processInfo.environment["AGENTHELPER_SIDE"] ?? "/dev/null")
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["AGENTHELPER_SIDE"] != nil)) struct CalmSideTests {
    @MainActor @Observable fileprivate final class Shown { var isOn = false }
    private final class Window: NSWindow { override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect } }
    private static let lang: String = {
        let l = (try? String(contentsOf: side.appending(path: "lang"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "en-GB"
        setenv("AGENTHELPER_LANGUAGE", l, 1); return l
    }()
    private func shot(_ w: NSWindow) throws -> NSBitmapImageRep {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        w.displayIfNeeded(); CATransaction.flush()
        if let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), let i = unsafeBitCast(f, to: Capture.self)(.null, 1 << 3, UInt32(w.windowNumber), 1) { return NSBitmapImageRep(cgImage: i.takeRetainedValue()) }
        let v = w.contentView!, r = try #require(v.bitmapImageRepForCachingDisplay(in: v.bounds)); v.cacheDisplay(in: v.bounds, to: r); return r
    }
    /// How many points of the two pictures differ by more than a hair, and by how much at most.
    private func apart(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> String {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh else { return "sizes \(a.pixelsWide)x\(a.pixelsHigh) and \(b.pixelsWide)x\(b.pixelsHigh)" }
        var n = 0, most = 0.0, box = NSRect.null
        for y in 0..<a.pixelsHigh { for x in 0..<a.pixelsWide {
            guard let p = a.colorAt(x: x, y: y), let q = b.colorAt(x: x, y: y) else { continue }; let d = max(abs(p.redComponent - q.redComponent), abs(p.greenComponent - q.greenComponent), abs(p.blueComponent - q.blueComponent))
            if d > 0.02 { n += 1; most = max(most, d); box = box.union(.init(x: x, y: y, width: 1, height: 1)) }
        } }
        return n == 0 ? "the same" : "\(n) points differ, at most \(String(format: "%.2f", most)), in \(box)"
    }
    /// What VoiceOver goes through, in its order.
    private func spoken(_ v: NSView) -> [String] {
        var out: [String] = []
        func go(_ x: Any, _ deep: Int) {
            guard deep < 30, let a = x as? any NSAccessibilityProtocol else { return }
            let r = a.accessibilityRole()?.rawValue ?? "-", l = a.accessibilityLabel() ?? "", val = a.accessibilityValue().map { "\($0)" } ?? "", f = a.accessibilityFrame()
            out.append(String(repeating: "  ", count: deep) + "\(r) label=\(l) value=\(val) at \(Int(f.minX + 20000)) \(Int(f.minY + 20000)) \(Int(f.width))x\(Int(f.height))")
            for c in a.accessibilityChildren() ?? [] { go(c, deep + 1) }
        }
        go(v, 0); return out
    }
    @Test func limitGraph() async throws {
        _ = Self.lang; _ = NSApplication.shared; var report: [String] = []
        for dark in [false, true] { for (k, quiet, small, left, caption) in [(0, false, false, false, "Personal"), (1, true, false, false, ""), (2, true, false, true, F.percent(50)), (3, false, true, true, "Personal")] { for x in [nil, 0.12, 0.45] as [Double?] {
            var pics: [NSBitmapImageRep] = [], words: [[String]] = []
            for old in [true, false] {
                let c = ChartCursor(), points = (0...10).map { UnitPoint2(x: Double($0) / 14, y: Double($0) / 20) }, id = "side.\(UUID().uuidString)", percent = { (v: Double) in F.percent((left ? 1 - v : v) * 100) }, time = { (v: Double) in PanelWords.when(Date(timeIntervalSince1970: 1_798_300_800 + v * 7 * 86400), now: Date(timeIntervalSince1970: 1_798_344_000)) }
                let title = say("Accounts.unused", F.percent(43)), v = old ? AnyView(OldLimitLine(id: id, title: title, caption: caption, colour: .orange, points: points, forecast: .init(x: 1, y: 0.7), value: percent(0.5), start: time(0), reset: time(1), spoken: "", isLeft: left, isQuiet: quiet, isSmall: small, name: "Personal", percent: percent, time: time, cursor: c))
                    : AnyView(LimitLine(id: id, title: title, caption: caption, colour: .orange, points: points, forecast: .init(x: 1, y: 0.7), value: percent(0.5), start: time(0), reset: time(1), spoken: "", isLeft: left, isQuiet: quiet, isSmall: small, name: "Personal", percent: percent, time: time, cursor: c))
                let w = Window(contentRect: .init(x: -20000, y: -20000, width: 460, height: 230), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let h = NSHostingView(rootView: v.padding(24).frame(width: 460, height: 230, alignment: .top).background(Look.ground)); h.sizingOptions = []; w.contentView = h; w.setFrameOrigin(.init(x: -20000, y: -20000)); w.orderFrontRegardless(); defer { w.close() }
                try await Task.sleep(for: .milliseconds(1400)); c.preview = x; try await Task.sleep(for: .milliseconds(700))
                let p = try shot(w); pics.append(p); words.append(spoken(h)); try p.representation(using: .png, properties: [:])!.write(to: side.appending(path: "limit-\(k)-\(x.map { "\(Int($0 * 100))" } ?? "rest")-\(dark ? "dark" : "light")-\(Self.lang)-\(old ? "old" : "new").png"))
            }
            report.append("kind \(k) \(dark ? "dark" : "light") at \(x.map { "\($0)" } ?? "rest"): picture \(apart(pics[0], pics[1])); spoken \(words[0] == words[1] ? "the same, \(words[0].count) lines" : "DIFFERS")")
            if !dark, x == nil || words[0] != words[1] { report += ["  old"] + words[0].map { "    " + $0 } + ["  new"] + words[1].map { "    " + $0 } }
        } } }
        try report.joined(separator: "\n").write(to: side.appending(path: "limit-\(Self.lang).txt"), atomically: true, encoding: .utf8)
    }
    /// The real panel, an account opened with its card made ahead and without: the same picture once it is still, and the same words.
    @Test func openedAccount() async throws {
        _ = Self.lang; _ = NSApplication.shared; await ProviderIcons.shared.prepare(); var report: [String] = []
        for dark in [false, true] {
            var pics: [NSBitmapImageRep] = [], words: [[String]] = []
            for ahead in [false, true] {
                ChartOpening.windowOpens(); let s = PanelPreview.byAccount.store; s.settle(); s.willOpen()
                let w = Window(contentRect: .init(x: -20000, y: -20000, width: s.width, height: 900), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let h = NSHostingView(rootView: PanelRoot(store: s).frame(height: 900, alignment: .top).background(Look.ground)); h.sizingOptions = []; w.contentView = h; w.setFrameOrigin(.init(x: -20000, y: -20000)); w.orderFrontRegardless(); defer { s.didClose(); w.close() }
                try await Task.sleep(for: .milliseconds(700)); let shut = spoken(h); if ahead { AppRoots.rest(on: s) }; try await Task.sleep(for: .milliseconds(500)); let ready = spoken(h)
                report.append("\(dark ? "dark" : "light") \(ahead ? "made ahead" : "as before"): before it opens the spoken order is \(shut == ready ? "untouched" : "CHANGED")")
                AppRoots.openFirst(s); try await Task.sleep(for: .milliseconds(2500)); let p = try shot(w); pics.append(p); words.append(spoken(h))
                try p.representation(using: .png, properties: [:])!.write(to: side.appending(path: "opened-\(dark ? "dark" : "light")-\(Self.lang)-\(ahead ? "ahead" : "before").png"))
            }
            report.append("\(dark ? "dark" : "light"): picture \(apart(pics[0], pics[1])); spoken \(words[0] == words[1] ? "the same, \(words[0].count) lines" : "DIFFERS")"); if words[0] != words[1] || !dark { report += ["  before"] + words[0].map { "    " + $0 } + ["  ahead"] + words[1].map { "    " + $0 } }
        }
        try report.joined(separator: "\n").write(to: side.appending(path: "opened-\(Self.lang).txt"), atomically: true, encoding: .utf8)
    }
    /// The figures and the pictures of the two apps, in the turn of this run: each script in "side/run" once, one after the other.
    @Test func scripts() async throws {
        for f in ((try? FileManager.default.contentsOfDirectory(at: side.appending(path: "run"), includingPropertiesForKeys: nil)) ?? []).sorted(by: { $0.path < $1.path }) where f.pathExtension == "sh" {
            let p = Process(), out = side.appending(path: "run/" + f.deletingPathExtension().lastPathComponent + ".out"); FileManager.default.createFile(atPath: out.path, contents: nil); let h = try FileHandle(forWritingTo: out)
            p.executableURL = URL(filePath: "/bin/zsh"); p.arguments = [f.path]; p.standardOutput = h; p.standardError = h; try p.run(); while p.isRunning { try await Task.sleep(for: .milliseconds(200)) }
            try FileManager.default.moveItem(at: f, to: f.appendingPathExtension("done"))
        }
    }
    /// Opened, turned round half way, opened again: with the card made ahead and without, each in its own window, in one movement.
    @Test func reversedHalfWay() async throws {
        struct Card: View { let on: Shown, ahead: Ahead?; var body: some View { VStack(spacing: 0) { Unfolds(isOpen: on.isOn, ahead: ahead) { VStack(alignment: .leading) { ForEach(0..<12, id: \.self) { Text("Line \($0)") } } }; Color.clear.frame(height: 1) }.frame(width: 300).fixedSize() } }
        let on = Shown(), ahead = Ahead(); ahead.set(true)
        let views = [NSHostingView(rootView: Card(on: on, ahead: nil)), NSHostingView(rootView: Card(on: on, ahead: ahead))]
        let ws = views.map { v in let w = Window(contentRect: .init(x: -20000, y: -20000, width: 300, height: 400), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.contentView = v; w.setFrameOrigin(.init(x: -20000, y: -20000)); w.orderFrontRegardless(); return w }; defer { ws.forEach { $0.close() } }
        try await Task.sleep(for: .milliseconds(400)); var out: [String] = []; let clock = ContinuousClock(), start = clock.now; var acts: [(Double, Bool)] = [(0, true), (130, false), (240, true), (900, false), (1010, true)]
        while start.duration(to: clock.now) < .milliseconds(1700) {
            let t = start.duration(to: clock.now) / .milliseconds(1); if let a = acts.first, t >= a.0 { acts.removeFirst(); Motion.run(Motion.move) { on.isOn = a.1 }; out.append("-- \(a.1 ? "opens" : "closes")") }
            for v in views { v.layoutSubtreeIfNeeded() }; out.append(String(format: "%5.0f ms  without %6.1f  ahead %6.1f", t, views[0].fittingSize.height, views[1].fittingSize.height)); try await Task.sleep(for: .milliseconds(8))
        }
        try out.joined(separator: "\n").write(to: side.appending(path: "reversed.txt"), atomically: true, encoding: .utf8)
    }
}
