import Foundation
import HelperCore

/// The macOS proxy setting for desktop apps, and the way back from it.
protocol DesktopProxying: Sendable {
    /// Adds our proxy file to every connected network service that has no proxy of its own. Safe to call again, for example on a new network.
    /// One of our files that is already in use is changed for this one directly, so that nothing goes direct in between.
    /// `ask`: a person did this, so macOS may ask for an administrator, once for every network. Without it, a service that needs one is only named in `left`.
    func install(_ pac: String, ask: Bool) async throws -> VPNReport.Desktop
    /// Puts back only what is still ours. Throws while anything is not proven to be back, and `turnedDown` when all that is missing is an administrator's yes.
    func restore(ask: Bool) async throws
    /// Gets an administrator's yes beforehand, when `pac` (nil: the old setting) needs one, so that nothing else has to wait for the person. What comes back does not ask again.
    func asked(for pac: String?) async throws -> any DesktopProxying
    /// Whether macOS tells apps to ask at `pac` at this moment. False also when a connection with settings of its own is in use, or another VPN app. Nil: a test copy, which does not look.
    func isTold(_ pac: String) -> Bool?
}
extension DesktopProxying {
    func install(_ pac: String) async throws -> VPNReport.Desktop { try await install(pac, ask: false) }
    func restore() async throws { try await restore(ask: false) }
    func asked(for pac: String?) async throws -> any DesktopProxying { self }
    func isTold(_ pac: String) -> Bool? { nil }
}
struct MacDesktop: DesktopProxying {
    /// `written`: our value reached the settings. Until then the service has not changed.
    private struct Entry: Codable { var id: String, name: String, was: AutoProxy, written = false }
    private struct Journal: Codable { var pac: String, services: [Entry], before: [String]? = nil      // before: our earlier files that some service may still use
        func isOurs(_ url: String?) -> Bool { url == pac || url.map { before?.contains($0) == true } == true } }
    var prefs: any NetworkPrefs = MacNetworkPrefs(), file = Paths.secrets.appending(path: ".vpn-desktop.json")
    /// A second copy of the helper, or a test, never touches the Mac's settings.
    private var hasYes = false
    var isolated = ProcessInfo.processInfo.environment["AGENTHELPER_HOME"] != nil

    private func journal() throws -> Journal? {
        do { return try PrivateFile.readIfPresent(file).map { try JSONDecoder().decode(Journal.self, from: $0) } }
        catch { throw Failure(.failed, "Couldn’t read the VPN recovery record, so the macOS proxy settings were not checked.", fix: "Check access to the helper’s folder, then turn the VPN off again.") }
    }
    private func save(_ j: Journal) throws { try PrivateFile.prepare(file.deletingLastPathComponent()); try PrivateFile.write(JSONEncoder().encode(j), to: file, replace: true) }

