import AppKit
import SwiftUI
import HelperCore

// "Open this account", from its row in the panel: a button under the pointer for the usual thing, and a right-click menu for the rest.

enum OpenWords {
    static func inTerminal(_ t: String) -> String { tight(say("Open.inTerminal", t), t) }
    /// The Chinese lines have a space on both sides of a name, which is right for Latin letters only.
    static func tight(_ line: String, _ name: String) -> String {
        guard let r = line.range(of: name), let a = name.unicodeScalars.first, let z = name.unicodeScalars.last else { return line }
        func isWide(_ u: Unicode.Scalar) -> Bool { (0x2E80...0x9FFF).contains(u.value) || (0xF900...0xFAFF).contains(u.value) }
        var before = line[..<r.lowerBound], after = line[r.upperBound...]
        if isWide(a), before.last == " " { before.removeLast() }; if isWide(z), after.first == " " { after.removeFirst() }
        return before + name + after
    }
    static let carryOn = say("Open.carryOn"), project = say("Open.project"), on = say("Open.on"), apps = say("Open.apps"), copy = say("Open.copy"), terminal = say("Open.terminal")
    static let home = say("Open.home"), looking = say("Open.looking"), noProjects = say("Open.noProjects"), noChat = say("Open.noChat")
    static func automatic(_ t: String?) -> String { t.map { say("Open.automatic", $0) } ?? say("Open.automatic.automatic") }
    static func open(_ t: String) -> String { tight(say("Open.open", t), t) }
    static func place(_ mac: String?, _ folder: String?, _ carryOn: Bool) -> String { PanelWords.join([mac.map { say("Open.place", PanelWords.quote($0)) }, folder ?? say("Open.place.homeFolder"), carryOn ? say("Open.place.lastChat") : nil]) }
    static let notHere = say("Open.notHere")
    static func note(_ n: AccountApp.Note) -> String { switch n { case .otherAccount: say("Open.otherAccount") } }
    static func noTool(_ p: Provider, _ mac: String) -> String { say("Open.noTool", p.commandTitle, PanelWords.quote(mac)) }
}

/// Finds out where accounts can be opened, opens them, and remembers the last choice for each.
@MainActor @Observable final class OpenAccountStore {
    static let shared = OpenAccountStore()
    private(set) var problem: [String: String] = [:]
    private(set) var busy: Set<String> = []
    private(set) var terminals: [TerminalApp] = []
    private(set) var chosen: String?
    private(set) var places: [String: OpenPlace] = [:]
    @ObservationIgnored private var asked: [String: Date] = [:]
    @ObservationIgnored private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var terminal: TerminalApp? { Terminals.pick(chosen, from: terminals) }

