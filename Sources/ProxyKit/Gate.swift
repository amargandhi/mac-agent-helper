import Foundation
import HelperCore

/// One decision for every connection: through the VPN, straight out, or refused. Shared by all the ports.
/// Only secure connections (port 443) to the makers' own sites may use the VPN. Anything else a chosen app asks for goes direct.
final class Gate: @unchecked Sendable {
    enum Health { case connecting, up, down }
    struct Plan: Sendable {
        var on = false, direct = false                          // direct: a person chose to go direct if the VPN drops
        var apps: Set<VPNApp>? = nil                            // nil: chosen by vendor, whichever app asks
        var sites = SplitRules.none
        var chosen: Chosen? = nil                               // each app and each website by itself. `apps` is nil then, and `sites` is everything any of them may use
    }
    /// Who is asking: the port's own app, or for the desktop port the app that macOS says it is.
    struct From: Sendable, Equatable { var app: VPNApp?, bundle: String?
        init(_ app: VPNApp?, _ bundle: String? = nil) { self.app = app ?? bundle.flatMap(VPNApp.ofBundle); self.bundle = bundle }
        var id: String? { app?.id ?? bundle } }
    struct Chosen: Sendable, Equatable {
        var through: Set<String> = [], without: Set<String> = [], browsers: Set<String> = [], others: Set<String> = [], web = SplitRules.none      // others: found here, and not a browser
        /// By destination: these providers' sites go through from every chosen app, and the others' go direct. So T3 Code's Claude can use the VPN while its Codex goes direct.
        var providers: Set<VPNVendor> = Set(VPNVendor.allCases)
        /// Claude Code as the Claude app starts it. It comes to the desktop port under a name of its own, and belongs to both.
        static let inClaude = "com.anthropic.claude-code"
        /// For a chosen app a provider's site goes by the provider's yes or no, even when it is also listed as a website: found in review, a provider turned off still went through.
        /// Browsers keep their websites as ticked.
        private func site(_ host: String) -> Bool { VPNVendor.of(host).map(providers.contains) ?? web.matches(host) }
        func covers(_ host: String, _ f: From) -> Bool {
            if f.app == nil, f.bundle == Self.inClaude { return covers(host, From(.claudeApp)) || covers(host, From(.claude)) }
            if let a = f.app { return through.contains(a.id) && site(host) }
            // Nobody can say whose it is: what was chosen for any app that comes this way never goes direct by mistake.
            guard let id = f.bundle else { return web.matches(host) || !desktop.isEmpty && VPNVendor.of(host).map(providers.contains) == true }
            guard web.matches(host) else { return false }
            // An app chosen by its bundle ID alone: the provider's no wins over its websites, as for ours (found in review).
            if through.contains(id) { return VPNVendor.of(host).map(providers.contains) != false }
            return !without.contains(id) && (browsers.contains(id) || !others.contains(id))      // one that is new here counts as a browser until it was looked at
        }
        private var desktop: [VPNApp] { VPNApp.allCases.filter { !$0.bundles.isEmpty && through.contains($0.id) } }
        /// What macOS is told to ask us about: the websites, and the chosen providers' sites while a chosen app has a window.
        var pac: [String] { var all = web.domains; for v in desktop.isEmpty ? [] : VPNVendor.allCases.filter(providers.contains) { all += v.sites.filter { !all.contains($0) } }; return all }
    }
    private struct Key: Hashable { let app: String?, vendor: VPNVendor? }

    private let lock = NSLock()
    private var plan = Plan(), exit: (any VPNExit)?, health = Health.connecting, round = 0, ours: Set<UInt16> = []
    private var seats: [ObjectIdentifier: VPNApp?] = [:]      // who holds a place in the VPN, from before it is asked for until the connection has ended
    private var seen: [Key: VPNReport.Seen] = [:], back: VPNReport.Seen?
    private var open: [ObjectIdentifier: (socket: Socket, route: VPNRoute, matched: Bool, task: Bool)] = [:]
    private var verifiedAt: Date?, proof = 0, lastTask = Date.distantPast
    private var us: Bool { verifiedAt.map { (0...120).contains(Date().timeIntervalSince($0)) } == true }
    private var busy: Bool { Date().timeIntervalSince(lastTask) < 120 || open.values.contains { $0.task } }
    var checkingTasks: Bool { locked { busy } }
    /// Called when a connection through the VPN fails. Never called with the lock held.
    var changed: @Sendable () -> Void = {}
    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    /// A new plan starts its proof again. Connections that would now take another way are closed, and the app opens them again.
    func start(_ p: Plan) {
        let cut: [Socket] = locked {
            let same = plan.apps == p.apps && plan.sites.domains == p.sites.domains && plan.chosen == p.chosen
            defer { plan = p; exit = nil; health = .connecting; round += 1; seen = [:]; back = nil; verifiedAt = nil; proof += 1 }
            // Off: only what used the VPN. On: also what went direct and should not have. A new list: everything on it.
            return open.values.filter { $0.route == .vpn || p.on && ($0.matched || !same) }.map(\.socket)
        }
        cut.forEach { $0.interrupt() }
    }
    /// The apps on this Mac have changed. Not a new choice, so nothing is cut or proven again.
    func know(browsers: Set<String>, others: Set<String>) { locked { plan.chosen?.browsers = browsers; plan.chosen?.others = others } }
    func use(_ e: (any VPNExit)?) { locked { exit = e } }
    var state: (health: Health, on: Bool) { locked { (health, plan.on) } }
    func set(_ h: Health, verifiedUS: Bool = false) {
        let cut: [Socket] = locked {
            let recovered = plan.on && h == .up && health == .down
            health = h
            let verified = h == .up && verifiedUS
            verifiedAt = verified ? Date() : nil
            if !verified { proof += 1 }
            return open.values.filter { $0.task && !verified || recovered && $0.route == .direct && $0.matched }.map(\.socket)
        }
        cut.forEach { $0.interrupt() }
    }
    func matches(_ t: Destination, _ from: From) -> Bool { locked { matching(t, from) } }
    private func matching(_ t: Destination, _ from: From) -> Bool { if let c = plan.chosen { return c.covers(t.host, from) }; let app = from.app; return plan.sites.matches(t.host) && (plan.apps == nil || app.map(plan.apps!.contains) == true) }

