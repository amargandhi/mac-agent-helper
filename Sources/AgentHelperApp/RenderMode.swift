import AppKit
import SwiftUI
import AppUI
import HelperCore

/// Hidden `--render <folder>` (`--window`, `--panel` or `--settings` for only those): draws every screen from made-up data to PNG, light and dark, without touching the helper.
@MainActor enum RenderMode {
    static func start(into folder: URL, live: Bool = false) {
        Task {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                await ProviderIcons.shared.prepare()
                if live { try await real(into: folder); exit(0) }
                // `--charts`: the charts by themselves from made-up data, `--charts 1` only those that begin so.
                if let i = arguments.firstIndex(of: "--charts") {
                    let begins = i + 1 < arguments.count && !arguments[i + 1].hasPrefix("--") ? arguments[i + 1] : ""
                    for dark in [false, true] { for p in ChartSheets.all where p.name.hasPrefix(begins) { try await draw(p.view, size: nil, dark: dark, to: folder.appending(path: "chart-\(p.name)-\(dark ? "dark" : "light").png"), settle: p.name.hasPrefix("0") ? 900 : 250) } }
                    exit(0)
                }
                // AGENTHELPER_FILM=SHEETS.json: the set-up films, see tools/setup-film.
                if let f = ProcessInfo.processInfo.environment["AGENTHELPER_FILM"] { try await FilmPreview.write(URL(fileURLWithPath: f), into: folder); exit(0) }
                if arguments.contains("--replay") { try await ReplayFilm.films(into: folder); exit(0) }
                if arguments.contains("--watch-film") { try await WatchFilm.write(into: folder); exit(0) }
                if arguments.contains("--watch-cost") { try await WatchFilm.cost(into: folder); exit(0) }
                if arguments.contains("--opens") { try await Filming.opens(into: folder); exit(0) }
                if arguments.contains("--motion") { try await Filming.films(into: folder); exit(0) }
                if arguments.contains("--measure-icon") { try await Filming.measureIcon(); exit(0) }
                if arguments.contains("--measure-face") { try await Filming.measureFace(); exit(0) }
                // `--turn`: by account to by Mac, frame by frame.
                if arguments.contains("--turn"), let s = AppRoots.panels.first(where: { $0.name == "by-account" })?.store { try await panel(s, dark: false, acts: [(0, AppRoots.turn)], to: folder.appending(path: "turn.png")); exit(0) }
                // `--open`: an account closes and opens again.
                if arguments.contains("--open"), let s = AppRoots.panels.first(where: { $0.name == "by-account" })?.store { AppRoots.openFirst(s); try await panel(s, dark: false, acts: [(0, AppRoots.openFirst), (600, AppRoots.openFirst)], to: folder.appending(path: "open.png")); exit(0) }
                // `--press`: every control of every screen is pressed, see PressMode.
                if arguments.contains("--press") { try await PressMode.run(into: folder); exit(0) }
                if arguments.contains("--clicks") { try await PanelClicks.run(); exit(0) }
                // `--widths`: no state of the panel is wider than the panel, in the language it was started in.
                if arguments.contains("--widths") { let bad = AppRoots.widths.filter { $0.wants > $0.has + 0.5 }; for b in bad { print("wider than the panel:", b.name, b.wants, "of", b.has) }; print(bad.isEmpty ? "all \(AppRoots.widths.count) fit" : "\(bad.count) do not fit"); exit(bad.isEmpty ? 0 : 1) }
                // The first pages of the window and every state of Watch also in the smallest window. By name, so that a page that is added in front pushes none out.
                let watch = AppRoots.windows.filter { $0.name.hasPrefix("watch") }, least = AppRoots.windows.filter { !$0.name.hasPrefix("watch") }.prefix(11) + watch
                @MainActor func small(_ dark: Bool) async throws { for w in least { try await draw(w.view, size: .init(width: 900, height: 600), dark: dark, to: folder.appending(path: "window-\(w.name)-small-\(dark ? "dark" : "light").png")) } }
                // The side of a chat by itself, at the two widths it has beside the list: `--begins thread`, and with every window.
                @MainActor func threads(_ dark: Bool, _ begins: String = "") async throws {
                    for n in AppRoots.threads { for narrow in [false, true] {
                        let name = (n == "full" ? "thread" : "thread-" + n) + (narrow ? "-narrow" : ""); guard name.hasPrefix(begins), let t = AppRoots.thread(n, isNarrow: narrow) else { continue }
                        try await draw(t.view.frame(width: t.size.width, height: t.size.height), size: nil, dark: dark, to: folder.appending(path: "\(name)-\(dark ? "dark" : "light").png"))
                    } }
                }
                @MainActor func storage(_ dark: Bool) async throws {
                    let end = dark ? "dark" : "light"
                    for p in AppRoots.storageSteps where p.name != "setup-first" { try await draw(p.view, size: .init(width: 820, height: 640), dark: dark, to: folder.appending(path: "storage-\(p.name)-\(end).png")) }
                    try await draw(AppRoots.firstSetupPicture, size: AppRoots.setupSize, dark: dark, to: folder.appending(path: "storage-setup-first-\(end).png"))
                    try await draw(AppRoots.moveSheet, size: nil, dark: dark, to: folder.appending(path: "storage-sheet-\(end).png"))
                }
                for dark in [false, true] {
                    let end = dark ? "dark" : "light"
                    // `--small`: the smallest window alone, and the steps of saving, which neither `--window` nor `--settings` draws.
                    if arguments.contains("--small") { try await small(dark); try await storage(dark); continue }
                    // `--only macs`: every state of one page of the window, at its least, usual and large sizes, then its top and its end in a tall window.
                    if let i = arguments.firstIndex(of: "--only"), i + 1 < arguments.count {
                        for w in AppRoots.windows where w.name.hasPrefix(arguments[i + 1]) { for (n, size) in [("small", NSSize(width: 900, height: 600)), ("usual", .init(width: 1180, height: 760)), ("large", .init(width: 1720, height: 1080)), ("tall", .init(width: 1180, height: 1500))] { try await draw(w.view, size: size, dark: dark, to: folder.appending(path: "window-\(w.name)-\(n)-\(end).png")) }
                            try await draw(w.view, size: .init(width: 1180, height: 1500), dark: dark, atEnd: true, to: folder.appending(path: "window-\(w.name)-tall-end-\(end).png")) }
                        continue
                    }
                    // `--brands`: every product icon at every size, then the screens with many products in them.
                    if arguments.contains("--brands") {
                        try await draw(BrandPreview.sheet, size: nil, dark: dark, to: folder.appending(path: "icons-\(end).png"), settle: 1500)
                        for w in AppRoots.windows where BrandPreview.pages.contains(w.name) { try await draw(w.view, size: .init(width: 1180, height: w.name == "macs" ? 2500 : 860), dark: dark, to: folder.appending(path: "window-\(w.name)-\(end).png")) }
                        for p in AppRoots.panels where BrandPreview.panels.contains(p.name) { try await panel(p.store, dark: dark, to: folder.appending(path: "panel-\(p.name)-\(end).png")) }
                        continue
                    }
                    if arguments.contains("--settings") {
                        let settle = arguments.firstIndex(of: "--settle").flatMap { $0 + 1 < arguments.count ? Int(arguments[$0 + 1]) : nil } ?? 700      // `--settle 9000`: the set-up films at their end
                        let begins = arguments.firstIndex(of: "--begins").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil } ?? ""
                        for p in AppRoots.settingsPictures where p.name.hasPrefix(begins) { try await draw(p.view, size: p.size, dark: dark, active: arguments.contains("--active"), tabs: AppRoots.tabs(of: p.name), to: folder.appending(path: "\(p.name)-\(end).png"), settle: settle) }
                        continue
                    }
                    if !arguments.contains("--panel"), let i = arguments.firstIndex(of: "--begins"), i + 1 < arguments.count {
                        for w in AppRoots.windows where w.name.hasPrefix(arguments[i + 1]) { try await draw(w.view, size: .init(width: 1180, height: 860), dark: dark, to: folder.appending(path: "window-\(w.name)-\(end).png")) }
                        try await threads(dark, arguments[i + 1]); continue
                    }
                    if !arguments.contains("--panel") {
                        for w in AppRoots.windows { try await draw(w.view, size: .init(width: 1180, height: 760), dark: dark, to: folder.appending(path: "window-\(w.name)-\(end).png")) }
                        try await small(dark); try await threads(dark)
                        for w in AppRoots.windows where ["overview", "macs", "accounts", "accounts-tokens", "reviews-changed"].contains(w.name) { try await draw(w.view, size: .init(width: 1180, height: w.name == "macs" ? 2500 : 1660), dark: dark, to: folder.appending(path: "window-\(w.name)-whole-\(end).png")) }
                        if arguments.contains("--window") { continue }
                    }
                    let begins = arguments.firstIndex(of: "--begins").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil } ?? ""
                    for p in AppRoots.panels where p.name.hasPrefix(begins) { AppRoots.drawing(panel: p.name); try await panel(p.store, dark: dark, to: folder.appending(path: "panel-\(p.name)-\(end).png")) }
                    if !begins.isEmpty { continue }
                    // What is behind the glass must not make it hard to read.
                    if let s = AppRoots.panels.first(where: { $0.name == "busy" })?.store {
                        try await panel(s, dark: dark, behind: dark ? .white : .black, to: folder.appending(path: "panel-over-\(dark ? "white" : "black")-\(end).png"))
                    }
                    try await draw(MenuBarSheet(), size: nil, dark: dark, to: folder.appending(path: "menubar-\(end).png"))
                    if arguments.contains("--panel") { continue }
                    try await storage(dark)
                    for tab in AppRoots.settingsTabs {
                        AppRoots.showSettings(tab: tab)
                        try await draw(AppRoots.settings(.preview()), size: .init(width: 760, height: 600), dark: dark, tabs: SettingsTabs(), to: folder.appending(path: "settings-\(tab)-\(end).png"))
                    }
                }
                exit(0)
            } catch { FileHandle.standardError.write(Data("Drawing stopped: \(AppModel.words(error))\n".utf8)); exit(1) }
        }
    }
    /// `--live`: the same screens with what the helper on this Mac really says. Reads only.
    private static func real(into folder: URL) async throws {
        let m = AppModel(); m.viewerOpened(); m.start()
        let store = PanelStore(model: m); store.willOpen()
        try await Task.sleep(for: .seconds(4))
        for dark in [false, true] {
            let end = dark ? "dark" : "light"
            store.update(animated: false); try await panel(store, dark: dark, to: folder.appending(path: "live-panel-\(end).png"))
            if arguments.contains("--panel") { continue }
            try await draw(AppRoots.dashboard(m), size: .init(width: 1180, height: 760), dark: dark, to: folder.appending(path: "live-dashboard-\(end).png"), settle: 3000)
        }
        if arguments.contains("--panel") { return }
        for p in AppRoots.pages(m) { try await draw(p.view, size: .init(width: 1000, height: 700), dark: false, to: folder.appending(path: "live-page-\(p.name).png"), settle: 2500) }
        for tab in AppRoots.settingsTabs {
            AppRoots.showSettings(tab: tab)
            try await draw(AppRoots.settings(m), size: .init(width: 760, height: 600), dark: false, tabs: SettingsTabs(), to: folder.appending(path: "live-settings-\(tab).png"), settle: 2500)
        }
    }
    /// The panel on its real glass, over a plain backdrop inside our own window, so nothing of the desktop is in the picture.
    /// `acts`: what is clicked and when, in thousandths of a second. The movement is kept as pictures one after the other.
    static func panel(_ store: PanelStore, dark: Bool, behind: Color? = nil, acts: [(at: Double, run: (PanelStore) -> Void)] = [], to file: URL) async throws {
        let host = PanelHost(rootView: PanelRoot(store: store)); host.sizingOptions = [.intrinsicContentSize]
        let size = NSSize(width: store.width, height: host.intrinsicContentSize.height.rounded(.up)), edge: CGFloat = 28, more: CGFloat = acts.isEmpty ? 0 : 260      // room to grow in a film
        let w = KeyPanel(contentRect: .init(x: -20000, y: -20000, width: size.width + 2 * edge, height: size.height + more + 2 * edge), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        defer { w.close() }
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); w.isReleasedWhenClosed = false
        let back = NSHostingView(rootView: LinearGradient(colors: behind.map { [$0, $0] } ?? (dark ? [Color(red: 0.13, green: 0.17, blue: 0.26), Color(red: 0.09, green: 0.10, blue: 0.13)] : [Color(red: 0.80, green: 0.86, blue: 0.94), Color(red: 0.93, green: 0.92, blue: 0.90)]), startPoint: .topLeading, endPoint: .bottomTrailing))
        back.sizingOptions = []; back.frame = .init(origin: .zero, size: w.frame.size)
        let glass = PanelWindow.glass(host); glass.frame = .init(x: edge, y: edge + more, width: size.width, height: size.height)
        w.contentView = NSView(frame: back.frame); w.contentView!.addSubview(back); w.contentView!.addSubview(glass)
        w.setFrameOrigin(.init(x: -20000, y: -20000)); w.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(600))
        if let last = acts.last {
            // The panel's lower edge moves as `PanelEdge` moves it, by hand here, because a window away from every screen has no display link.
            var edge = Double(glass.frame.height), speed = 0.0, last0 = 0.0
            func follow(_ t: Double) {
                let h = Double(min(host.intrinsicContentSize.height, store.room).rounded(.up)); if store.isUnfolding { last0 = t; return }; PanelEdge.spring(isTurn: store.isTurning).update(value: &edge, velocity: &speed, target: h, deltaTime: min(max((t - last0) / 1000, 1 / 240), 1 / 30)); last0 = t
                glass.frame = .init(x: 28, y: w.frame.height - 28 - edge, width: size.width, height: edge)
            }
            // While a place opens or closes there is no spring: the edge is where the content says, each time it says so, as in PanelWindow.
            host.resized = { if store.isUnfolding { edge = Double((min(host.intrinsicContentSize.height, store.room) * 2).rounded(.up) / 2); speed = 0; glass.frame = .init(x: 28, y: w.frame.height - 28 - edge, width: size.width, height: edge) } }
            host.isTied = { store.isUnfolding }; defer { host.resized = {}; host.isTied = { false } }
            var shots: [(Double, NSBitmapImageRep)] = []; let clock = ContinuousClock(), start = clock.now; var left = acts
            while start.duration(to: clock.now) < .milliseconds(last.at + 700) { if let a = left.first, start.duration(to: clock.now) >= .milliseconds(a.at) { a.run(store); left.removeFirst() }; follow(start.duration(to: clock.now) / .milliseconds(1)); if let r = snapshot(w) { let t = start.duration(to: clock.now) / .milliseconds(1); shots.append((t, r)) }; try await Task.sleep(for: .milliseconds(12)) }
            for (i, s) in shots.enumerated() { try s.1.representation(using: .png, properties: [:]).map { try save($0, to: file.deletingPathExtension().appendingPathExtension(String(format: "%02d-%04.0fms.png", i, s.0))) } }
            return
        }
        guard let png = try (snapshot(w) ?? cached(w.contentView!)).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try save(png, to: file)
    }
    /// A real window placed off screen, because menus, switches and split views are not drawn by ImageRenderer.
    private static func draw(_ view: some View, size: NSSize?, dark: Bool, atEnd: Bool = false, active: Bool = false, tabs: SettingsTabs? = nil, to file: URL, settle: Int = 1000) async throws {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)   // the search field follows the app, not its window
        let host = NSHostingController(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        if size != nil { host.sizingOptions = []; host.sceneBridgingOptions = tabs == nil ? [.title, .toolbars] : [] }
        let w = AwayWindow(contentRect: NSRect(origin: .zero, size: size ?? .init(width: 10, height: 10)), styleMask: size == nil ? .borderless : [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.animationBehavior = .none; w.title = AppName.current; w.contentViewController = host      // in this order, as in Windows: else the page's name never reaches the title
        tabs?.hang(on: w)
        defer { w.close() }
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); w.isReleasedWhenClosed = false
        if let size { w.setContentSize(size) }
        if active { try await front(w) } else { w.setFrameOrigin(.init(x: -20000, y: -20000)); w.orderFrontRegardless() }
        try await Task.sleep(for: .milliseconds(settle))
        // A line that is still being uncovered would be a picture of half a chart.
        for _ in 0..<40 where ChartOpening.running > 0 { try await Task.sleep(for: .milliseconds(100)) }
        let v = w.contentView!; v.layoutSubtreeIfNeeded()
        if atEnd, let s = scrollers(v).max(by: { $0.frame.width < $1.frame.width }), let d = s.documentView { s.contentView.scroll(to: .init(x: 0, y: d.isFlipped ? max(0, d.frame.height - s.contentView.bounds.height + s.contentInsets.bottom) : 0)); s.reflectScrolledClipView(s.contentView); try await Task.sleep(for: .milliseconds(200)) }
        let rep = try snapshot(w) ?? cached(v)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try save(png, to: file)
    }
    /// `--active`: on the screen and in use, since only then does macOS colour the main button. It takes the screen for a moment.
    private static func front(_ w: NSWindow) async throws {
        NSApp.setActivationPolicy(.regular); NSApp.activate(ignoringOtherApps: true); w.center(); w.makeKeyAndOrderFront(nil)
        for _ in 0..<40 where !(w.isKeyWindow && NSApp.isActive) { try await Task.sleep(for: .milliseconds(100)); w.makeKey() }
        guard w.isKeyWindow, NSApp.isActive else { throw Failure(.failed, "The window did not become the active one.") }
    }
    private static func scrollers(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrollers) }
    /// Never over a picture that is already there.
    static func save(_ png: Data, to file: URL) throws {
        do { try png.write(to: file, options: .withoutOverwriting) }
        catch let e as CocoaError where e.code == .fileWriteFileExists { throw Failure(.failed, "\(file.lastPathComponent) already exists. Choose an empty folder.") }
    }
    private static func cached(_ v: NSView) throws -> NSBitmapImageRep {
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { throw CocoaError(.fileWriteUnknown) }
        v.cacheDisplay(in: v.bounds, to: rep); return rep
    }
    /// Our own window as the window server has it. Glass sidebars are missing from a cached display.
    static func snapshot(_ w: NSWindow) -> NSBitmapImageRep? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let onlyThisWindow: UInt32 = 1 << 3, noFrame: UInt32 = 1
        return unsafeBitCast(f, to: Capture.self)(.null, onlyThisWindow, UInt32(w.windowNumber), noFrame).map { NSBitmapImageRep(cgImage: $0.takeRetainedValue()) }
    }
}
/// macOS moves a window with a title bar back on to the screen. This one stays away, so nobody sees it and the pointer is never over it.
final class AwayWindow: NSWindow { override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r } }