    // MARK: The last choice
    private static let key = "openAccount.last"
    /// Whatever was picked last for this account, as far as it can still be done.
    /// Under a Mac, it is that Mac: the last choice is only kept when it was made there, because its folder may not be on this one.
    func usual(_ id: String, on macs: [String], under mac: String?) -> OpenChoice {
        let c = usual(id, on: macs); guard let mac, macs.contains(mac), c.mac != mac else { return c }; return OpenChoice(mac: mac, app: saved[id] == nil ? c.app : nil)
    }
    func usual(_ id: String, on macs: [String]) -> OpenChoice {
        // Antigravity's limits and chats are in its app, so that is the usual thing until something else was picked.
        guard var c = saved[id] else { return OpenChoice(app: id.hasPrefix("antigravity/") && AccountApp.here("antigravity") != nil ? "antigravity" : nil) }
        if let m = c.mac, !macs.contains(m) { c = OpenChoice() }
        return c
    }
    func remember(_ id: String, _ c: OpenChoice) { var all = saved; all[id] = c; if let d = try? JSONEncoder().encode(all) { defaults.set(d, forKey: Self.key) } }
    private var saved: [String: OpenChoice] { defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: OpenChoice].self, from: $0) } ?? [:] }

    // MARK: Asking
    /// Asked when the pointer reaches a row, so the menu is ready. An answer is good for half a minute.
    /// `on` is the Mac the row is under, when it is under one.
    func load(_ id: String, _ model: AppModel, on: String? = nil) async {
        guard !model.isPreview, let m = Self.mac(on ?? usual(id, on: Self.macs(id, model).map(\.id)).mac, id, model)?.id else { return }
        let key = Self.key(id, m); guard asked[key].map({ Date().timeIntervalSince($0) > 30 }) ?? true else { return }
        asked[key] = Date(); await loadTerminals(model)
        if let p = try? await place(id, mac: m, model) { places[key] = p }
    }
    private static func key(_ id: String, _ mac: String) -> String { mac + " " + id }
    /// What is known about this account on that Mac.
    func known(_ id: String, on mac: String?) -> OpenPlace? { mac.flatMap { places[Self.key(id, $0)] } }
    private func loadTerminals(_ model: AppModel) async {
        let found = await Task.detached(priority: .userInitiated) { Terminals.found() }.value; if found != terminals { terminals = found }
        if let c = try? await model.send("config").data { chosen = c["terminal"]?.string }
    }
    private func place(_ id: String, mac: String, _ model: AppModel) async throws -> OpenPlace {
        guard let d = try await model.send("open-account", ["account": .string(id), "mac": .string(mac)]).data else { throw Failure(.failed, say("OpenAccountMenu.theHelperDidNot")) }
        let p = try Wire.decode(OpenPlace.self, from: d)
        guard p.mac.id == mac else { throw Failure(.failed, say("OpenAccountMenu.theHelperNamedAnother")) }; return p
    }
    /// The Mac it opens on, which is also the one the menu names: the one picked before, else this one, else one that answers.
    static func mac(_ picked: String?, _ id: String, _ model: AppModel) -> OpenMac? {
        let all = macs(id, model), up = Set(model.fleet?.macs.filter { $0.state == .live }.map(\.id) ?? [])
        return all.first { $0.id == picked } ?? all.first { $0.id == model.me?.id } ?? all.first { up.contains($0.id) } ?? all.first
    }
    /// Never another Mac than the one shown, even if the account has just been signed out there.
    private func target(_ shown: String?, _ id: String, _ model: AppModel) throws -> String {
        guard let m = Self.mac(shown, id, model), shown == nil || m.id == shown else { throw Failure(.notFound, OpenWords.notHere) }; return m.id
    }
    static func macs(_ id: String, _ model: AppModel) -> [OpenMac] {
        guard let f = model.fleet, let a = f.accounts.first(where: { $0.id == id }) else { return [] }
        return f.macs.filter { a.signedInOn.contains($0.id) }.map { OpenMac(id: $0.id, title: Text.safe($0.title, max: 30)) }
    }

    // MARK: Doing
    /// `shown`: the Mac the menu named, which the choice itself leaves open when it is only the usual one.
    func open(_ id: String, _ c: OpenChoice, _ s: PanelStore, shown: String? = nil) {
        act(id) { [self] in
            if let word = c.app {
                guard let p = Provider(rawValue: String(id.prefix { $0 != "/" })), let app = AccountApp.all(for: p, on: known(id, on: c.mac ?? shown ?? Self.mac(nil, id, s.model)?.id)).first(where: { $0.id == word }) else { throw Failure(.notFound, say("OpenAccountMenu.thatAppIsNot")) }
                try await app.open()
            } else {
                await loadTerminals(s.model)
                guard let t = terminal else { throw Failure(.notFound, say("OpenAccountMenu.noTerminalWasFound")) }
                try await OpenAccount.openWindow(try await place(id, mac: target(shown ?? c.mac, id, s.model), s.model), c, in: t)
            }
            remember(id, c); s.links.close()
        }
    }
    /// The maker's app, from the words that say its limit is there.
    func open(app word: String, for id: String, _ s: PanelStore) {
        act(id) { guard let app = AccountApp.here(word) else { throw Failure(.notFound, say("OpenAccountMenu.thatAppIsNot")) }; try await app.open(); s.links.close() }
    }
    /// The maker's own sign-in, in the chosen terminal. For another Mac over SSH, by the name saved for it.
    func signIn(_ p: Provider, on mac: String, _ s: PanelStore) {
        act(PanelPicture.SignIn(provider: p, mac: mac, text: "").id) { [self] in
            await loadTerminals(s.model); var host: String?
            if mac != s.model.fleet?.me {
                let all = try await s.model.send("config").data?["peers"].flatMap { try? Wire.decode([PeerSpec].self, from: $0) } ?? []
                guard let h = all.first(where: { $0.id == mac })?.hosts.first else { return s.activate(.showMac(mac)) }; host = h
            }
            guard let t = terminal else { throw Failure(.notFound, say("OpenAccountMenu.noTerminalWasFound")) }
            try await OpenAccount.openSignIn(p, host: host, in: t); s.links.close()
        }
    }
    func copy(_ id: String, _ c: OpenChoice, _ s: PanelStore, shown: String? = nil) {
        act(id) { [self] in
            let line = try OpenAccount.command(try await place(id, mac: target(shown ?? c.mac, id, s.model), s.model), project: c.project, carryOn: c.carryOn)
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(line, forType: .string)
        }
    }
    func choose(terminal word: String, for id: String, _ s: PanelStore) { act(id) { [self] in try await s.model.send("setup-set", ["values": .object(["accounts.terminal": .string(word)])]); chosen = word == "auto" ? nil : word } }
    private func act(_ id: String, _ f: @escaping @MainActor () async throws -> Void) {
        guard !busy.contains(id) else { return }
        busy.insert(id); problem[id] = nil
        Task { do { try await f() } catch { problem[id] = AppModel.words(error) }; busy.remove(id) }
    }
}