    /// Of the engine's 32 places, one app can have 20 and all apps 24, so that no app shuts out the others and a check can always be made.
    static func most(_ places: Int) -> (app: Int, all: Int) { (places * 5 / 8, places * 3 / 4) }
    private func sit(_ client: Socket, _ app: VPNApp?, _ places: Int?) throws {
        guard let most = places.map(Self.most) else { return }
        try lock.withLock { guard seats.count < most.all, seats.values.filter({ $0 == app }).count < most.app else { throw ProxyError.full }; seats[ObjectIdentifier(client)] = .some(app) }
    }
    /// Gives its place back.
    func rise(_ client: Socket) { locked { _ = seats.removeValue(forKey: ObjectIdentifier(client)) } }

    struct Way { let socket: Socket, route: VPNRoute, matched: Bool, round: Int; var taskProof: Int? }
    func connect(_ t: Destination, _ from: From, for client: Socket, check: Listener.Check?, task: Bool = false, dial: Dial) throws -> Way {
        rise(client); let app = from.app
        let force = check?.force == true
        let (matched, plan, exit, health, round, ticket, wake) = locked {
            let wake = task && !busy
            if task { lastTask = Date() }
            return (matching(t, from) || force, self.plan, self.exit, self.health, self.round, task && us ? proof : nil, wake)
        }
        if wake { changed() }
        if task {
            guard matched, plan.on, ticket != nil, check == nil else { throw ProxyError.unavailable }
        } else if !matched || !plan.on || !force && plan.direct && health == .down {
            return Way(socket: try dial(t), route: .direct, matched: matched, round: round)
        }
        do {
            guard t.port == 443, let exit else { throw ProxyError.unavailable }
            if check == nil { try sit(client, app, exit.places) }
            return Way(socket: try exit.connect(t), route: .vpn, matched: true, round: round, taskProof: ticket)
        } catch ProxyError.full { throw ProxyError.full } catch {
            rise(client)                                        // while a desktop app's connection is kept waiting, others may use the place
            if check == nil { note(from, t, .stopped, bytes: 0, first: true, round: round); if t.port == 443 { changed() } }
            throw ProxyError.unavailable
        }
    }
    /// False when the plan changed while this connection was being made.
    func keep(_ w: Way, client: Socket) -> Bool {
        locked {
            guard w.round == round, !(w.matched && w.route == .direct && plan.on && !(plan.direct && health == .down)) else { return false }
            if let ticket = w.taskProof, !us || ticket != proof { return false }
            open[ObjectIdentifier(client)] = (client, w.route, w.matched, w.taskProof != nil); return true
        }
    }
    func drop(_ client: Socket) { rise(client); locked { open[ObjectIdentifier(client)] = nil } }
    /// Something came back. Only the vendor, the way it went, the time and the size are kept.
    func note(_ from: From, _ t: Destination, _ route: VPNRoute, bytes: Int, first: Bool, round: Int) {
        locked {
            guard round == self.round, plan.on else { return }
            let k = Key(app: plan.chosen == nil ? from.app?.id : from.id, vendor: VPNVendor.of(t.host)), old = seen[k].flatMap { $0.route == route ? $0 : nil }
            seen[k] = .init(vendor: k.vendor, route: route, at: Date(), count: (old?.count ?? 0) + (first ? 1 : 0), bytes: (old?.bytes ?? 0) + bytes)
            if route == .vpn, bytes > 0 { back = seen[k] }      // only a check may say that the VPN is up
        }
    }
    var returned: VPNReport.Seen? { locked { back } }
    /// The makers' sites count before any other.
    func last(_ app: String?) -> VPNReport.Seen? {
        locked { let mine = seen.filter { $0.key.app == app }.values; return (mine.filter { $0.vendor != nil }.max { $0.at < $1.at }) ?? mine.max { $0.at < $1.at } }
    }

    // MARK: Apps that were opened while nobody was here
    private var astray: [OpenApp] = []
    /// They found nobody at our port, so they may go direct for hours. Each stays here until it has come to us, or was closed.
    func missed(_ a: [OpenApp]) { locked { astray = a } }
    var strays: [OpenApp] { locked { astray } }
    func keepStrays(_ isOpen: (OpenApp) -> Bool) -> [OpenApp] { locked { astray.removeAll { !isOpen($0) }; return astray } }
    func came(_ from: From) { locked { astray.removeAll { $0.id == from.id } } }

    // MARK: The desktop port and the proxy file
    func own(_ ports: [UInt16]) { locked { ours = Set(ports) } }
    func isOurs(_ port: UInt16) -> Bool { locked { ours.contains(port) } }
    /// The address of this file stays the same with a yes or no for each app, because macOS asks for an administrator at each change of it. So it does not depend on the switch either: what it names comes here, and goes direct while the VPN is off.
    func pac(_ port: UInt16) -> String { locked { plan.chosen.map { (try? SplitRules($0.pac)) ?? .none } ?? (plan.on && plan.apps == nil ? plan.sites : .none) }.pac(port) }
    var tellsApart: Bool { locked { plan.chosen != nil } }
    var asksDesktop: Bool { locked { plan.chosen.map { !$0.pac.isEmpty } ?? (plan.apps == nil) } }
}
