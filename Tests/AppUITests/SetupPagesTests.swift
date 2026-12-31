import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// The pages between the questions, the picture over them, and everything a real Mac can answer on the way.
@Suite(.serialized) @MainActor struct SetupPagesTests {
    private static let ssd = "/Volumes/Shuttle/AgentHelper", nas = "/Volumes/Archive/AgentHelper"
    private func store(_ p: SettingsPreview, _ f: (inout FleetSnapshot) -> Void = { _ in }) -> SettingsStore { let m = AppModel.preview(.calm); f(&m.fleet!); return SettingsStore(model: m, preview: p) }
    private func guide(_ p: SetupGuide.Page, known: [PeerSpec] = [], far: [String: SetupReport] = [:], isAgain: Bool = false, _ f: (inout SetupDraft) -> Void = { _ in }) -> SetupGuide { var d = SetupDraft(); f(&d); return SetupGuide(page: p, draft: d, known: known, isAgain: isAgain, far: far) }
    private var alone: SettingsPreview { var p = SettingsPreview.first; p.found = nil; return p }

    // MARK: Room
    /// Whatever the window and the words: the picture, the words and the buttons follow each other, nothing lies over anything, and the picture gives way before the words do.
    @Test func thePartsNeverLieOverEachOther() {
        for w in stride(from: 600.0, through: 1400, by: 100) { for h in stride(from: 490.0, through: 1000, by: 85) { for need in stride(from: 0.0, through: 900, by: 60) { for small in [false, true] {
            let l = SetupLayout(CGSize(width: w, height: h), need: need, small: small), tall = (small ? 218 : 380) * l.unit * l.scale, at = "\(w)×\(h) \(need) \(small)"
            #expect(l.top >= 0 && l.top + tall <= l.words && l.words + l.room <= l.buttons && l.buttons + SetupLayout.foot <= h + 0.5, "\(at): \(l)"); #expect(l.scale >= SetupLayout.smallest && l.scale <= 1 && l.film <= w)
            if l.scrolls { #expect(l.scale == SetupLayout.smallest, "\(at): \(l)") } else { #expect(need <= l.room + 0.5) }
        } } } }
        let usual = SetupLayout(CGSize(width: 680, height: 560)); #expect(usual.scale == 1 && !usual.scrolls); #expect(SetupLayout(CGSize(width: 2400, height: 1600)).film == 720)      // in a large window it stays a picture, in the middle
    }

    // MARK: Places
    /// The page shows what its button would save, and only the button chooses it.
    @Test func whatIsShownIsWhatTheButtonTakes() throws {
        let s = store(alone), g = guide(.ask(.history)); let shown = g.shown(s); #expect(shown.keeps == true && shown.place == Self.ssd && !g.hasChanges)      // this Mac has no room left
        g.takePlaces(s); #expect(g.draft.place == Self.ssd && g.draft.isKeeping(s.report!) && g.draft.values(.history, s.report!)["history.on"] == true)
        let once = g.draft; g.takePlaces(s); #expect(g.draft == once)
        g.change(.history, s) { $0.keeps = false }; #expect(g.shown(s).keeps == true && g.shown(s).place == Self.ssd && g.draft.keeps == false)      // Don't Save Yet, then Back: the place is still there to be taken
    }
    /// All Macs, the NAS open on both others: one place for all is what the page begins with.
    @Test func threeMacsAndANASBeginTogether() throws {
        let s = store(.three) { let nas = $0.macs[0].drives.first { $0.kind == .network }!; for i in 1..<$0.macs.count { $0.macs[i].drives.append(nas) } }, g = guide(.ask(.history), far: SettingsPreview.far())
        let f = PlacesFacts(guide: g, store: s, r: try #require(s.report)); #expect(f.shape == .one && f.spot?.value == Self.nas && f.isUsable && f.unreached.isEmpty && f.willAsk.count == 2)
        #expect(g.afterPlaces(s) == .side(.drive)); g.opened = [f.spot?.drive ?? ""]; #expect(g.afterPlaces(s) == .ask(.access))
    }
    @Test func thePageAfterThePlacesSaysWhatIsInTheWay() {
        let s = store(alone)
        #expect(guide(.ask(.history)) { $0.keeps = true; $0.shape = .each; $0.place = "/Volumes/Old/AgentHelper" }.afterPlaces(s) == .side(.off))      // not connected
        let full = store(alone) { for i in $0.macs[0].drives.indices { $0.macs[0].drives[i].freeBytes = 1_000_000 } }
        #expect(guide(.ask(.history)) { $0.keeps = true; $0.shape = .each; $0.place = Self.ssd }.afterPlaces(full) == .side(.pick(.mine)))              // no room: never saved there
        let roomy = store(alone) { for i in $0.macs[0].drives.indices { $0.macs[0].drives[i].freeBytes = 900_000_000_000 } }; #expect(guide(.ask(.history)).afterPlaces(roomy) == .ask(.access))      // its own disk: macOS asks nothing
        // A drive it saves to already is not explained again.
        #expect(guide(.ask(.history), isAgain: true).isOpened(Spot.all(SettingsPreview.agentChose.report!, s.me!.drives).first { $0.value == SettingsPreview.agentChose.report!.value("history.place")?.string }!, store(.agentChose)) == (SettingsPreview.agentChose.report!.value("history.on")?.bool == true))
    }
    private final class Box<T: Sendable>: @unchecked Sendable { private let l = NSLock(); private var v: T; init(_ v: T) { self.v = v }; var now: T { get { l.withLock { v } } set { l.withLock { v = newValue } } } }
    /// A helper that answers `reach` as told, and keeps what it is asked.
    private func bench(_ report: SetupReport? = nil, reach: Box<String> = Box("ok"), seen: Box<[Request]> = Box([])) async throws -> (TinyHelper, SettingsStore) {
        let path = NSTemporaryDirectory() + "pages\(UUID().uuidString.prefix(6)).s", r = report ?? SettingsPreview.first.report!, fleet = PreviewData.fleet(needs: false)
        let server = try TinyHelper(path) { q in
            seen.now.append(q)
            return switch q.verb {
            case "config": Answer(req: q.id, data: Wire.value(Config(macID: "pro", macTitle: "Pro")))
            case "setup": Answer(req: q.id, data: Wire.value(r))
            case "snapshot": Answer(req: q.id, data: Wire.value(fleet))
            case "peer-discover": Answer(req: q.id, data: Wire.value([PeerSpec]()))
            case "setup-set" where q.args["action"] == "reach": Answer(req: q.id, data: .object(["reach": .string(reach.now)]))
            default: Answer(req: q.id)
            }
        }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload(); await s.model.refresh(); return (server, s)
    }
    /// macOS asks when the helper opens the drive. Yes goes on, no says where the switch is, and the switch turned on goes on by itself.
    @Test func theAnswerToMacOSLeadsOn() async throws {
        let reach = Box("refused"), seen = Box<[Request]>([]), (server, s) = try await bench(reach: reach, seen: seen); defer { server.stop() }
        let g = SetupGuide(memory: nil); g.begin(s); g.change(.history, s) { $0.keeps = true; $0.shape = .each; $0.place = Self.ssd }; g.go(g.afterPlaces(s)); #expect(g.page == .side(.drive))
        await g.open(s); #expect(g.page == .side(.refused) && !g.isOpening && g.previous == .ask(.history))
        await g.open(s, quietly: true); #expect(g.page == .side(.refused)); reach.now = "ok"; await g.open(s, quietly: true); #expect(g.page == .ask(.access)); #expect(g.afterPlaces(s) == .ask(.access))      // not explained twice
        #expect(!seen.now.contains { $0.verb == "setup-set" && $0.args["action"] != "reach" })      // and nothing was saved for it
        for (say, page) in [("away", SetupGuide.Page.side(.off)), ("waiting", .side(.drive))] { reach.now = say; let h = SetupGuide(memory: nil); h.begin(s); h.change(.history, s) { $0.keeps = true; $0.shape = .each; $0.place = Self.ssd }; h.go(.side(.drive)); await h.open(s); #expect(h.page == page, "\(say)") }
    }
    /// The drive is plugged in again: the page of it goes by itself.
    @Test func aDriveThatComesBackIsNoticed() {
        let gone = store(alone) { $0.macs[0].drives.removeAll { $0.kind == .external } }, g = guide(.side(.off)) { $0.keeps = true; $0.shape = .each; $0.place = Self.ssd }
        g.lookForDrive(gone); #expect(g.page == .side(.off)); g.lookForDrive(store(alone)); #expect(g.page == .ask(.history))
    }
    /// The way to a network drive another Mac has open and this one does not.
    @Test func aDriveTheOthersHaveIsConnectedDirectly() throws {
        #expect(NetworkDrive.missing(store(.three)) == nil); let s = store(.three) { let d = $0.macs[0].drives.first { $0.kind == .network }!; $0.macs[0].drives.removeAll { $0.kind == .network }; $0.macs[1].drives.append(d) }
        #expect(NetworkDrive.missing(s)?.scheme == "smb" && NetworkDrive.missing(s)?.host()?.isEmpty == false)
    }

    // MARK: The last page
    /// Both begin on and nothing is asked of macOS before Done. Opened again they are as they are.
    @Test func theTwoSwitches() async throws {
        let seen = Box<[Request]>([]), (server, s) = try await bench(seen: seen); defer { server.stop() }
        let g = SetupGuide(memory: nil); g.begin(s); #expect(g.wantsAlerts(s) && g.wantsLogin(s)); g.go(.last); g.set(s) { $0.alerts = false; $0.login = false }; #expect(!g.wantsAlerts(s) && !g.wantsLogin(s) && g.previous == .ask(.access))
        #expect(!seen.now.contains { $0.verb == "setup-set" }); let was = s.system.alerts; #expect(await g.finish(s)); #expect(s.system.alerts == was)      // off, so macOS is not asked
        let sets = seen.now.filter { $0.verb == "setup-set" }.map(\.args); #expect(sets.first?["action"] == "done" && !sets.contains { $0["values"]?["history.on"] != nil })
        let again = guide(.last, isAgain: true), p = store(.agentChose); #expect(again.wantsAlerts(p) == (p.field("notify.on")?.value?.bool == true))
    }
    /// The switches are only on that page. Finishing from an agent's page leaves them alone.
    @Test func anotherWayToTheEndLeavesTheSwitches() async throws {
        let seen = Box<[Request]>([]), (server, s) = try await bench(seen: seen); defer { server.stop() }
        let g = SetupGuide(memory: nil); g.begin(s); g.go(.agent); #expect(await g.finish(s)); #expect(!seen.now.contains { $0.args["values"]?["notify.on"] != nil })
    }

    // MARK: Found nobody
    @Test func aSearchThatFindsNobodySaysWhatToDo() async throws {
        let (server, s) = try await bench(), name = "pages-\(UUID().uuidString)", m = try #require(UserDefaults(suiteName: name)); defer { server.stop(); m.removePersistentDomain(forName: name) }
        let g = SetupGuide(memory: m); g.begin(s); #expect(!g.hasSearched); g.go(.side(.net)); await g.find(s); #expect(g.hasSearched && g.page == .side(.none) && g.previous == .ask(.macs))
        g.add("studio", s); g.go(.ask(.macs)); #expect(g.toInstall(s).map(\.id) == ["studio"] && g.move(s) == .install(then: .ask(.history))); #expect(SetupGuide(memory: m).hasSearched)      // macOS has asked, so it is not explained again
    }

    // MARK: Another Mac's question
    private func asking(_ parts: [SetupChange.Part], from: String? = "pro") -> SettingsPreview { var p = alone; p.report?.asked = SetupRequest(by: "owner", run: nil, fields: parts, same: [], each: true, from: from); return p }
    @Test func anotherMacsQuestionHasItsOwnPage() throws {
        let about: [SetupChange.Part] = [.init("history.on", before: false, after: true), .init("history.place", before: nil, after: .string(Self.nas))], s = store(asking(about)), g = guide(.ask(.macs))
        g.follow(s); #expect(g.page == .far && g.previous == nil && g.move(s) == .wait); let a = try #require(s.report?.waiting); #expect(FarAsked.isAboutCopies(a) && FarAsked.place(a, s.report, s.me!.drives)?.title == "UNAS")
        #expect(!FarAsked.isAboutCopies(try #require(store(asking(about + [.init("access.level", before: "read", after: "manage")])).report?.waiting)))      // more than copies: every choice is shown by itself
        #expect(g.answered(a, nil, s) == false && g.page == .ask(.macs))      // answered, and this Mac's own questions are next
        let agent = guide(.ask(.macs)); agent.follow(store(asking(about, from: nil))); #expect(agent.page == .agent)
    }

    // MARK: The film
    /// What the picture shows is what is so: a Mac that is away sleeps, and nothing smiles before everything is saved.
    @Test func theFilmFollowsTheFacts() {
        let s = store(.three) { for i in $0.macs.indices where $0.macs[i].id == "air" { $0.macs[i].state = .lastKnown } }
        let macs = guide(.ask(.macs)).film(s); #expect(macs.scene == .macs && macs.macs.count == 3 && macs.macs[0].answers && macs.macs.filter { !$0.answers }.map(\.id) == ["air"] && !macs.isFinished)
        let some = guide(.ask(.macs), known: [SettingsPreview.mini, SettingsPreview.air]) { $0.unticked = ["air"] }.film(store(.first)); #expect(some.macs.map(\.id) == ["this", "mini"])      // unticked, it is not in the picture
        #expect(guide(.ask(.history)) { $0.shape = .each; $0.keeps = true; $0.place = Self.ssd }.film(s).place == .each && guide(.ask(.history)).film(store(alone)).place == .onlyThisMac)
        for (level, n) in [("read", 0), ("tasks", 1), ("manage", 2)] { #expect(guide(.ask(.access)) { $0.level = level }.film(s).level == n) }
        let end = guide(.last) { $0.keeps = false }.film(s, isEnding: true); #expect(end.scene == .done && end.isFinished && !end.keeps); #expect(guide(.last).film(s).scene == .agents)
    }
    /// Every page has the film or a small picture, and never two.
    @Test func everyPageHasOnePicture() {
        let s = store(.first), g = guide(.ask(.macs)); for p in [.ask(.macs), .ask(.history), .ask(.access), .last, .side(.drive), .side(.off)] as [SetupGuide.Page] { #expect(g.still(.page(p), s) == nil) }
        for p in [.side(.net), .side(.none), .side(.pick(.mine)), .side(.refused), .agent, .far, .done] as [SetupGuide.Page] { #expect(g.still(.page(p), s) != nil) }; #expect(g.still(.end, s) == nil && g.still(.held, s) != nil && g.still(.down, s) != nil)
    }

    // MARK: Without a pointer
    /// The program that runs the tests is never the one in front, so its windows would not take a key.
    private final class KeyWindow: NSWindow { static weak var last: NSWindow?; override var canBecomeKey: Bool { true }; override var isKeyWindow: Bool { true } }
    private func window(_ v: some View) async throws -> NSWindow {
        let h = NSHostingController(rootView: v); h.sizingOptions = []; let w = KeyWindow(contentViewController: h); w.styleMask = [.titled, .fullSizeContentView]; w.isReleasedWhenClosed = false
        w.setContentSize(AppRoots.setupSize); w.setFrameOrigin(.init(x: -20000, y: -20000)); KeyWindow.last = w; w.orderFrontRegardless(); w.becomeKey(); w.becomeMain(); try await Task.sleep(for: .milliseconds(700)); w.contentView!.layoutSubtreeIfNeeded(); return w
    }
    private func press(_ w: NSWindow, _ code: UInt16, _ c: String) async throws {
        for t in [NSEvent.EventType.keyDown, .keyUp] { let e = try #require(NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)); if t == .keyUp || !w.performKeyEquivalent(with: e) { w.sendEvent(e) } }
        try await Task.sleep(for: .milliseconds(120))
    }
    /// As if this program were the one in front, with macOS's keyboard navigation on or off, for as long as a test types. SwiftUI moves the keys only in a program that is active and in the window that has them.
    /// The person's own setting is not touched, and everything is put back afterwards.
    private func inFront(navigation: Bool, _ body: () async throws -> Void) async rethrows {
        func swap(_ s: Selector, _ block: Any) -> (Method, IMP) { let m = class_getInstanceMethod(NSApplication.self, s)!; return (m, method_setImplementation(m, imp_implementationWithBlock(block))) }
        let all = [swap(#selector(getter: NSApplication.isActive), { _ in true } as @convention(block) (AnyObject) -> Bool), swap(#selector(getter: NSApplication.isFullKeyboardAccessEnabled), { _ in navigation } as @convention(block) (AnyObject) -> Bool),
                   swap(#selector(getter: NSApplication.keyWindow), { _ in MainActor.assumeIsolated { KeyWindow.last } } as @convention(block) (AnyObject) -> NSWindow?)]
        defer { for (m, old) in all { method_setImplementation(m, old) }; KeyWindow.last = nil }; try await body()
    }
    /// One page in a window of its own, Tab so many times, then one key.
    private func typed(_ page: SetupGuide.Page, tabs: Int, _ code: UInt16, _ key: String, closes: @escaping (SetupExit) -> Void = { _ in }) async throws -> SetupGuide {
        let g = guide(page), w = try await window(SetupRoot(store: store(alone), guide: g, close: closes)); defer { w.close() }
        for _ in 0..<tabs { try await press(w, 48, "\t") }; try await press(w, code, key); try await Task.sleep(for: .milliseconds(150)); return g
    }
    /// Every choice and button has its place in the round of Tab, in the order they are read, and the round begins again at the first one. The same with and without macOS's keyboard navigation.
    @Test(arguments: [false, true]) func theQuestionsAnswerToTheKeyboard(navigation: Bool) async throws { try await inFront(navigation: navigation) {
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!), up = String(UnicodeScalar(NSUpArrowFunctionKey)!), access = SetupGuide.Page.ask(.access)
        do { let g = try await typed(access, tabs: 1, 125, down); #expect(g.draft.level == "manage") }; do { let g = try await typed(access, tabs: 1, 126, up); #expect(g.draft.level == "read") }
        do { let g = try await typed(access, tabs: 2, 49, " "); #expect(g.page == .ask(.history)) }; do { let g = try await typed(access, tabs: 3, 49, " "); #expect(g.page == .last) }; do { let g = try await typed(access, tabs: 4, 125, down); #expect(g.draft.level == "manage") }
        do { let g = try await typed(.last, tabs: 1, 49, " "); #expect(g.draft.alerts == false) }; do { let g = try await typed(.last, tabs: 2, 49, " "); #expect(g.draft.login == false) }; do { let g = try await typed(.last, tabs: 3, 49, " "); #expect(g.page == access) }
    } }
    /// Without Tab: Return is the main button, Space presses nothing nobody looked at, and Escape closes.
    @Test(arguments: [false, true]) func returnGoesOnAndEscapeCloses(navigation: Bool) async throws { try await inFront(navigation: navigation) {
        do { let g = try await typed(.ask(.access), tabs: 0, 36, "\r"); #expect(g.page == .last) }; do { let g = try await typed(.ask(.access), tabs: 0, 49, " "); #expect(g.page == .ask(.access)) }
        var closed = 0; _ = try await typed(.ask(.access), tabs: 0, 53, "\u{1B}") { _ in closed += 1 }; #expect(closed == 1)
        _ = try await typed(.ask(.access), tabs: 1, 53, "\u{1B}") { _ in closed += 1 }; #expect(closed == 2)
    } }
}