/// The right-click menu. Real AppKit, like the panel's other menus.
@MainActor enum OpenAccountMenu {
    static func menu(_ id: String, _ s: PanelStore, _ o: OpenAccountStore, under: String? = nil) -> NSMenu {
        let m = PanelMenu(); fill(m, id, s, o, under: under)
        // Anything still being looked up is put in while the menu is open, without closing the submenu somebody is in.
        if let p = provider(id)?.rawValue { Task { await StatusPages.shared.look([p], s.model); let new = PanelMenu(); fill(new, id, s, o, under: under); m.become(new) } }
        Task { let before = o.places, t = o.terminals; await o.load(id, s.model, on: under); if o.places != before || o.terminals != t { let new = PanelMenu(); fill(new, id, s, o, under: under); m.become(new) } }
        return m
    }
    private static func provider(_ id: String) -> Provider? { Provider(rawValue: String(id.prefix { $0 != "/" })) }
    static func fill(_ m: PanelMenu, _ id: String, _ s: PanelStore, _ o: OpenAccountStore, under: String? = nil) {
        guard let provider = provider(id) else { return }
        let macs = OpenAccountStore.macs(id, s.model), usual = o.usual(id, on: macs.map(\.id), under: under), me = s.model.me?.id
        let mac = OpenAccountStore.mac(usual.mac, id, s.model), there = o.known(id, on: mac?.id)
        let title = o.terminal?.title ?? OpenWords.terminal, ready = mac != nil && !s.framePart.down && !o.busy.contains(id) && (there == nil || there?.tool != nil)
        func start(_ project: String?, _ carryOn: Bool, on: String? = usual.mac) { o.open(id, OpenChoice(mac: on, project: project, carryOn: carryOn), s, shown: on ?? mac?.id) }

        m.add(PanelWords.rename, enabled: !s.framePart.down) { Renaming.shared.open = PanelStore.nameKey(under.map { .signedIn(mac: $0, account: id) } ?? .account(id)) }
        m.addItem(.separator())
        m.add(OpenWords.inTerminal(title), note: mac == nil ? OpenWords.notHere : there != nil && there?.tool == nil ? OpenWords.noTool(provider, mac!.title) : OpenWords.place(mac?.id == me ? nil : mac?.title, usual.project.map(short), usual.carryOn), enabled: ready) { start(usual.project, usual.carryOn) }
        let last = there?.projects.first { $0.chats }
        if there == nil || last != nil { m.add(OpenWords.carryOn, note: last.map { short($0.path) }, enabled: ready && last != nil) { start(last?.path, true) } }
        let list = PanelMenu()
        list.add(OpenWords.home, on: usual.project == nil, enabled: ready) { start(nil, false) }
        for x in there?.projects ?? [] { list.add(short(x.path), on: usual.project == x.path, enabled: ready) { start(x.path, false) } }
        if there == nil { list.add(OpenWords.looking, enabled: false) {} } else if there?.projects.isEmpty == true { list.add(OpenWords.noProjects, enabled: false) {} }
        m.add(OpenWords.project, enabled: ready, menu: list) {}
        if macs.count > 1 {
            let on = PanelMenu(); for x in macs { on.add(x.title, on: x.id == mac?.id, enabled: !s.framePart.down) { start(nil, false, on: x.id) } }     // a folder on one Mac may not be on another
            m.add(OpenWords.on, menu: on) {}
        }
        let apps = AccountApp.all(for: provider, on: there)
        if !apps.isEmpty { m.addItem(.separator()); m.addItem(.sectionHeader(title: OpenWords.apps)); for a in apps { m.add(OpenWords.open(a.title), note: a.note.map(OpenWords.note)) { o.open(id, OpenChoice(mac: usual.mac, project: usual.project, carryOn: usual.carryOn, app: a.id), s) } } }
        m.addItem(.separator())
        m.add(OpenWords.copy, enabled: ready) { o.copy(id, usual, s, shown: mac?.id) }
        let which = PanelMenu(); which.add(OpenWords.automatic(Terminals.pick(nil, from: o.terminals)?.title), on: o.chosen == nil) { o.choose(terminal: "auto", for: id, s) }
        for t in o.terminals { which.add(t.title, on: o.chosen == t.word) { o.choose(terminal: t.word, for: id, s) } }
        m.add(OpenWords.terminal, enabled: !s.framePart.down, menu: which) {}
        if ProviderPage.byID[provider.rawValue] != nil { m.addItem(.separator()); m.add(say("Status.page"), note: StatusPages.shared.note(provider.rawValue)) { StatusPages.open(provider.rawValue) } }
    }
    static func short(_ path: String) -> String { let h = NSHomeDirectory(); return Text.safe(path.hasPrefix(h + "/") ? "~" + path.dropFirst(h.count) : path, max: 60) }
}

