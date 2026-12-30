import AppKit
import AppUI
import HelperCore

/// Hidden `--render FOLDER --press [name]`: finds every control of every page, panel, Settings tab, sheet, popover and menu, presses each from a fresh screen with made-up data, and writes down what happened.
/// Presses and keys go through this program's own event queue to windows away from the screen, so nobody's pointer or keys are used. Nothing leaves the program: see PressOutside.
/// `--press list` only lists and looks, `small` does it in the smallest main window. `--press report` joins what several runs wrote. Runs with one FOLDER share the work. tools/press.sh does all of it.
/// `--press read NAME` writes down what VoiceOver reads there, see PressRead. `--press card` checks the side of a chat, see PressCard.
@MainActor enum PressMode {
    struct Row: Codable {
        var scene = "", page = "", path: [String] = [], role = "", name = "", value = "", help = "", x = 0, y = 0, width = 0, height = 0, enabled = true, way = "click", key: String?
        var did: [String] = [], first: Double?, settled: Double?, hang: Double?, before: String?, after: String?, note: String?, faults: [String] = []
    }
    private static var folder: URL!, rows: [Row] = [], done: Set<String> = [], isListing = false, isReading = false
    private static var words: [String] { arguments.firstIndex(of: "--press").map { i in Array(arguments[(i + 1)...].prefix { !$0.hasPrefix("-") }) } ?? [] }
    static func corner(_ size: CGSize) -> NSPoint { .init(x: -20000, y: -20000) }

