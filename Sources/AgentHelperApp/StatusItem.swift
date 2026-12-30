import AppKit
import AppUI

/// The menu bar icon, and the readings beside it that were chosen. Its shape says what is going on, and a click opens the panel. Only another choice changes its width.
@MainActor final class StatusItem: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: MenuBarIcons.width)
    private let model: AppModel, links: PanelLinks, store: PanelStore
    /// Made when it is about to be needed, never at login. Closed for a good while, or when memory runs short, it goes again.
    private var panel: PanelWindow?
    private var scrolled: CGFloat = 0
    private lazy var rest = WindowRest { [weak self] in self?.dropClosedPanel() }
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
    private var shown: MenuBarState?, drawn: (changes: Int, minute: Int)?
    /// Somebody opened the panel. Warming it at launch does not count.
    var opened: (() -> Void)?
    var isShown: Bool { panel?.isShown == true }
    /// Draws the icon, and plays its few moves when what it says has changed.
    private var face: FacePlayer?
    private var strip: StatusStrip?
    private var knowsLayout = false, age: Task<Void, Never>?

    init(model: AppModel, links: PanelLinks) {
        self.model = model; self.links = links
        store = PanelStore(model: model, links: links)
        super.init()
        face = item.button.map(FacePlayer.init)
        strip = face.map { StatusStrip(item: item, face: $0, model: model) }; strip?.needsAnother = { [weak self] in self?.draw() }
        store.whenGladdened { [weak self] in self?.face?.gladden() }
        item.autosaveName = "AgentHelper"
        item.button?.target = self; item.button?.action = #selector(clicked); item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown]); item.button?.imagePosition = .imageOnly
        item.button?.setAccessibilityCustomActions([NSAccessibilityCustomAction(name: PanelMenu.showMenu) { [weak self] in self?.closePanel(); self?.menu(); return true }])
        item.button?.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(iconOcclusion(_:)), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        for n in [NSWindow.didMoveNotification, NSApplication.didChangeScreenParametersNotification] { NotificationCenter.default.addObserver(self, selector: #selector(roomChanged(_:)), name: n, object: nil) }
        iconVisibilityChanged()
        if shown == nil { draw() }   // accessibility label before the first reveal
        pressure.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.dropClosedPanel() } }; pressure.activate()
    }
    private func dropClosedPanel() {
        guard let p = panel, !p.isShown else { return }
        rest.opened(); scrolled = p.scrolled ?? scrolled; p.letGo(); panel = nil
    }
    private func made() -> PanelWindow {
        if let panel { return panel }
        let p = PanelWindow(store: store); panel = p
        p.closed = { [weak self] in self?.item.button?.highlight(false); self?.face?.lookDown(false); self?.model.viewerClosed(isPanel: true); self?.rest.closed() }
        p.isOnIcon = { [weak self] at in self?.place.contains(at) ?? false }
        return p
    }
    /// The pointer gets here a moment before the click, which is time enough to have the product icons and the first layout ready.
    @objc(mouseEntered:) func pointerCame(_ e: NSEvent) { guard panel == nil else { return }; let p = made(); rest.closed(); Task { [weak p] in await ProviderIcons.shared.prepare(); p?.warm() } }
    @objc(mouseExited:) func pointerLeft(_ e: NSEvent) {}
    private var place: NSRect { guard let b = item.button, let w = b.window else { return .zero }; return w.convertToScreen(b.convert(b.bounds, to: nil)) }

    /// After each reading. A quiet one, with nothing changed in the same minute, does nothing.
    func update() {
        store.update()
        if !knowsLayout, model.connection == .live {   // once, because the owner may have chosen another icon
            knowsLayout = true; Task { await model.loadPanelLayout(); draw() }; return
        }
        if age != nil { store.keepCaption() }      // only while the icon can be seen
        let now = (changes: model.changes, minute: Int(Date().timeIntervalSince1970 / 60))
        if let drawn, drawn == now { return }
        drawn = now; draw()
    }
    private func draw() {
        guard shown == nil || item.button?.window?.occlusionState.contains(.visible) != false else { return }
        let new = model.menuBar; strip?.draw(new); shown = new
    }
    /// Another item came or went, or a screen did: there may be room for more or for less.
    @objc private func roomChanged(_ note: Notification) { if note.object is NSApplication || (note.object as? NSWindow) === item.button?.window { draw() } }
    /// When AppKit reports the icon hidden, stop its freshness timer. Check its age again on reveal.
    @objc private func iconOcclusion(_ note: Notification) {
        guard let w = note.object as? NSWindow, w === item.button?.window else { return }
        iconVisibilityChanged()
    }
    private func iconVisibilityChanged() {
        guard item.button?.window?.occlusionState.contains(.visible) != false else { age?.cancel(); age = nil; if shown != nil { strip?.draw(model.menuBar, isHidden: true) }; return }
        guard age == nil else { return }
        drawn = nil; draw(); store.keepCaption()
        age = Task { [weak self] in await self?.watchAge() }
    }
    /// The visible icon becomes unknown at 75 seconds. Cancel the deadline as soon as the helper answers.
    private func watchAge() async {
        while !Task.isCancelled {
            let last = model.lastGoodRead ?? .distantPast, wait = StatusStrip.every(model.panel) + last.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(5)); continue }
            let deadline = Task { [weak self] in
                let left = 75 + last.timeIntervalSinceNow
                if left > 0 { try? await Task.sleep(for: .seconds(left)) }
                guard !Task.isCancelled, let self, self.model.lastGoodRead == last else { return }
                self.drawn = nil; self.draw()
            }
            await withTaskCancellationHandler {
                await model.refresh()
                if (model.lastGoodRead ?? .distantPast) > last { deadline.cancel() }
                else { await deadline.value }
            } onCancel: { deadline.cancel() }
            guard !Task.isCancelled else { return }
            if model.lastGoodRead ?? .distantPast <= last { try? await Task.sleep(for: .seconds(60), tolerance: .seconds(10)) }   // a stopped helper is also noticed by its own files
        }
    }
    /// What was true before sleep may not be now.
    @objc private func woke() { guard age != nil else { return }; drawn = nil; draw(); Task { await model.refresh() } }

    /// VoiceOver presses with Control held too, and means a click, so only a real click with the mouse counts as asking for the menu.
    @objc private func clicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseDown || e?.type == .leftMouseDown && e?.modifierFlags.contains(.control) == true { closePanel(); menu() } else if panel?.isShown == true { closePanel() } else { showPanel() }
    }
    private func menu() {
        guard let b = item.button else { return }
        let m = store.appMenu()
        b.highlight(true); m.popUp(positioning: nil, at: .init(x: 0, y: b.bounds.maxY + 5), in: b); b.highlight(false)
    }
    /// The end of set-up: the mark goes to its place in the menu bar, blinks, and the panel opens under it.
    /// `nil`: the film of the set-up has shown it. Then he only blinks, and the panel opens.
    func arrive(from window: NSRect?) {
        guard let window else { face?.blink(); return showPanel() }
        flight.fly(from: window, to: place) { [weak self] in self?.face?.blink(); self?.showPanel() } }
    private let flight = MarkFlight()
    func closePanel() { panel?.close() }
    func review() { store.review() }
    func shortcut(_ name: String) { store.shortcut(name) }
    func shortcutTaken() { store.shortcutTaken() }
    func showPanel() {
        rest.opened(); let panel = made(); guard !panel.isShown else { return }
        panel.show(under: place, on: item.button?.window?.screen ?? .main, scrolled: scrolled); scrolled = 0
        model.viewerOpened(isPanel: true); opened?(); face?.lookDown(true)
        DispatchQueue.main.async { [weak self] in guard let self, panel.isShown else { return }; item.button?.highlight(true) }   // after the click's own highlight ends
    }
}
