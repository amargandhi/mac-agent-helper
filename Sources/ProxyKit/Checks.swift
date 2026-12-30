import Foundation
import HelperCore

/// Where the checks look. The makers' own pages say which address asked them, so no other company is asked through the VPN.
struct CheckSites: Sendable {
    /// Asked through the VPN to see that it works. Two, so that one site being away is not taken for the VPN being down.
    var exit: [URL] = [VPNVendor.openai.mirror!, VPNVendor.anthropic.mirror!]
    /// Asked directly, for this Mac's own address.
    var own = URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!
    var vendor: @Sendable (VPNVendor) -> URL = { $0.mirror ?? URL(string: "https://generativelanguage.googleapis.com/")! }
    /// A page on a chosen website that says who asked, on those that have one.
    var web: @Sendable (String) -> URL = { URL(string: "https://\($0)/cdn-cgi/trace")! }
    var extra: [String] = []          // more arguments for curl, for tests
}
struct Sighting: Sendable { var route: VPNRoute, address: String?, code: String? }

struct Checker: Sendable {
    let gate: Gate, sites: CheckSites

    /// Through a port of its own that takes the same decisions as the app's, for one site only, and is closed again.
    func see(_ url: URL, as app: VPNApp?, bundle: String? = nil, force: Bool = false) async -> Sighting {
        guard let host = url.host(), let port = try? Listener(port: 0, app: app, gate: gate, only: .init(host: host, force: force, bundle: bundle)) else { return Sighting(route: .failed) }
        defer { port.stop() }
        let page = await ask(url, ["--noproxy", "", "--proxy", "http://127.0.0.1:\(port.port)"]), went = port.route ?? .failed
        return Sighting(route: page == nil && went != .stopped ? .failed : went, address: page?.address, code: page?.code)
    }
    /// This Mac's own addresses, without the VPN.
    func own() async -> [String] {
        async let four = ask(sites.own, ["--noproxy", "*", "-4"]), six = ask(sites.own, ["--noproxy", "*", "-6"])
        return await [four?.address, six?.address].compactMap(\.self)
    }
    /// The country a website sees without the VPN.
    func here() async -> String? { await ask(sites.own, ["--noproxy", "*"])?.code }
    private func ask(_ url: URL, _ how: [String]) async -> (address: String?, code: String?)? {
        let r = await Shell.run("/usr/bin/curl", ["--disable", "--silent", "--max-time", "6", "--max-filesize", "65536"] + sites.extra + how + [url.absoluteString], env: ["PATH": "/usr/bin:/bin"], timeout: 7)
        guard r.ok else { return nil }
        func line(_ k: String) -> String? { r.out.split(separator: "\n").first { $0.hasPrefix(k + "=") }.map { String($0.dropFirst(k.count + 1)) } }
        return (line("ip").flatMap { Destination.isIP($0) ? $0 : nil }, line("loc").flatMap { $0.count == 2 && $0.allSatisfy { $0.isASCII && $0.isUppercase } ? $0 : nil })
    }
    /// Only a direct reply in the exit's address family can prove a difference.
    /// Compare the full IPv4 address or the first 64 bits of an IPv6 address.
    static func same(_ a: String?, _ own: [String]) -> Bool? {
        guard let a, !own.isEmpty else { return nil }
        let ipv6 = a.contains(":")
        func network(_ address: String) -> UInt64? {
            guard !address.utf8.contains(0) else { return nil }
            if ipv6 {
                var v = in6_addr()
                guard inet_pton(AF_INET6, address, &v) == 1 else { return nil }
                return withUnsafeBytes(of: v) { $0.loadUnaligned(as: UInt64.self) }
            }
            var v = in_addr()
            return inet_pton(AF_INET, address, &v) == 1 ? UInt64(v.s_addr) : nil
        }
        guard let exit = network(a) else { return nil }
        var result: Bool?
        for address in own {
            guard let direct = network(address) else { continue }
            if direct == exit { return true }
            result = false
        }
        return result
    }
}
extension Sighting {
    init(route: VPNRoute) { self.init(route: route, address: nil, code: nil) }

    /// A proxy connection alone cannot confirm which address a site saw.
    func matches(_ expected: VPNRoute, exit: VPNReport.Exit?) -> Bool? {
        guard route != .failed else { return nil }
        guard route == expected else { return false }
        guard expected == .vpn else { return true }
        guard let exit, let reference = exit.address, let same = exit.same else { return nil }
        guard !same else { return false }
        return Checker.same(address, [reference])
    }
}

/// Wakes one waiter: when it is rung, when the time is up, when its task is cancelled or when another waits instead.
final class Bell: @unchecked Sendable {
    private let lock = NSLock(), clock: Deadlines
    private var rung = false, waiter: CheckedContinuation<Void, Never>?, turn = 0, token: UInt64?
    init(clock: Deadlines = .shared) { self.clock = clock }
    func ring() {
        lock.lock(); let w = waiter; waiter = nil; let t = token; token = nil; if w == nil { rung = true }; lock.unlock()
        if let t { clock.cancel(t) }
        w?.resume()
    }
    private func take() -> Int { lock.lock(); defer { lock.unlock() }; turn += 1; return turn }
    func wait(_ seconds: Double?) async {
        let mine = take()
        await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                lock.lock()
                let old = waiter; waiter = nil; let oldToken = token; token = nil
                let now = rung && mine == turn; if now { rung = false }
                if !now, mine == turn { waiter = c }
                let waits = !now && mine == turn
                lock.unlock()
                if let oldToken { clock.cancel(oldToken) }
                old?.resume(); guard waits else { c.resume(); return }
                if Task.isCancelled { over(mine) }
                else if let seconds {
                    let id = clock.after(seconds) { [weak self] in self?.over(mine) }
                    lock.lock()
                    let keep = mine == turn && waiter != nil
                    if keep { token = id }
                    lock.unlock()
                    if !keep { clock.cancel(id) }
                }
            }
        } onCancel: { over(mine) }
    }
    private func over(_ t: Int) {
        lock.lock()
        let w = t == turn ? waiter : nil
        let tok: UInt64?
        if w != nil { waiter = nil; tok = token; token = nil } else { tok = nil }
        lock.unlock()
        if let tok { clock.cancel(tok) }
        w?.resume()
    }
}