/// Lets every ordinary click through to the row, and answers only a right click.
private struct RightClick: NSViewRepresentable {
    let menu: () -> NSMenu
    final class Catcher: NSView {
        var make: (() -> NSMenu)?
        override func hitTest(_ p: NSPoint) -> NSView? {
            guard let e = NSApp.currentEvent, e.type == .rightMouseDown || e.type == .leftMouseDown && e.modifierFlags.contains(.control) else { return nil }
            return super.hitTest(p)
        }
        override func menu(for event: NSEvent) -> NSMenu? { make?() }
    }
    func makeNSView(context: Context) -> Catcher { let v = Catcher(); v.make = menu; return v }
    func updateNSView(_ v: Catcher, context: Context) { v.make = menu }
}

extension View {
    /// A right click anywhere on it opens this menu.
    func asksMenu(_ menu: @escaping () -> NSMenu) -> some View { overlay { RightClick(menu: menu) } }
}
/// The right click on an account's row, and what went wrong with the last try to open it.
struct OpenAccountControl: ViewModifier {
    let store: PanelStore, account: String, under: String?, open = OpenAccountStore.shared
    private var isReal: Bool { OpenAccount.isAccount(account) && !store.isInert }
    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            content
            if let p = open.problem[account] { PanelNoteLine(text: p, level: .critical).textSelection(.enabled).padding(.horizontal, PanelLook.pad).padding(.bottom, 6) }
        }
        .overlay { if isReal { RightClick { OpenAccountMenu.menu(account, store, open, under: under) } } }
        .onHover { if $0, isReal { Task { await open.load(account, store.model, on: under) } } }      // so the menu is whole when it is asked for
    }
}
extension View { func opensAccount(_ id: String, _ store: PanelStore, under mac: String? = nil) -> some View { modifier(OpenAccountControl(store: store, account: id, under: mac)) } }

/// In the open account: the usual way in, and a button for the rest, so nobody has to know of the right click.
struct PanelOpenButtons: View {
    let store: PanelStore, account: String, under: String?, open = OpenAccountStore.shared
    private var usual: OpenChoice { open.usual(account, on: OpenAccountStore.macs(account, store.model).map(\.id), under: under) }
    private var label: String { usual.app.flatMap { w in AccountApp.all(for: Provider(rawValue: String(account.prefix { $0 != "/" })) ?? .claude, on: nil).first { $0.id == w }?.title }.map(OpenWords.open) ?? OpenWords.inTerminal(open.terminal?.title ?? OpenWords.terminal) }
    var body: some View {
        if OpenAccount.isAccount(account) {
            HStack(spacing: 4) {
                if !store.framePart.down, !OpenAccountStore.macs(account, store.model).isEmpty { Button(label) { if !store.isInert { open.open(account, usual, store) } }.disabled(open.busy.contains(account)).fixedSize() }
                IconButton(PanelWords.accountOptions, symbol: Symbols.more) { if !store.isInert { OpenAccountMenu.menu(account, store, open, under: under).popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) } }.spot("account dots", store)
            }
        }
    }
}
