import Foundation
import HelperCore
import SystemConfiguration

/// The VPNs set up in macOS, and whether each is connected. A tunnel's name is never taken as proof of one.
final class AwakeVPN: @unchecked Sendable {
    struct One: Equatable, Sendable { var title: String, connected: Bool? }
    private let service: VPNConnections, answer: LateAnswer<[String: One]>
    var changed: (@Sendable () -> Void)? {
        get { service.changed }
        set { service.changed = newValue }
    }

    init(most: TimeInterval = 1, read: (@Sendable () -> [String: One])? = nil) {
        let service = VPNConnections()
        self.service = service
        answer = LateAnswer(most: most, keeps: 0) { read?() ?? service.read() }
        answer.changed = { _ in service.changed?() }
    }
    /// The same outstanding question serves both rules and the list of choices.
    func read() -> [String: One] { answer.now() ?? [:] }
}

private final class VPNConnections: @unchecked Sendable {
    typealias One = AwakeVPN.One
    var changed: (@Sendable () -> Void)?
    private let lock = NSLock(), queue = DispatchQueue(label: "agenthelper.awake.vpn"); private var links: [String: SCNetworkConnection] = [:]

    func read() -> [String: One] {
        guard let prefs = SCPreferencesCreate(nil, "Mac Agent Helper" as CFString, nil), let set = SCNetworkSetCopyCurrent(prefs), let all = SCNetworkSetCopyServices(set) as? [SCNetworkService] else { return [:] }
        var out: [String: One] = [:]
        for s in all {
            guard let id = SCNetworkServiceGetServiceID(s) as String?, let i = SCNetworkServiceGetInterface(s), let type = SCNetworkInterfaceGetInterfaceType(i) as String?, ["VPN", "IPSec", "PPP", "L2TP"].contains(type) else { continue }
            if type == "PPP", let under = SCNetworkInterfaceGetInterface(i), let t = SCNetworkInterfaceGetInterfaceType(under) as String?, t != "L2TP" { continue }      // a modem, not a VPN
            out[id] = One(title: Text.safe((SCNetworkServiceGetName(s) as String?) ?? "VPN", max: 60), connected: connected(id))
        }
        return out
    }
    private func connected(_ id: String) -> Bool? {
        guard let c = link(id) else { return nil }
        switch SCNetworkConnectionGetStatus(c) { case .connected: return true; case .disconnected, .connecting, .disconnecting: return false; default: return nil }
    }
    private func link(_ id: String) -> SCNetworkConnection? {
        lock.withLock {
            if let c = links[id] { return c }
            var ctx = SCNetworkConnectionContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
            guard let c = SCNetworkConnectionCreateWithServiceID(nil, id as CFString, { _, _, p in if let p { Unmanaged<VPNConnections>.fromOpaque(p).takeUnretainedValue().changed?() } }, &ctx) else { return nil }
            SCNetworkConnectionSetDispatchQueue(c, queue); links[id] = c; return c
        }
    }
    deinit { for c in links.values { SCNetworkConnectionSetDispatchQueue(c, nil) } }
}
