import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// The first set-up: the other Macs, where the chats go, what agents may do, and two switches. One picture goes on over all pages and only the words change.
/// Nothing is saved until the last button, and leaving loses nothing.
/// How the set-up window went. Only `saved` and `arrived` are the end of a set-up, and only they fly to the menu bar.
public enum SetupExit: Sendable, Equatable {
    /// Closed with nothing saved now: the answers stay kept for next time.
    case left
    /// Everything is saved. The window flies to the menu bar from where it was.
    case saved
    /// Saved, and he is in the menu bar already, at the end of the film.
    case arrived
}
/// The window's close button asks the set-up first, as Escape does.
@MainActor public final class SetupDoor {
    public init() {}
    var leave: (() -> Bool)?
    /// False: the set-up stays, and says what closing now would leave unsaved.
    public func mayClose() -> Bool { leave?() ?? true }
}
struct SetupRoot: View {
    let close: (SetupExit) -> Void
    var door: SetupDoor?
    @State private var store: SettingsStore
    @State private var guide: SetupGuide
    /// Everything is saved: the last film plays, and the window goes.
    @State private var isEnding = false
    /// The film has come to its end.
    @State private var isThere = false
    @State private var need: CGFloat = 0
    init(model: AppModel, door: SetupDoor? = nil, close: @escaping (SetupExit) -> Void) { self.init(store: SettingsStore(model: model), guide: SetupGuide(), close: close); self.door = door }
    init(store: SettingsStore, guide: SetupGuide, isEnding: Bool = false, isThere: Bool = false, close: @escaping (SetupExit) -> Void = { _ in }) { _store = State(initialValue: store); _guide = State(initialValue: guide); _isEnding = State(initialValue: isEnding); _isThere = State(initialValue: isThere); self.close = close }

    var body: some View {
        let visit = guide.visit
        GeometryReader { g in
            let now = shown, still = isEnding ? nil : guide.still(now, store), l = SetupLayout(g.size, need: need, small: still != nil)
            ZStack(alignment: .top) {
                SetupLook.ground
                page(now).onPreferenceChange(PageNeed.self) { [$need] h in MainActor.assumeIsolated { if h > 0, shown == now, abs($need.wrappedValue - h) > 0.5 { Motion.run(Motion.move) { $need.wrappedValue = h } } } }      // a page on its way out says no more
                    .id(now).modifier(SetupTurn()).allowsHitTesting(!guide.isSaving && !isEnding)
                if let still { SetupStillPicture(still: still, unit: l.unit, scale: l.scale).frame(height: max(0, l.words - l.top - 28 * l.unit), alignment: .bottom).offset(y: l.top).id(still).transition(.opacity).allowsHitTesting(false) }
                let says = guide.says(now, store)
                SetupFilm(guide.film(store, isEnding: isEnding), says: says, rested: { if $0 == .done { ended() } }).frame(width: l.film).scaleEffect(l.scale, anchor: .top).offset(y: l.top).opacity(still == nil ? 1 : 0).accessibilityHidden(says.isEmpty || still != nil).zIndex(1)
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .top).environment(\.setupSize, g.size)
        }
        .ignoresSafeArea()
        .frame(minWidth: AppRoots.setupLeast.width, minHeight: AppRoots.setupLeast.height - AppRoots.titleBar).environment(store).onExitCommand { leave() }
        .onAppear { door?.leave = { [guide, $isEnding] in $isEnding.wrappedValue || guide.leave() } }
        .background { if !store.model.isPreview { SetupSight(guide: guide).allowsHitTesting(false).accessibilityHidden(true) } }
        .task(id: visit) {
            guard let visit, guide.visit == visit, !Task.isCancelled else { return }
            checkPermissions(activated: false)
            await guide.live(store, visit: visit)
        }
        .task(id: isEnding) { guard isEnding, !store.model.isPreview else { return }; try? await Task.sleep(for: .seconds(14)); if !Task.isCancelled { ended() } }      // the window never waits for a film for ever
        .onChange(of: guide.window) { Task { await store.shows(guide.window) } }.onDisappear { Task { await store.shows(nil) } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            checkPermissions(activated: true)
        }
        .onChange(of: store.model.connection) {
            if store.model.connection == .live, !guide.canGoOn, let visit = guide.visit {
                Task { if guide.visit == visit { await guide.load(store) } }
            }
        }
        .onChange(of: store.report?.waiting) { was, now in if guide.answered(was, now, store) { close(.saved) } }
        .onChange(of: store.newMacs) { guide.plan(store) }.onChange(of: store.me?.drives.count) { guide.plan(store); guide.lookForDrive(store) }
    }
    private func checkPermissions(activated: Bool) {
        guard !store.model.isPreview else { return }
        if guide.shouldRecheckDrive(activated: activated) {
            Task { if guide.page == .side(.refused) { await guide.open(store, quietly: true) } }
        }
        if guide.visit != nil { Task { await store.system.load() } }      // the page never waits for macOS
    }

