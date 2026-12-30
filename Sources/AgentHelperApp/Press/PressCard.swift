import AppKit
import AppUI
import HelperCore

/// `--press card`: the side of a chat in each of its states, light and dark, in the language of this run, read from a real window as VoiceOver reads it. It says of every check whether it holds, and the run ends with 1 when one does not.
/// `tools/press.sh BUILT OUT card` does it in all three languages. This checks the running app, including the pixels of its windows. ChatCardWindowTests launches AppKit in a separate test process for each language.
@MainActor enum PressCard {
    private static var said: [String] = [], good = 0, bad = 0, at = ""
    private static func check(_ holds: Bool, _ what: @autoclosure () -> String) { if holds { good += 1 } else { bad += 1; said.append("NOT  \(at): \(what())") } }

    static func run(into f: URL) async throws -> Never {
        let code = Language.current.code; var words: [String] = []
        // The three languages differ in the headings, so a run that fell back to English would prove nothing.
        let given = arguments.firstIndex(of: "-AppleLanguages").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1].filter { $0.isLetter || $0 == "-" } : nil }
        at = "language"; if let want = ProcessInfo.processInfo.environment["AGENTHELPER_LANGUAGE"] ?? given { check(code == want, "\(want) was asked for and \(code) is shown") }
        for dark in [false, true] { for name in AppRoots.threads {
            guard let l = AppRoots.card(name) else { continue }; let was = (good, bad); at = "\(name), \(dark ? "dark" : "light")"
            let n = await one(l, dark: dark, file: f.appending(path: "card-\(code)-\(name)-\(dark ? "dark" : "light").png")); words.append("\(at): \(n) things read, \(good - was.0) checks hold, \(bad - was.1) do not")
        } }
        let end = "\(code): \(good) checks hold, \(bad) do not"; let text = ([end, ""] + words + (said.isEmpty ? [] : [""] + said)).joined(separator: "\n") + "\n"
        try Data(text.utf8).write(to: f.appending(path: "card-\(code).txt")); print(text); fflush(stdout); exit(bad == 0 ? 0 : 1)
    }

    private static func one(_ l: CardLook, dark: Bool, file: URL) async -> Int {
        let scene = PressScene(name: "card-" + l.name, page: "card") { let made = PressScene.titled(l.view, CGSize(width: l.width, height: 760)); made.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); return made }
        guard let o = await PressMode.open(scene, []) else { check(false, "it could not be opened"); return 0 }
        let w = o.window; var nodes = o.nodes; let first = nodes.count; read(nodes, l.first, l.width, w, "at first")
        await rests(o)
        if let png = PressWatch.picture(UInt32(w.windowNumber), sharp: true).flatMap({ NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }) { try? png.write(to: file) }
        for (i, s) in l.steps.enumerated() {
            guard let b = nodes.first(where: { ["AXButton", "AXLink"].contains($0.role) && ($0.name.contains(s.press) || $0.value.contains(s.press)) }) else { check(false, "no button is called “\(s.press)”"); break }
            check(b.isOn, "“\(s.press)” can not be pressed")
            // As VoiceOver presses it, and not from inside the call that asks.
            DispatchQueue.main.async { _ = PressTree.press(b) }; try? await Task.sleep(for: .milliseconds(350)); nodes = await settled(); read(nodes, s.then, l.width, w, "after press \(i + 1)")
        }
        withExtendedLifetime(l.held) {}; await PressMode.close(o); return first
    }
    /// A page can still move in: it is read until it is twice the same.
    private static func settled() async -> [PressNode] {
        var last: [String] = [], out: [PressNode] = []
        for _ in 0..<40 { try? await Task.sleep(for: .milliseconds(80)); out = PressTree.read(); let now = out.map(\.spoken); if now == last { break }; last = now }
        return out
    }
    /// What is there and what is not, that nothing is wider than the page or lies beside it, and that no text ends in dots.
    private static func read(_ nodes: [PressNode], _ r: CardReading, _ width: CGFloat, _ w: NSWindow, _ when: String) {
        let all = nodes.filter { $0.role != "AXScrollBar" && !$0.ups.contains("AXScrollBar") }, words = all.flatMap { [$0.name, $0.value] }.filter { !$0.isEmpty }, set = Set(words)
        for x in r.says { check(set.contains(x), "\(when), “\(x)” is not read") }
        for x in r.holds { check(words.contains { $0.contains(x) }, "\(when), nothing holds “\(x)”") }
        for x in r.never { check(!set.contains(x), "\(when), “\(x)” is read") }
        for x in r.nowhere { let n = all.first { ($0.name + $0.value).contains(x) && !$0.ups.isEmpty }; check(n == nil, "\(when), “\(x)” stands in “\(n.map { $0.name.isEmpty ? $0.value : $0.name } ?? "")”") }
        for n in all where !(n.name + n.value).isEmpty && !n.ups.isEmpty {
            let f = n.frame, name = "“\((n.name.isEmpty ? n.value : n.name).prefix(60))” (\(n.role.dropFirst(2)))"
            check(f.height.isFinite && f.height > 0 && f.width > 0 && f.width <= width + 1, "\(when), \(name) is \(Int(f.width)) by \(Int(f.height)) on a page of \(Int(width))")
            check(f.minX >= n.owner.minX - 1 && f.maxX <= n.owner.maxX + 1, "\(when), \(name) goes past the side of the page")
        }
        // The window has a fixed size. The document it scrolls can still be too wide.
        let page = w.contentView.flatMap(scroller)?.documentView?.frame.size ?? .zero; check(page.height.isFinite && page.height > 0 && page.width > 0 && page.width <= width + 1, "\(when), the page is \(Int(page.width)) by \(Int(page.height)) in \(Int(width))")
        let cut = PressEye.cut(w, nodes); check(cut.isEmpty, "\(when), cut off: \(cut.map(\.shown).joined(separator: ", "))")
    }
    private static func scroller(_ v: NSView) -> NSScrollView? { (v as? NSScrollView) ?? v.subviews.lazy.compactMap(scroller).first }
    /// Left alone, neither its picture nor what is read in it changes. The scroll bar that macOS shows at first goes away by itself, and that is waited for.
    private static func rests(_ o: PressMode.Opened) async {
        // Recognition blocks AppKit, so the watcher can report a quiet window
        // before the scroll bar has even started to fade. Wait for the actual
        // full-resolution pixels and the accessibility tree to settle together.
        // AppKit can add the scroll bar group after the first quiet picture.
        let start = PressWatch.now()
        var was = pixels(o.window), words = PressTree.read().map(\.spoken), since = start
        while PressWatch.now() - start < 6 {
            try? await Task.sleep(for: .milliseconds(100))
            let next = pixels(o.window), reading = PressTree.read().map(\.spoken)
            if next != was || reading != words { was = next; words = reading; since = PressWatch.now() }
            if PressWatch.now() - start >= 1.5, PressWatch.now() - since >= 0.8, o.watch.quiet >= 0.8 { break }
        }
        check(PressWatch.now() - since >= 0.8 && o.watch.quiet >= 0.8, "left alone for 6 s, it never comes to rest")
        check(was != nil, "the window has no picture")
        for i in 1...6 { try? await Task.sleep(for: .milliseconds(173)); check(pixels(o.window) == was, "left alone, its picture is another one after \(i * 173) ms") }
        check(PressTree.read().map(\.spoken) == words, "left alone, it reads differently")
    }
    private static func pixels(_ w: NSWindow) -> Data? { PressWatch.picture(UInt32(w.windowNumber), sharp: true)?.dataProvider?.data as Data? }
}