    func install(_ pac: String, ask: Bool) async throws -> VPNReport.Desktop {
        if isolated { return .init(left: [.init("Every network", "This is a test copy. The Mac’s settings were left alone.")]) }
        var out = VPNReport.Desktop(), isNew = false, j = try journal() ?? Journal(pac: pac, services: []), prefs = self.prefs
        if ask, !hasYes, try needs(pac, j) { prefs = try await yes() }
        if j.pac != pac || j.before != nil {
            if j.pac != pac { j.before = (j.before ?? []).filter { $0 != pac } + [j.pac]; j.pac = pac; try save(j) }
            var behind = false
            for (i, e) in j.services.enumerated() {
                do { if let s = try prefs.find(e.id), s.now.url != pac, j.isOurs(s.now.url) { guard s.now.enabled == 1 else { behind = true; continue }; try prefs.change(e.id, from: s.now, to: .init(url: pac, enabled: 1)); j.services[i].written = true; isNew = true } } catch { behind = true }
            }
            if !behind { j.before = nil }; try save(j)
        }
        guard let all = try? ask ? prefs.all() : prefs.active() else { return .init(left: [.init("Every network", "Couldn’t check the proxy settings. Review Network settings.")]) }
        for s in all {
            let name = Text.safe(s.name, max: 40), ours = AutoProxy(url: pac, enabled: 1), at = j.services.firstIndex { $0.id == s.id }
            if s.now == ours, at != nil { if !j.services[at!].written { j.services[at!].written = true; try save(j) }; out.on.append(name); continue }
            if s.now.url != pac, j.isOurs(s.now.url), s.now.enabled == 1 { out.left.append(.init(name, "Needs permission. Open Network settings.")); continue }
            if let at, j.services[at].written { out.left.append(.init(name, "Changed since the VPN was turned on. Left unchanged.")); continue }
            if s.busy { out.left.append(.init(name, "Already uses a proxy. Left unchanged.")); continue }
            // Written down before it is changed, so that a crash in between can still be put right.
            if let at { j.services[at] = Entry(id: s.id, name: name, was: s.now) } else { j.services.append(Entry(id: s.id, name: name, was: s.now)) }
            try save(j); let i = j.services.firstIndex { $0.id == s.id }!
            if (try? prefs.change(s.id, from: s.now, to: ours)) != nil { j.services[i].written = true; try save(j); out.on.append(name); isNew = true }
            else {
                // Only forgotten when it is certain that nothing changed.
                if let now = try? prefs.find(s.id), now.now.url != pac { j.services.remove(at: i) } else { j.services[i].written = true }
                try save(j); out.left.append(.init(name, "Needs permission. Open Network settings."))
            }
        }
        // macOS passes it on to the apps a moment later.
        if isNew { for _ in 0..<15 where isTold(pac) == false { try await Task.sleep(for: .milliseconds(100)) } }
        return out
    }
    func isTold(_ pac: String) -> Bool? { isolated ? nil : prefs.told() == AutoProxy(url: pac, enabled: 1) }
    private static func apart<T: Sendable>(_ f: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in let t = Thread { c.resume(with: Result { try f() }) }; t.name = "AgentHelper.vpn.ask"; t.start() }
    }
    /// Only asked when there is something to change. macOS waits for the person, so not on a thread that others need.
    private func needs(_ pac: String?, _ j: Journal?) throws -> Bool {
        guard let pac else { return j.map { j in j.services.contains { e in (try? prefs.find(e.id)).flatMap(\.self).map { j.isOurs($0.now.url) } ?? false } } == true }
        return try prefs.all().contains { s in !(s.now.enabled == 1 && s.now.url == pac) && (!s.busy || j?.isOurs(s.now.url) == true) }
    }
    private func yes() async throws -> any NetworkPrefs { let p = prefs; return try await Self.apart { try p.asking() } }
    func asked(for pac: String?) async throws -> any DesktopProxying {
        guard !isolated, try needs(pac, try journal()) else { return self }; var d = self; d.prefs = try await yes(); d.hasYes = true; return d
    }
    func restore(ask: Bool) async throws {
        guard !isolated, var j = try journal() else { return }
        var left: [Entry] = [], refused = 0, prefs = self.prefs
        if ask, !hasYes, try needs(nil, j) { prefs = try await yes() }
        for e in j.services { do { try await putBack(e, j, prefs) } catch { left.append(e); if case ProxyError.turnedDown = error { refused += 1 } } }
        if !left.isEmpty, refused == left.count { j.services = left; try save(j); throw ProxyError.turnedDown }
        guard left.isEmpty else { j.services = left; try save(j); throw Failure(.failed, "Couldn’t restore the proxy setting of \(Text.safe(left[0].name, max: 40)).", fix: "Check Network settings, then turn the VPN off again.", retry: "safe") }
        try FileManager.default.removeItem(at: file)
    }
    private func putBack(_ e: Entry, _ j: Journal, _ prefs: any NetworkPrefs) async throws {
        guard let s = try prefs.find(e.id) else { return }                          // the service was deleted
        if s.now == e.was { try prefs.apply() }                                     // perhaps saved before a crash and never applied
        else if j.isOurs(s.now.url) { try prefs.change(e.id, from: s.now, to: s.now.enabled == 1 ? e.was : AutoProxy(url: e.was.url, enabled: 0)) }
        else { return }                                                             // somebody chose another since: theirs stays
        for i in 0..<20 { if i > 0 { try await Task.sleep(for: .milliseconds(100)) }; if let n = prefs.inEffect(e.id), !(n.enabled == 1 && j.isOurs(n.url)) { return } }
        throw ProxyError.settings
    }
}