    enum Shown: Hashable { case held, down, page(SetupGuide.Page), end }
    private var shown: Shown { isEnding ? .end : guide.isHeld(store) ? .held : store.isDown && !guide.canGoOn ? .down : .page(guide.page) }
    @ViewBuilder private func page(_ p: Shown) -> some View {
        switch p {
        case .held: SetupHeld { close(.left) }
        case .down: SetupDown()
        case .end: SetupEnd(keeps: store.report.map(guide.draft.isKeeping) == true, isThere: isThere)
        case .page(let p):
            switch p {
            case .ask(.macs): SetupMacs(guide: guide).task { await store.watch(SettingsStore.linksVerb) }      // the Macs with an iCloud card, every few seconds while the page shows
            case .ask(.history): SetupPlaces(guide: guide)
            case .ask(.access): SetupLevels(guide: guide, finish: finish)
            case .last: SetupLast(guide: guide, finish: finish)
            case .side(let s): SetupAside(guide: guide, side: s)
            case .agent: SetupAgent(guide: guide, finish: finish)
            case .far: SetupFar(guide: guide)
            case .done: SetupUnfinished(guide: guide, finish: finish) { close(guide.isFinished ? .saved : .left) }
            }
        }
    }
    /// The window goes away once everything is confirmed. It stays only when there is something left to say.
    private func finish() {
        Task {
            guard await guide.finish(store) else { return }
            AccessibilityNotification.Announcement(SettingsWords.setupSaved).post()
            // Opened again only to change something: no film for that.
            if guide.isAgain { close(.saved) } else { Motion.run(Motion.turn) { isEnding = true } }
        }
    }
    private func ended() {
        guard isEnding, !isThere else { return }
        isThere = true; AccessibilityNotification.Announcement(SetupSay.inTheBar).post()
        guard !store.model.isPreview else { return }
        Task { try? await Task.sleep(for: .seconds(2.2)); close(.arrived) }
    }
    /// Escape. Answers that only Finish saves are never left quietly: the done page says so first.
    private func leave() {
        if isEnding { return close(.arrived) }
        if guide.leave() { close(guide.isFinished ? .saved : .left) }
    }
}
/// Macs with a card in iCloud Drive show by themselves, each with its state. Remote Login here comes first: without it the others cannot reach this Mac.
/// For the card on the Macs page; SetupRoot watches `links` while that page shows.
struct SetupLinks: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        RemoteLoginLine()
        ForEach(Array((store.links?.macs ?? []).enumerated()), id: \.element.id) { i, m in LinkMacLine(mac: m, acts: false).arrives(i) }
    }
}
extension SetupGuide {
    /// The film over the page, from what is true now.
    func film(_ s: SettingsStore, isEnding: Bool = false) -> SetupFilmFacts {
        let scene: SetupFilmFacts.Scene
        switch page { case _ where isEnding: scene = .done; case .ask(.macs), .side(.net), .side(.none), .agent, .far: scene = .macs; case .side(.off): scene = .away; case .ask(.history), .side: scene = .copies; case .ask(.access), .last, .done: scene = .agents }
        var f = SetupFilmFacts(scene); let d = page.step == .history ? shown(s) : draft
        let onPage = page.step == .macs, others = onPage ? s.peers + known.filter { p in !draft.unticked.contains(p.id) && !s.peers.contains { $0.id == p.id } } : wanted(s)
        func shape(_ title: String, _ model: String = "", _ code: String? = nil) -> SetupFilmFacts.Shape { .init(symbol: MacLook.symbol(title, model, code: code)) }
        f.macs = [.init(id: "this", shape: s.me.map { shape($0.title, $0.model, $0.modelCode) } ?? .macBook, answers: true)]
            + others.map { p in let m = s.model.fleet?.macs.first { $0.id == p.id }; return .init(id: p.id, shape: shape(m?.title ?? p.title, m?.model ?? "", m?.modelCode ?? p.modelCode), answers: s.peers.contains { $0.id == p.id } ? isAwake(p.id, s) : s.newMacs?.contains { $0.id == p.id } == true) }
        let hasOne = s.report.map { !PlacesFacts(guide: self, store: s, r: $0).shared.isEmpty } ?? true      // no drive for all of them: the picture does not promise one
        f.place = others.isEmpty ? .onlyThisMac : s.report.flatMap(d.shape) == .each || !hasOne ? .each : .together
        f.level = s.report.map { Self.reach(draft.level($0)) } ?? 1
        f.keeps = s.report.map(draft.isKeeping) ?? false; f.isFinished = isEnding
        return f
    }
    /// How much an agent may do, as the film shows it.
    private static func reach(_ level: String?) -> Int { switch level.flatMap(AgentAccess.init) { case .read: 0; case .manage: 2; default: 1 } }
    /// The small picture of a page that has no film.
    func still(_ p: SetupRoot.Shown, _ s: SettingsStore) -> SetupStill? {
        switch p {
        case .end: nil
        case .held, .down: .asleep
        case .page(let p):
            switch p {
            case .ask, .last: nil
            case .side(let s): switch s { case .net: .network; case .none: .noMac; case .pick: .drive; case .off, .drive: nil; case .refused: .driveShut }
            case .agent: .agent
            case .far: .far(SetupFilmFacts.Shape(symbol: MacLook.symbol(s.me?.title ?? "", s.me?.model ?? "", code: s.me?.modelCode)))
            case .done: .alone
            }
        }
    }
    /// The picture in one sentence. Empty where the page says the same in words.
    func says(_ p: SetupRoot.Shown, _ s: SettingsStore) -> String {
        guard p == .page(.ask(.history)), let r = s.report else { return "" }
        let f = PlacesFacts(guide: self, store: s, r: r); guard let shape = f.shape, f.place != nil else { return "" }
        let names = SettingsWords.list(f.macs(shape).map { SettingsWords.mac($0.title, max: 30) })
        if f.others.isEmpty { return SetupWord.spokenSingle(names, f.spot.map { f.title($0) } ?? "") }
        return shape == .one ? SetupWord.spokenOne(names, f.drive?.title ?? "NAS") : SetupWord.spokenEach(names)
    }
}
extension AppRoots {
    /// The first set-up no longer opens by itself at launch: it was done, or answers of it are kept.
    public static func isFirstRunSettled(done: Bool) -> Bool { SetupGuide.isFirstRunSettled(done: done) }
    /// Notifications are wanted and macOS has not been asked, or says no.
    public static func isLeftToPerson(_ model: AppModel) async -> Bool {
        let s = SettingsStore(model: model); await s.loadReport(); await s.system.load(); return LeftToPerson.isNeeded(s)
    }
}
