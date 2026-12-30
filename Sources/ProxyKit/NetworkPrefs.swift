import Foundation
import Security
import SystemConfiguration

/// The two proxy settings we may change on a network service. Nothing else in it is touched.
struct AutoProxy: Codable, Sendable, Equatable {
    var url: String?, enabled: Int?
    static func == (a: Self, b: Self) -> Bool { (a.url ?? "") == (b.url ?? "") && (a.enabled == 1) == (b.enabled == 1) }      // a missing entry and an empty one mean the same to every app
}
struct NetworkService: Sendable { var id: String, name: String, now: AutoProxy, busy: Bool }     // busy: a proxy of any kind is switched on

/// macOS network settings, by service id and never by name, because a name can be given to another service.
protocol NetworkPrefs: Sendable {
    func active() throws -> [NetworkService]
    /// Also those that are not connected now, so that another network needs no second question.
    func all() throws -> [NetworkService]
    /// macOS asks for an administrator, in its own window, and the answer holds for half a minute. Throws `turnedDown` when the person says no.
    func asking() throws -> any NetworkPrefs
    /// Nil only when macOS confirms that the service is gone.
    func find(_ id: String) throws -> NetworkService?
    /// Under the settings lock, and only if the value is still `from`. Saves, applies and reads back. Throws `turnedDown`, with nothing changed, when macOS wants an administrator first.
    func change(_ id: String, from: AutoProxy, to: AutoProxy) throws
    /// Saving and applying are two steps. This does the second again.
    func apply() throws
    /// What apps are told now, which can lag behind what is saved.
    func inEffect(_ id: String) -> AutoProxy?
    /// What macOS tells apps to use for the connection that is in use now, whichever that is.
    func told() -> AutoProxy
}

/// The one right that changing a network setting needs. macOS gives it to an administrator for half a minute, and not to other programs.
final class NetworkRight: @unchecked Sendable {
    let ref: AuthorizationRef
    /// `ask`: macOS may show its own question. The password goes to macOS and never comes here.
    init(ask: Bool) throws {
        var a: AuthorizationRef?; guard AuthorizationCreate(nil, nil, [], &a) == errAuthorizationSuccess, let a else { throw ProxyError.settings }; ref = a
        guard ask else { return }; guard Self.has(a, ask: true) else { throw ProxyError.turnedDown }
    }
    deinit { AuthorizationFree(ref, [.destroyRights]) }
    static func has(_ a: AuthorizationRef, ask: Bool) -> Bool {
        "system.services.systemconfiguration.network".withCString { n in
            var i = AuthorizationItem(name: n, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &i) { p in var r = AuthorizationRights(count: 1, items: p); return AuthorizationCopyRights(a, &r, nil, ask ? [.extendRights, .preAuthorize, .interactionAllowed] : [.extendRights], nil) == errAuthorizationSuccess }
        }
    }
}
/// Never shows a question unless a person asked for it with `asking`. If macOS says no, nothing has changed.
struct MacNetworkPrefs: NetworkPrefs {
    private var right: NetworkRight? = nil
    func asking() throws -> any NetworkPrefs { var p = self; p.right = try NetworkRight(ask: true); return p }
    private static let url = kSCPropNetProxiesProxyAutoConfigURLString as String, enabled = kSCPropNetProxiesProxyAutoConfigEnable as String
    private static let kinds = [enabled, kSCPropNetProxiesHTTPEnable, kSCPropNetProxiesHTTPSEnable, kSCPropNetProxiesSOCKSEnable, kSCPropNetProxiesProxyAutoDiscoveryEnable].map { $0 as! CFString as String }