    static func run(into f: URL) async throws {
        folder = f; if words.first == "report" { return try PressReport.write(f) }
        if words.first == "slow" { PressKeys.start(); PressOutside.start(); PressTree.wake(); guardTime(); return try await again() }
        if words.first == "card" { begin(); try await PressCard.run(into: f) }
        isReading = words.contains("read"); isListing = isReading || words.contains("list"); PressScene.isSmall = words.contains("small"); let begins = words.filter { !["list", "small", "read"].contains($0) }
        for d in ["claims", "rows", "pictures"] { try FileManager.default.createDirectory(at: f.appending(path: d), withIntermediateDirectories: true) }
        begin()
        let all = PressScene.all.filter { s in begins.isEmpty || begins.contains { s.name.hasPrefix($0) || s.page.hasPrefix($0) } }
        var pages: [String] = []; for s in all where !pages.contains(s.page) { pages.append(s.page) }
        for p in pages {
            // One run takes a whole page, because it knows which of its controls were pressed.
            done = []; rows = []; beat = PressWatch.now(); var scenes = all.filter { $0.page == p }; let first = scenes.first?.name
            if !claim(p) {
                guard let was = left(p) else { continue }; done = Set(was); rows = (try? JSONDecoder().decode([Row].self, from: Data(contentsOf: folder.appending(path: "rows/\(p).json")))) ?? []
                if let last = was.last { rows.append(Row(scene: rows.last?.scene ?? "", page: p, name: last, note: "the run ended here", faults: ["the run ended here"])) }
                if let at = scenes.lastIndex(where: { s in rows.contains { $0.scene == s.name } }) { scenes.removeFirst(at) }; print("goes on with", p, scenes.first?.name ?? "")
            }
            for s in scenes { await screen(s, isFirst: s.name == first && !rows.contains { $0.way == "Tab" }); try keep(p) }
            write(p, "finished"); print("done", p, rows.count); fflush(stdout)
        }
        if begins.isEmpty || begins.contains(where: "menu-bar".hasPrefix), !isListing, claim("menu-bar") { rows = []; await menuBar(); try keep("menu-bar") }
    }
    /// macOS makes the tree of a program that has a menu.
    private static func begin() {
        PressKeys.start(); PressOutside.start(); PressTree.wake(); guardTime()
        NSApp.mainMenu = MainMenu.make(target: Asked.shared, settings: #selector(Asked.settings), dashboard: #selector(Asked.dashboard), about: #selector(Asked.about), view: ViewMenu(.preview(), isFront: { true }, isOpen: { true }) { PressOutside.note("opens the main window") })
    }
    /// The file of a page says who presses it, and one line for each thing that was begun, so another run can go on where one ended.
    private static func claim(_ p: String) -> Bool { let fd = Darwin.open(folder.appending(path: "claims/\(p)").path, O_CREAT | O_EXCL | O_WRONLY, 0o644); if fd >= 0 { Darwin.close(fd); write(p, "\(getpid())") }; return fd >= 0 }
    private static func write(_ p: String, _ line: String) { if let f = FileHandle(forWritingAtPath: folder.appending(path: "claims/\(p)").path) { f.seekToEndOfFile(); f.write(Data((line.replacing("\n", with: " ") + "\n").utf8)); try? f.close() } }
    /// What was begun of a page whose run is gone. nil while somebody still presses it, or when it was finished.
    private static func left(_ p: String) -> [String]? {
        guard !isListing, let t = try? String(contentsOf: folder.appending(path: "claims/\(p)"), encoding: .utf8) else { return nil }; let lines = t.split(separator: "\n").map(String.init)
        guard lines.last != "finished", let who = lines.last(where: { Int32($0) != nil }).flatMap({ Int32($0) }), kill(who, 0) != 0 else { return nil }
        let n = lines.count { Int32($0) != nil }, fd = Darwin.open(folder.appending(path: "claims/\(p).again-\(n)").path, O_CREAT | O_EXCL | O_WRONLY, 0o644); guard fd >= 0 else { return nil }; Darwin.close(fd)
        write(p, "\(getpid())"); return lines.filter { Int32($0) == nil }
    }
    private static func keep(_ p: String) throws { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; try e.encode(rows).write(to: folder.appending(path: "rows/\(p).json"), options: .atomic) }
    /// A press that never comes back ends this run, and says which one it was. tools/press.sh starts another for the rest.
    nonisolated(unsafe) private static var now: (scene: String, path: [String]) = ("", []), beat = PressWatch.now()
    private static func guardTime() {
        let to = folder!, t = Thread { while true { sleep(5)
            guard PressWatch.now() - beat > 120 else { continue }
            let stuck = "\(now.scene) \(now.path.joined(separator: " > "))"; print("STUCK", stuck); fflush(stdout); try? Data(stuck.utf8).write(to: to.appending(path: "rows/stuck-\(getpid()).txt")); _exit(3)
        } }; t.start()
    }

    // MARK: One screen

    private static func screen(_ s: PressScene, isFirst: Bool) async {
        guard let o = await open(s, []) else { return note(Row(scene: s.name, page: s.page, note: "could not be opened", faults: ["not opened"])) }
        let before = shot(o.window, s.name), nodes = o.nodes
        if isReading { do { try PressRead.write(s, nodes, cut: PressEye.cut(o.window, nodes), into: folder) } catch { print("not written:", s.name, error) }; return await close(o) }
        look(nodes, s, [], nil, before)
        rows += PressEye.cut(o.window, nodes).map { Row(scene: s.name, page: s.page, role: "text", name: $0.shown, before: before, note: $0.whole, faults: ["cut-off text"]) }
        await close(o)
        await each(nodes, s, [], before)
        if isFirst || ["window-overview", "panel-by-account", "panel-busy"].contains(s.name) { await keys(s) }
    }
    /// What is wrong before anything is pressed.
    private static func look(_ nodes: [PressNode], _ s: PressScene, _ path: [String], _ within: CGRect?, _ before: String?) {
        let all = nodes.filter { $0.isPressed && (within == nil || $0.owner == within) && !($0.role == "AXRow" && $0.frame.height < 1) }
        for n in all where !n.isSidebar || s.name == "window-overview" {
            var r = row(n, s, path); r.before = before; r.way = "look"
            if n.name.trimmingCharacters(in: .whitespaces).isEmpty { r.faults.append(n.value.isEmpty && n.help.isEmpty ? "no name" : "no name, only \(n.value.isEmpty ? "a tooltip" : "a value")") }
            let same = all.filter { $0.role == n.role && $0.name == n.name && !n.name.isEmpty && $0.role != "AXRow" }; if same.count > 1, n.place == same[0].place { r.faults.append("same name \(same.count) times") }
            if !["AXRow", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXSlider", "AXIncrementor", "AXTextField", "AXDisclosureTriangle"].contains(n.role), min(n.frame.width, n.frame.height) < 24 { r.faults.append("target \(Int(n.frame.width)) by \(Int(n.frame.height))") }
            if let c = n.clip { if n.frame.minX < c.minX - 2 || n.frame.maxX > c.maxX + 2 { r.faults.append("goes past the side of its list by \(Int(max(c.minX - n.frame.minX, n.frame.maxX - c.maxX)))") } }
            else if !n.owner.insetBy(dx: -2, dy: -2).contains(n.frame), n.frame.width > 0 { r.faults.append("off the window") }
            if n.frame.width < 1 || n.frame.height < 1 { r.faults.append("has no size") }
            if isListing || !r.faults.isEmpty { note(r) }
        }
    }
    private static func row(_ n: PressNode, _ s: PressScene, _ path: [String]) -> Row {
        Row(scene: s.name, page: s.page, path: path, role: String(n.role.dropFirst(2)), name: n.name, value: String(n.value.prefix(80)), help: n.help, x: Int(n.frame.minX - n.owner.minX), y: Int(n.frame.minY - n.owner.minY), width: Int(n.frame.width), height: Int(n.frame.height), enabled: n.isOn, key: n.key)
    }
    private static func note(_ r: Row) {
        rows.append(r); guard r.way != "look" else { return }; try? keep(r.page)
        print(String(format: "%6.1f", PressWatch.now() - start), r.scene, (r.path + [r.name]).joined(separator: " > ").prefix(120), r.way, r.faults.isEmpty ? "" : "NOT: " + r.faults.joined(separator: "; ")); fflush(stdout)
    }
    private static let start = PressWatch.now()

    /// Presses everything in this list that was not pressed on this page before.
    private static func each(_ nodes: [PressNode], _ s: PressScene, _ path: [String], _ before: String?) async {
        guard !isListing else { return }
        // Of a long list of the same thing, the first, the second and the last.
        func like(_ n: PressNode) -> String { "\(n.role) \(Int(n.frame.minX / 6)) \(Int(n.frame.height / 6))" }
        let all = nodes.filter { $0.isPressed && $0.frame.height >= 1 }, many = Dictionary(grouping: all, by: like).filter { $0.value.count > 12 && !$0.value[0].isSidebar }.mapValues { v in Set([v[0].key, v[1].key, v[v.count - 1].key]) }
        for n in all {
            if n.isSidebar, s.name != "window-overview" { continue }
            if n.role == "AXRow", all.contains(where: { $0.role != "AXRow" && $0.name == n.name && n.frame.contains($0.frame) }) { continue }      // the button in it is the thing
            let id = "\(path.joined(separator: ">"))|\(n.role)|\(n.name)|\(n.ups.contains("AXToolbar"))|\(n.isOn)"; guard n.place < 3, done.insert(id).inserted else { continue }; write(s.page, id)
            var r = row(n, s, path); r.before = before
            guard n.isOn else { r.way = "off"; r.note = "switched off"; note(r); continue }
            if let m = many[like(n)], !m.contains(n.key) { r.way = "skipped"; r.note = "one of \(all.count { like($0) == like(n) }) alike"; note(r); continue }
            await press(n, s, path, r)
        }
    }

    // MARK: One press

    struct Opened { let window: NSWindow, held: Any, watch: PressWatch; var nodes: [PressNode] }
    static func open(_ s: PressScene, _ path: [String]) async -> Opened? {
        beat = PressWatch.now(); now = (s.name, path)
        if ProcessInfo.processInfo.processName.hasPrefix("AgentHelperPress") { UserDefaults.standard.removePersistentDomain(forName: ProcessInfo.processInfo.processName) }
        PressKeys.forget(); AppRoots.stopRenaming(); AppRoots.showSettings(tab: "general"); PressOutside.forget(); PressOutside.forgetMenus(); PressOutside.picking = nil
        guard let (w, held) = s.make() else { return nil }
        let watch = PressWatch(w); await rest(150); _ = PressTree.read(); await settle(watch, least: 0.12, most: 1.5)
        var o = Opened(window: w, held: held, watch: watch, nodes: PressTree.read())
        if o.nodes.count(where: { $0.owner == o.nodes.first?.owner }) < 4 { await rest(300); o.nodes = PressTree.read() }      // the tree is only made once somebody asked
        // On a busy Mac the first picture can come late, and a toolbar moves in: only a screen at rest is pressed.
        for _ in 0..<12 { let was = o.nodes.map(\.frame), blank = watch.isBlank; await rest(blank ? 200 : 90); await settle(watch, least: 0.1, most: 1); o.nodes = PressTree.read(); if !blank, o.nodes.map(\.frame) == was { break } }
        for p in path {
            if p.hasPrefix("menu:") { continue }
            guard let n = o.nodes.first(where: { $0.key == p }) else { await close(o); return nil }
            await bring(n, &o); guard let at = o.nodes.first(where: { $0.key == p }) else { await close(o); return nil }
            click(at); await rest(350); await settle(watch, least: 0.15, most: 1.2); o.nodes = PressTree.read()
        }
        return o
    }
    static func close(_ o: Opened) async {
        o.watch.stop(); withExtendedLifetime(o.held) {}
        for w in NSApp.windows.reversed() where w.isVisible || w === o.window { if let p = w.sheetParent { p.endSheet(w) }; w.delegate = nil; w.isReleasedWhenClosed = false; w.orderOut(nil); w.close() }
        AppRoots.stopRenaming(); await rest(30)
    }
    private static func rest(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    static func settle(_ w: PressWatch, least: Double, most: Double) async { let end = PressWatch.now() + most; while w.quiet < least, PressWatch.now() < end { await rest(15) } }
    /// Scrolls until it can be seen.
    private static func bring(_ n: PressNode, _ o: inout Opened) async {
        guard let c = n.clip, !c.insetBy(dx: 0, dy: 4).contains(CGPoint(x: min(max(n.frame.midX, c.minX), c.maxX), y: n.frame.midY)) else { return }
        PressTree.show(n); await rest(120); o.nodes = PressTree.read()
        guard let m = o.nodes.first(where: { $0.key == n.key }), let c = m.clip, !(c.minY + 6...max(c.minY + 6, c.maxY - 6)).contains(m.frame.midY), let host = window(of: m) else { return }
        // VoiceOver's own way did not scroll it, so the list it stands in is moved by hand.
        func far(_ v: NSScrollView) -> CGFloat { let f = v.convert(v.bounds, to: nil), x = f.minX + host.frame.minX; return abs(x - c.minX) + abs(f.width - c.width) + abs(f.height - c.height) }
        guard let v = host.contentView.map(scrollers)?.min(by: { far($0) < far($1) }), let d = v.documentView else { return }
        let by = m.frame.midY - c.midY, y = v.contentView.bounds.minY + (d.isFlipped ? by : -by), top = -v.contentInsets.top
        v.contentView.scroll(to: .init(x: v.contentView.bounds.minX, y: min(max(top, y), max(top, d.frame.height - v.contentView.bounds.height + v.contentInsets.bottom)))); v.reflectScrolledClipView(v.contentView); await rest(180); o.nodes = PressTree.read()
    }
    private static func scrollers(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrollers) }
    private static var top: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }
    /// Which window a thing stands in: the one whose edges are nearest to its own.
    private static func window(of n: PressNode) -> NSWindow? {
        let f = NSRect(x: n.owner.minX, y: top - n.owner.maxY, width: n.owner.width, height: n.owner.height)
        func far(_ w: NSWindow) -> CGFloat { abs(w.frame.minX - f.minX) + abs(w.frame.maxX - f.maxX) + abs(w.frame.minY - f.minY) + abs(w.frame.maxY - f.maxY) }
        return NSApp.windows.filter(\.isVisible).min { far($0) < far($1) }
    }
    /// The middle of a control. Of a long one only the part that can be seen.
    private static func point(_ n: PressNode, x: CGFloat = 0.5, y: CGFloat = 0.5) -> CGPoint { let f = n.clip.map { n.frame.intersection($0) }.flatMap { $0.isNull || $0.isEmpty ? nil : $0 } ?? n.frame; return .init(x: f.minX + f.width * x, y: f.minY + f.height * y) }
    private static func click(_ n: PressNode, at p: CGPoint? = nil, right: Bool = false) {
        guard let w = window(of: n) else { return }
        let q = p ?? point(n, x: n.role == "AXRow" ? min(0.5, 60 / max(n.frame.width, 1)) : n.role == "AXSlider" ? 0.8 : 0.5), at = NSPoint(x: q.x - w.frame.minX, y: top - q.y - w.frame.minY)
        for t in right ? [NSEvent.EventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] { if let e = NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: PressWatch.now(), windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) } }
    }
    static func key(_ code: UInt16, _ s: String, _ flags: NSEvent.ModifierFlags = []) {
        for t in [NSEvent.EventType.keyDown, .keyUp] { if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: flags, timestamp: PressWatch.now(), windowNumber: PressKeys.window?.windowNumber ?? 0, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) } }
    }

    /// Everything that can be seen of a press, however it was made.
    private struct Seen { var did: [String] = [], first: Double?, settled: Double?, hang = 0.0, after: String?, nodes: [PressNode] = [], new: [NSWindow] = [], menu: NSMenu? }
    private static func seen(_ o: Opened, _ picture: String, _ act: () -> Void) async -> Seen {
        let was = o.nodes, wins = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber)), titles = o.window.title, focus = PressTree.focused(o.nodes)
        PressOutside.forget(); PressOutside.forgetMenus(); o.watch.press(); let t0 = PressWatch.now(); act()
        var opened: Double?; repeat { await rest(8); if opened == nil, NSApp.windows.contains(where: { $0.isVisible && !wins.contains($0.windowNumber) }) { opened = PressWatch.now() - t0 } } while PressWatch.now() - t0 < 0.35 || o.watch.quiet < 0.18 && PressWatch.now() - t0 < 2 || opened == nil && PressWatch.now() - t0 < 1.6 && PressOutside.menus.isEmpty && PressOutside.heard.isEmpty && o.watch.result.first == nil      // it may answer late
        let r = o.watch.result; var s = Seen(); s.hang = r.hang; s.settled = r.latest; s.nodes = PressTree.read(); s.menu = PressOutside.menus.first?.menu
        s.first = ([r.first, opened, PressOutside.menus.first.map { $0.at - t0 }] + PressOutside.heard.map { $0.at - t0 }).compactMap(\.self).filter { $0 >= 0 }.min()
        s.new = NSApp.windows.filter { $0.isVisible && !wins.contains($0.windowNumber) }
        for w in s.new { let role = s.nodes.first { ["AXWindow", "AXSheet", "AXPopover", "AXDialog"].contains($0.role) && window(of: $0) === w }?.role ?? ""; s.did.append(w.isSheet || role == "AXSheet" ? "opens a sheet" : role == "AXPopover" || "\(type(of: w))".contains("Popover") ? "opens a popover" : "opens a window: \(w.title.isEmpty ? "\(type(of: w))" : w.title)") }
        if !o.window.isVisible { s.did.append("closes the window") }
        if let m = s.menu { s.did.append("opens a menu of \(m.items.count { !$0.isSeparatorItem })") }
        s.did += PressOutside.heard.map(\.what)
        if o.window.title != titles { s.did.append("goes to “\(o.window.title)”") }
        // What VoiceOver would find changed.
        let a = Dictionary(was.map { ($0.key, $0) }) { x, _ in x }, b = Dictionary(s.nodes.map { ($0.key, $0) }) { x, _ in x }
        for (k, n) in b.sorted(by: { $0.value.place < $1.value.place }) { if let m = a[k], !(n.name.isEmpty && ["AXStaticText", "AXCell", "AXImage", "AXHeading"].contains(n.role)), (m.value, m.isChosen, m.isOn) != (n.value, n.isChosen, n.isOn), s.did.count < 9 { s.did.append("“\((n.name.isEmpty ? n.role : n.name).prefix(40))” \(m.isOn != n.isOn ? n.isOn ? "is switched on" : "is switched off" : m.isChosen != n.isChosen ? n.isChosen ? "is chosen" : "is no longer chosen" : "\(m.value.prefix(24)) > \(n.value.prefix(24))")") } }
        let came = s.nodes.filter { a[$0.key] == nil && !($0.name + $0.value).isEmpty }, went = was.filter { b[$0.key] == nil && !($0.name + $0.value).isEmpty }
        if !came.isEmpty { s.did.append("\(came.count) things came: " + came.prefix(3).map { "“\(($0.name.isEmpty ? $0.value : $0.name).prefix(36))”" }.joined(separator: ", ")) }
        if !went.isEmpty { s.did.append("\(went.count) things went") }
        let isNew = s.did.allSatisfy { $0.hasPrefix("opens a menu of") }
        if isNew, was.map(\.spoken) != s.nodes.map(\.spoken) { s.did.append("things moved") }
        if isNew, s.did.last != "things moved", r.isOther { s.did.append("only the picture changed") }
        let f = PressTree.focused(s.nodes); if s.did.isEmpty, f?.key != focus?.key, let f { s.did.append("the keys go to “\(f.name.isEmpty ? f.role : f.name)”") }
        if !s.did.isEmpty { s.after = shot(o.window, picture); if let w = s.new.first { _ = shot(w, picture + "-new") } }
        return s
    }
    private static func put(_ s: Seen, in r: inout Row) {
        r.did = s.did; r.first = s.first.map { ($0 * 1000).rounded() }; r.settled = s.settled.map { ($0 * 1000).rounded() }; r.hang = (s.hang * 1000).rounded(); r.after = s.after
        if s.hang > 0.05, s.menu == nil { r.faults.append("main thread held for \(Int(s.hang * 1000)) ms") }
        if let f = s.first, f > 0.1 { r.faults.append("first change after \(Int(f * 1000)) ms") }
    }
    private static let gone = #/asks: [^ ]*(delete|remove|forget|clear|erase|sign-out|stop)|action="?(clear|delete|remove|forget|archive|erase)/#
    private static func press(_ n: PressNode, _ s: PressScene, _ path: [String], _ base: Row, isSecond: Bool = false) async {
        var r = base; guard var o = await open(s, path) else { r.faults.append("could not be reached again"); return note(r) }
        await bring(n, &o); guard let at = o.nodes.first(where: { $0.key == n.key }) else { r.faults.append("not there in a fresh window"); note(r); return await close(o) }
        let picture = name(s.name, path + [n.key]); now = (s.name, path + [n.key])
        var got = await seen(o, picture) { click(at) }
        if got.did.isEmpty {
            // Did the pointer miss it, or does it do nothing at all?
            if n.isChosen || ["AXRadioButton", "AXRow"].contains(n.role) && n.value == "1" || n.ups.contains("AXToolbar") && n.name == o.window.title { r.note = "chosen already" }
            else if n.actions.contains("AXPress") {
                o.nodes = PressTree.read(); let m = o.nodes.first { $0.key == n.key }; got = await seen(o, picture) { if let m { DispatchQueue.main.async { _ = PressTree.press(m) } } }
                r.faults.append(got.did.isEmpty ? "nothing happens" : "a click in its middle does nothing, but VoiceOver’s press does")
            } else { r.faults.append("nothing happens") }
        }
        // A busy Mac can swallow a press, so only what happens twice counts.
        if !r.faults.filter({ $0.hasSuffix("nothing happens") || $0.hasSuffix("press does") }).isEmpty, !isSecond { await close(o); return await press(n, s, path, base, isSecond: true) }
        if isSecond, r.faults == base.faults, r.note == nil { r.note = "worked at the second try" }
        put(got, in: &r); if !path.isEmpty, PressNode.fields.contains(n.role) { r.faults.removeAll { $0 == "nothing happens" }; r.note = "a click in a field of a popover is not judged" }
        if got.did.contains(where: { $0.contains(gone) }), path.isEmpty, !got.did.contains(where: { $0.contains("“Undo”") }) { r.faults.append("asks for something to go without a question first") }
        note(r); let nodes = got.nodes, new = got.new.filter { !"\(type(of: $0))".contains("Menu") && !"\(type(of: $0))".contains("ToolTip") }, menu = got.menu
        if PressNode.fields.contains(n.role), !new.contains(where: \.isSheet) { await write(n, o, s, path, base) }
        await close(o)
        if n.actions.contains("AXShowMenu"), s.name.hasPrefix("window-") || s.page == "panel", n.role != "AXTextField", n.role != "AXPopUpButton", n.role != "AXMenuButton", !n.ups.contains("AXToolbar") { await other(n, s, path, base) }
        if let menu, path.count(where: { $0.hasPrefix("menu:") }) == 0 { await items(menu, n, s, path, base, right: false) }
        guard let w = new.first, path.count < 2 else { return }
        // A window of its own: its own controls, then the two keys that end it.
        let owner = nodes.first { ["AXSheet", "AXPopover", "AXWindow", "AXDialog"].contains($0.role) && window2($0, w) }, inside = owner.map { x in nodes.filter { $0.owner == x.frame && $0.isPressed } } ?? []
        look(nodes, s, path + [n.key], owner?.frame, r.after.map { $0.replacingOccurrences(of: ".jpg", with: "-new.jpg") })
        await ends(n, s, path, base, w.isSheet, owner)
        await each(inside, s, path + [n.key], r.after)
    }
    /// The window is closed by now, so only its measures are compared.
    private static func window2(_ n: PressNode, _ w: NSWindow) -> Bool { let f = NSRect(x: n.frame.minX, y: top - n.frame.maxY, width: n.frame.width, height: n.frame.height); return abs(f.midX - w.frame.midX) < 30 && abs(f.midY - w.frame.midY) < 40 && abs(f.width - w.frame.width) < 60 }
    private static func ends(_ n: PressNode, _ s: PressScene, _ path: [String], _ base: Row, _ isSheet: Bool, _ owner: PressNode?) async {
        for (code, c, word) in [(UInt16(53), "\u{1B}", "Escape"), (36, "\r", "Return")] where word == "Escape" || isSheet {
            guard let o = await open(s, path + [n.key]) else { continue }; var r = base; r.way = word; r.path = path + [n.key]; let wins = NSApp.windows.count(where: \.isVisible), can = owner.map { PressTree.has("AXDefaultButton", in: $0) } ?? false
            var got = await seen(o, name(s.name, path + [n.key, word])) { key(code, c) }; var shut = NSApp.windows.count(where: \.isVisible) < wins
            // Which window macOS gives the keys to is not known here: a popover that was not asked is asked itself.
            if word == "Escape", !shut, let w = NSApp.windows.last(where: { $0.isVisible && $0 !== o.window && $0.canBecomeKey }) { PressKeys.take(w); got = await seen(o, name(s.name, path + [n.key, word])) { key(code, c) }; shut = NSApp.windows.count(where: \.isVisible) < wins; if shut { r.note = "only with the keys in it" } }
            put(got, in: &r)
            if word == "Escape", !shut { r.faults.append("Escape does not close it") }
            if word == "Return", got.did.isEmpty { r.note = can ? "its main button is off or did nothing" : "no main button" ; if can { r.faults.append("Return does nothing") } }
            note(r); await close(o)
        }
    }
    /// A field takes letters, Return and Escape.
    private static func write(_ n: PressNode, _ o: Opened, _ s: PressScene, _ path: [String], _ base: Row) async {
        var r = base; r.way = "type"; var editor: NSTextView? { (PressKeys.window?.firstResponder as? NSTextView).flatMap { $0.isEditable ? $0 : nil } }; func value() -> String { editor?.string ?? PressTree.focused()?.value ?? "" }; func inside() -> Bool { editor != nil || PressTree.focused().map { PressNode.fields.contains($0.role) } == true }; var isIn = inside()
        // macOS decides which window has the keys and is never asked here, so a click in a field of a popover can not be judged. VoiceOver's way puts the keys there.
        var o = o
        if !isIn, !path.isEmpty {
            await close(o); guard let x = await open(s, path) else { return }; o = x; if let w = NSApp.windows.last(where: { $0.isVisible && $0 !== x.window && $0.canBecomeKey }) { PressKeys.take(w) }
            if let m = x.nodes.first(where: { $0.key == n.key }) { PressTree.focus(m); await rest(250); isIn = inside() }; r.note = isIn ? "the keys were put there, not by a click" : "in a popover: not judged"; if !isIn { await close(x); return note(r) }
        }
        if !isIn { r.faults.append("a click does not put the keys in it"); return note(r) }
        var x = o; x.nodes = PressTree.read(); let before = value(); let got = await seen(x, name(s.name, path + [n.key, "type"])) { key(6, "z"); key(6, "z") }; put(got, in: &r); if value() == before { r.faults.append("letters do not arrive") }; note(r)
        guard path.isEmpty else { return await close(o) }
        for (code, c, word) in [(UInt16(36), "\r", "Return"), (53, "\u{1B}", "Escape")] {
            guard let o = await open(s, path + [n.key]) else { continue }; key(6, "z"); await rest(200); var x = o; x.nodes = PressTree.read()
            var r = base; r.way = "type, " + word; let got = await seen(x, name(s.name, path + [n.key, "type", word])) { key(code, c) }; put(got, in: &r)
            if got.did.isEmpty { r.note = "nothing seen"; if word == "Escape" { r.faults.append("Escape does nothing in the field") } }; note(r); await close(o)
        }
    }

    // MARK: Time

    /// `--press slow`: what took over 200 ms is pressed three times more, for when the Mac is quiet, and the best time counts.
    private static func again() async throws {
        var load = [0.0, 0, 0]; getloadavg(&load, 3); print("load", load[0]); let all = PressScene.all
        for f in try FileManager.default.contentsOfDirectory(at: folder.appending(path: "rows"), includingPropertiesForKeys: nil) where f.pathExtension == "json" {
            rows = try JSONDecoder().decode([Row].self, from: Data(contentsOf: f))
            for i in rows.indices where rows[i].way == "click" && rows[i].faults.contains(where: { $0.contains(" ms") }) && max(rows[i].hang ?? 0, rows[i].first ?? 0) > 200 && !rows[i].path.contains(where: { !$0.hasPrefix("AX") }) {
                guard let s = all.first(where: { $0.name == rows[i].scene }), let key = rows[i].key else { continue }; var hang = 9999.0, first = 9999.0
                for _ in 0..<3 {
                    guard var o = await open(s, rows[i].path) else { break }; if let n = o.nodes.first(where: { $0.key == key }) { await bring(n, &o) }
                    if let n = o.nodes.first(where: { $0.key == key }) { await rest(150); let got = await seen(o, "again") { click(n) }; if !got.did.isEmpty { hang = min(hang, got.hang * 1000); first = min(first, (got.first ?? 0) * 1000) } }; await close(o)
                    if hang <= 50, first <= 100 { break }
                }
                guard hang < 9999 else { continue }; rows[i].hang = hang.rounded(); rows[i].first = first.rounded(); rows[i].faults.removeAll { $0.contains(" ms") }
                if hang > 50 { rows[i].faults.append("main thread held for \(Int(hang)) ms, best of 3") }; if first > 100 { rows[i].faults.append("first change after \(Int(first)) ms, best of 3") }
                print(rows[i].scene, rows[i].name, Int(hang), Int(first)); fflush(stdout); try keep(f.deletingPathExtension().lastPathComponent)
            }
        }
    }

    // MARK: Menus

    private static func leaves(_ m: NSMenu, _ path: [Int] = [], _ name: String = "") -> [(path: [Int], name: String, item: NSMenuItem)] {
        m.update(); return m.items.enumerated().flatMap { i, x -> [(path: [Int], name: String, item: NSMenuItem)] in
            guard !x.isSeparatorItem, !x.isSectionHeader, !x.isHidden else { return [] }
            if let sub = x.submenu { let all = leaves(sub, path + [i], name + x.title + " > "); return all.isEmpty ? [(path + [i], name + x.title, x)] : all }
            return [(path + [i], name + x.title, x)]
        }
    }
    private static func other(_ n: PressNode, _ s: PressScene, _ path: [String], _ base: Row) async {
        guard var o = await open(s, path) else { return }; await bring(n, &o); guard let at = o.nodes.first(where: { $0.key == n.key }) else { return await close(o) }
        var r = base; r.way = "right click"; let got = await seen(o, name(s.name, path + [n.key, "right"])) { click(at, right: true) }; put(got, in: &r); await close(o)
        guard let m = got.menu else { if !got.did.isEmpty, got.did != ["only the picture changed"] { note(r) }; return }; note(r); await items(m, n, s, path, base, right: true)
    }
    /// Each item is picked in a menu that was really opened for it.
    private static func items(_ m: NSMenu, _ n: PressNode, _ s: PressScene, _ path: [String], _ base: Row, right: Bool) async {
        let all = leaves(m), names = all.map(\.name)
        for (i, x) in all.enumerated() where i < 14 || i == all.count - 1 {
            var r = base; r.path = path + [n.key]; r.role = "MenuItem"; r.name = x.name; r.enabled = x.item.isEnabled; r.way = right ? "right click, item" : "item"; r.value = x.item.state == .on ? "ticked" : ""
            guard done.insert("item|\(right)|\(n.role)|\(n.name)|\(x.name)|\(x.item.isEnabled)").inserted else { continue }
            if x.name.trimmingCharacters(in: .whitespaces).isEmpty { r.faults.append("no name") }; if names.count(where: { $0 == x.name }) > 1 { r.faults.append("same name twice in one menu") }
            guard x.item.isEnabled else { r.note = "switched off"; note(r); continue }
            tries: for turn in 0..<2 {
                guard var o = await open(s, path) else { continue tries }; await bring(n, &o); guard let at = o.nodes.first(where: { $0.key == n.key }) else { await close(o); continue tries }
                var isThere = false, menuOpened = false; now = (s.name, r.path + [x.name])
                PressOutside.picking = { menu in
                    menuOpened = true; _ = leaves(menu); var m = menu; for p in x.path.dropLast() { guard p < m.items.count, let sub = m.items[p].submenu else { return }; m = sub }
                    guard let l = x.path.last, l < m.items.count, m.items[l].isEnabled, m.items[l].action != nil else { return }; isThere = true; m.performActionForItem(at: l)
                }
                var got = await seen(o, name(s.name, path + [n.key, right ? "right" : "menu", x.name])) { click(at, right: right) }
                got.did.removeAll { $0.hasPrefix("opens a menu of") }; put(got, in: &r)
                if got.did.isEmpty, x.item.state != .on, turn == 0 { await close(o); r.note = "worked at the second try"; continue tries }; if got.did.isEmpty { r.note = nil }
                if !menuOpened { r.faults.append("the menu did not open again") } else if !isThere { r.faults.append("the item does nothing") }
                else if got.did.isEmpty { if x.item.state == .on { r.note = "chosen already" } else { r.faults.append("nothing happens") } }
                if got.did.isEmpty, let k = AppRoots.renaming { r.note = "asked to rename \(k), but no field came" }
                if got.did.contains(where: { $0.contains(gone) }), !got.did.contains(where: { $0.contains("“Undo”") }) { r.faults.append("asks for something to go without a question first") }
                note(r); let nodes = got.nodes, new = got.new.first { !"\(type(of: $0))".contains("Menu") }; let picture = got.after; await close(o)
                // A sheet or question from a menu is listed. Its buttons are pressed with their own way there.
                if let w = new, let owner = nodes.first(where: { ["AXSheet", "AXPopover", "AXDialog", "AXWindow"].contains($0.role) && window2($0, w) }) {
                    look(nodes, s, r.path + [x.name], owner.frame, picture.map { $0.replacingOccurrences(of: ".jpg", with: "-new.jpg") })
                    await question(nodes.filter { $0.owner == owner.frame && $0.isPressed }, n, x.path, x.name, s, path, right)
                }
                break
            }
        }
        if all.count > 15 { var r = base; r.way = "item"; r.note = "\(all.count) items, the first 14 and the last were picked"; note(r) }
    }
    private static func question(_ inside: [PressNode], _ n: PressNode, _ item: [Int], _ title: String, _ s: PressScene, _ path: [String], _ right: Bool) async {
        for (k, act) in inside.prefix(8).map({ ("click", $0) as (String, PressNode?) }) + [("Escape", nil), ("Return", nil)] {
            guard var o = await open(s, path) else { continue }; await bring(n, &o); guard let at = o.nodes.first(where: { $0.key == n.key }) else { await close(o); continue }
            PressOutside.picking = { menu in _ = leaves(menu); var m = menu; for p in item.dropLast() { guard p < m.items.count, let sub = m.items[p].submenu else { return }; m = sub }; if let l = item.last, l < m.items.count { m.performActionForItem(at: l) } }
            click(at, right: right); await rest(700); await settle(o.watch, least: 0.15, most: 1); o.nodes = PressTree.read()
            var r = act.map { row($0, s, path + [n.key, title]) } ?? Row(scene: s.name, page: s.page, path: path + [n.key, title], role: "key", name: k); r.way = k; let wins = NSApp.windows.count(where: \.isVisible)
            if let act, !act.isOn { r.note = "switched off"; note(r); await close(o); continue }
            let to = act.flatMap { a in o.nodes.first { $0.key == a.key } }; if act != nil, to == nil { r.faults.append("not there in a fresh window"); note(r); await close(o); continue }
            if k == "Escape", let w = NSApp.windows.last(where: { $0.isVisible && $0 !== o.window && $0.canBecomeKey }) { PressKeys.take(w) }      // a popover, too
            let got = await seen(o, name(s.name, path + [n.key, title, act?.key ?? k])) { if let to { click(to) } else { key(k == "Escape" ? 53 : 36, k == "Escape" ? "\u{1B}" : "\r") } }; put(got, in: &r)
            if got.did.isEmpty, k != "Return" { r.faults.append("nothing happens") }; if k == "Escape", NSApp.windows.count(where: \.isVisible) >= wins { r.faults.append("Escape does not close it") }
            note(r); await close(o)
        }
    }

    // MARK: Keys

    private static func keys(_ s: PressScene) async {
        guard !isListing else { return }
        // Tab, all the way round.
        if var o = await open(s, []) {
            var stops: [PressNode] = [], rings: [String] = []; let store = o.held as? PanelStore
            for _ in 0..<90 { let was = stops.last?.key; key(48, "\t"); await rest(45); beat = PressWatch.now(); if store == nil, PressTree.focused()?.key == was { await rest(80) }
                if let store { guard let r = AppRoots.ringed(store) else { break }; if rings.first == r { break }; rings.append(r) }
                else { guard let f = PressTree.focused() else { break }; if stops.count > 1, f.key == stops[0].key || f.key == stops[stops.count - 1].key { break }; stops.append(f) } }
            var r = Row(scene: s.name, page: s.page, role: "key", name: "Tab", way: "Tab"); r.after = shot(o.window, name(s.name, ["tab"])); r.did = (store == nil ? stops.map { $0.name.isEmpty ? $0.role : $0.name } : rings).map { String($0.prefix(50)) }
            if r.did.isEmpty, store != nil { r.faults.append("Tab reaches nothing") }
            o.nodes = PressTree.read()
            if store == nil {
                let missed = o.nodes.filter { n in PressNode.fields.contains(n.role) && n.isOn && !n.isSidebar && n.role != "AXRow" && n.subrole != "AXSortButton" && !n.ups.contains("AXToolbar") && !stops.contains { $0.key == n.key || $0.frame.insetBy(dx: -4, dy: -4).contains(n.frame) } }
                if !missed.isEmpty { r.faults.append("Tab never reaches \(missed.count) of the fields: " + missed.prefix(12).map { "“\($0.name.isEmpty ? $0.role : String($0.name.prefix(40)))”" }.joined(separator: ", ")) }
                for (a, b) in zip(stops, stops.dropFirst()) where b.frame.maxY < a.frame.minY - 200 && b.frame.minX < a.frame.minX + 40 && a.ups.last != "AXToolbar" { r.note = [r.note, "jumps up from “\(a.name.prefix(30))” to “\(b.name.prefix(30))”"].compactMap(\.self).joined(separator: "; ") }
            }
            note(r); await close(o)
            // Space or Return on each of them.
            let count = store == nil ? stops.count : rings.count
            for i in 0..<min(count, 30) {
                if store == nil, PressNode.fields.contains(stops[i].role) || !stops[i].isPressed || stops[i].role == "AXRow" { continue }
                guard var o = await open(s, []) else { continue }; for k in 0...i { key(48, "\t"); await rest(30); if store == nil, PressTree.focused()?.frame != stops[k].frame { await rest(80) } }; o.nodes = PressTree.read()
                let title = store == nil ? stops[i].name.isEmpty ? stops[i].role : stops[i].name : rings[i]; var r = Row(scene: s.name, page: s.page, role: "key", name: String(title.prefix(60)), way: "Space"); let held = store == nil ? PressTree.focused() : nil
                let got = await seen(o, name(s.name, ["space", "\(i)"])) { key(49, " ") }; put(got, in: &r)
                if got.did.isEmpty { if held?.isChosen == true || held?.value == "1" && held?.role == "AXRadioButton" { r.note = "chosen already" } else { r.faults.append("Space does nothing") } }
                if let w = got.new.first, !"\(type(of: w))".contains("Menu") { key(53, "\u{1B}"); await rest(500); if w.isVisible { r.faults.append("Escape does not close it") } else if let held, PressTree.focused()?.key != held.key { r.faults.append("after Escape the keys are \(PressTree.focused().map { "on “\($0.name.isEmpty ? $0.role : $0.name)”" } ?? "nowhere"), not back on it") } }
                note(r); await close(o)
            }
        }
        let command: NSEvent.ModifierFlags = .command, numbers: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        var all: [(String, UInt16, String, NSEvent.ModifierFlags)] = []
        if s.page == "panel" { all = [("Down", 125, "\u{F701}", []), ("Up", 126, "\u{F700}", []), ("Left", 123, "\u{F702}", []), ("Right", 124, "\u{F703}", []), ("Shift-Tab", 48, "\u{19}", .shift), ("Escape", 53, "\u{1B}", []), ("⌘,", 43, ",", command), ("⌘D", 2, "d", command), ("⌘W", 13, "w", command), ("⌘Q", 12, "q", command)] }
        else if s.name.hasPrefix("window-") {
            if s.name == "window-overview" { all = numbers.enumerated().map { ("⌘\($0 + 1)", $1, "\($0 + 1)", command) } + [("⌘,", 43, ",", command), ("⌘D", 2, "d", command), ("⌘M", 46, "m", command), ("⌘Q", 12, "q", command), ("⌘W", 13, "w", command)] }
            all += [("⌘R", 15, "r", command), ("⌘F", 3, "f", command), ("⌃Tab", 48, "\t", .control), ("⌃⇧Tab", 48, "\u{19}", [.control, .shift]), ("⇧⌘]", 30, "}", [command, .shift]), ("⇧⌘[", 33, "{", [command, .shift]), ("⌥⌘1", 18, "1", [command, .option]), ("⌥⌘2", 19, "2", [command, .option]), ("⌘[", 33, "[", command), ("⌘]", 30, "]", command), ("Escape", 53, "\u{1B}", [])]
        } else { all = [("Escape", 53, "\u{1B}", []), ("Return", 36, "\r", []), ("⌘W", 13, "w", command)] }
        for (title, code, c, flags) in all {
            guard let o = await open(s, []) else { continue }; now = (s.name, [title]); var r = Row(scene: s.name, page: s.page, role: "key", name: title, way: "key"); let got = await seen(o, name(s.name, ["key", title])) { key(code, c, flags) }; put(got, in: &r)
            if got.did.isEmpty { r.note = "nothing seen" }; note(r); await close(o)
        }
        // The arrows in the sidebar and in a list.
        if s.name == "window-overview" || s.page == "window-chats", var o = await open(s, []), let n = o.nodes.first(where: { $0.isPressed && $0.role == "AXRow" && (s.page == "window-chats") != $0.isSidebar }) {
            click(n); await rest(500); for (title, code, c) in [("Down", UInt16(125), "\u{F701}"), ("Up", 126, "\u{F700}")] { o.nodes = PressTree.read(); var r = Row(scene: s.name, page: s.page, role: "key", name: "\(title) in \(n.isSidebar ? "the sidebar" : "the list")", way: "key"); let got = await seen(o, name(s.name, ["arrow", title])) { key(code, c) }; put(got, in: &r); if got.did.isEmpty { r.faults.append("nothing happens") }; note(r) }
            await close(o)
        }
    }

    // MARK: The menu bar

    private final class Asked: NSObject { @MainActor static let shared = Asked(); @objc @MainActor func settings() { PressOutside.note("opens Settings: as it was left") }; @objc @MainActor func dashboard() { PressOutside.note("opens the main window") }; @objc @MainActor func about() { PressOutside.note("opens About") } }
    private static func menuBar() async {
        guard let s = PressScene.all.first(where: { $0.name == "window-overview" }), let bar = NSApp.mainMenu else { return }; var keys: [String: String] = [:]
        for top in bar.items { for i in top.submenu?.items ?? [] where !i.isSeparatorItem {
            guard let o = await open(s, []) else { continue }; top.submenu?.update()
            var r = Row(scene: "menu-bar", page: "menu-bar", path: [top.submenu?.title ?? ""], role: "MenuItem", name: i.title, value: i.keyEquivalent.isEmpty ? "" : "key \(i.keyEquivalentModifierMask.rawValue >> 17) \(i.keyEquivalent)", enabled: i.isEnabled, way: "item")
            if !i.keyEquivalent.isEmpty { if let other = keys[r.value] { r.faults.append("the same key as “\(other)”") }; keys[r.value] = i.title }
            let target = i.submenu != nil ? nil : i.action.flatMap { NSApp.target(forAction: $0, to: i.target, from: i) }; if target == nil { r.note = "nobody takes it now" }
            else { let got = await seen(o, name("menu-bar", [i.title])) { DispatchQueue.main.async { if let a = i.action { NSApp.sendAction(a, to: i.target, from: i) } } }; put(got, in: &r); if got.did.isEmpty { r.note = "nothing seen" } }
            note(r); await close(o)
        } }
        // The menu of a right click on the icon in the menu bar.
        guard let icon = PressScene.all.first(where: { $0.name == "panel-by-account" }), let first = await open(icon, []), let count = (first.held as? PanelStore).map({ leaves($0.appMenu()).count }) else { return }
        await close(first)
        for i in 0..<count {
            guard let o = await open(icon, []), let m = (o.held as? PanelStore)?.appMenu() else { continue }; let all = leaves(m); guard i < all.count else { await close(o); continue }
            let x = all[i]; var r = Row(scene: "menu-of-the-icon", page: "menu-bar", role: "MenuItem", name: x.name, value: x.item.state == .on ? "ticked" : "", enabled: x.item.isEnabled, way: "item")
            if x.name.trimmingCharacters(in: .whitespaces).isEmpty { r.faults.append("no name") }
            guard x.item.isEnabled else { r.note = "switched off"; note(r); await close(o); continue }
            let got = await seen(o, name("menu-of-the-icon", [x.name])) { DispatchQueue.main.async { if let h = x.item.menu { h.performActionForItem(at: h.index(of: x.item)) } } }; put(got, in: &r)
            if got.did.isEmpty { if x.item.state == .on { r.note = "chosen already" } else { r.faults.append("nothing happens") } }; note(r); await close(o)
        }
    }

    // MARK: Pictures

    private static func name(_ scene: String, _ path: [String]) -> String { let p = path.joined(separator: "_").lowercased().replacing("ax", with: ""), plain = p.map { $0.isLetter && $0.isASCII || $0.isNumber ? $0 : "-" }; var h: UInt32 = 5381; for b in p.utf8 { h = h &* 33 ^ UInt32(b) }; return scene + "." + String(String(plain).prefix(60)) + "-" + String(h, radix: 36) }
    private static func shot(_ w: NSWindow, _ name: String) -> String? {
        guard w.isVisible, let i = PressWatch.picture(UInt32(w.windowNumber)), let d = NSBitmapImageRep(cgImage: i).representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else { return nil }
        let file = "pictures/\(name).jpg"; try? d.write(to: folder.appending(path: file)); return file
    }
}