    private func with<T>(_ f: (SCPreferences) throws -> T) throws -> T {
        let a = try right ?? NetworkRight(ask: false); defer { withExtendedLifetime(a) {} }
        guard let p = SCPreferencesCreateWithAuthorization(nil, "AgentHelper" as CFString, nil, a.ref) else { throw ProxyError.settings }
        return try f(p)
    }
    private func read(_ s: SCNetworkService) throws -> (service: NetworkService, proto: SCNetworkProtocol, all: [String: Any]) {
        guard let id = SCNetworkServiceGetServiceID(s) as String?, let proto = SCNetworkServiceCopyProtocol(s, kSCNetworkProtocolTypeProxies) else { throw ProxyError.settings }
        let got = SCNetworkProtocolGetConfiguration(proto) as? [String: Any]
        guard got != nil || SCError() == kSCStatusOK || SCError() == kSCStatusNoKey else { throw ProxyError.settings }      // unreadable is not the same as empty
        let all = got ?? [:]
        return (.init(id: id, name: SCNetworkServiceGetName(s) as String? ?? "Network", now: .init(url: all[Self.url] as? String, enabled: all[Self.enabled] as? Int), busy: Self.kinds.contains { all[$0] as? Int == 1 }), proto, all)
    }
    func all() throws -> [NetworkService] {
        try with { p in
            guard let all = SCNetworkServiceCopyAll(p) as? [SCNetworkService] else { throw ProxyError.settings }
            return all.filter { SCNetworkServiceGetEnabled($0) }.compactMap { try? read($0).service }        // one without proxy settings has none to change
        }
    }
    func active() throws -> [NetworkService] {
        guard let store = SCDynamicStoreCreate(nil, "AgentHelper" as CFString, nil, nil) else { throw ProxyError.settings }
        return try with { p in
            guard let all = SCNetworkServiceCopyAll(p) as? [SCNetworkService] else { throw ProxyError.settings }
            return try all.filter { s in
                guard SCNetworkServiceGetEnabled(s), let id = SCNetworkServiceGetServiceID(s) as String? else { return false }
                return ["IPv4", "IPv6"].contains { SCDynamicStoreCopyValue(store, "State:/Network/Service/\(id)/\($0)" as CFString) != nil }
            }.map { try read($0).service }
        }
    }
    func find(_ id: String) throws -> NetworkService? {
        try with { p in
            if let s = SCNetworkServiceCopy(p, id as CFString) { return try read(s).service }
            guard let all = SCPreferencesGetValue(p, kSCPrefNetworkServices) as? [String: Any], !all.isEmpty, all[id] == nil else { throw ProxyError.settings }
            return nil
        }
    }
    func change(_ id: String, from: AutoProxy, to: AutoProxy) throws {
        // Asked first, because a refusal later looks like any other failure.
        let mine = try right ?? NetworkRight(ask: false); guard geteuid() == 0 || NetworkRight.has(mine.ref, ask: false) else { throw ProxyError.turnedDown }
        try with { p in
            guard SCPreferencesLock(p, false) else { throw ProxyError.settings }; defer { SCPreferencesUnlock(p) }
            guard let s = SCNetworkServiceCopy(p, id as CFString) else { throw ProxyError.settings }
            let (now, proto, old) = try read(s); guard now.now == from else { throw ProxyError.settings }
            var all = old; all[Self.url] = to.url; all[Self.enabled] = to.enabled
            guard SCNetworkProtocolSetConfiguration(proto, all as CFDictionary), SCPreferencesCommitChanges(p), SCPreferencesApplyChanges(p) else { throw ProxyError.settings }
        }
        guard try find(id)?.now == to else { throw ProxyError.settings }
    }
    func apply() throws { let mine = try right ?? NetworkRight(ask: false); guard geteuid() == 0 || NetworkRight.has(mine.ref, ask: false) else { throw ProxyError.turnedDown }; try with { guard SCPreferencesApplyChanges($0) else { throw ProxyError.settings } } }
    func told() -> AutoProxy { let d = SCDynamicStoreCopyProxies(nil) as? [String: Any]; return .init(url: d?[Self.url] as? String, enabled: d?[Self.enabled] as? Int) }
    func inEffect(_ id: String) -> AutoProxy? {
        guard let store = SCDynamicStoreCreate(nil, "AgentHelper" as CFString, nil, nil) else { return nil }
        let d = SCDynamicStoreCopyValue(store, "Setup:/Network/Service/\(id)/Proxies" as CFString) as? [String: Any]
        return .init(url: d?[Self.url] as? String, enabled: d?[Self.enabled] as? Int)
    }
}
