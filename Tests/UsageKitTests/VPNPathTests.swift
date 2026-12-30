import HelperCore
import Testing
@testable import UsageKit

/// A usage check goes the way the app itself would.
struct VPNPathTests {
    private func environment(_ from: [String: String], _ change: (inout ProxyConfig) -> Void) -> [String: String] { var p = ProxyConfig(kind: "socks5", endpoint: "vpn.example:1080", enabled: true); change(&p); return ChildSettings.environment([:], app: .codex, proxy: p, from: from).filter { $0.key.lowercased().hasSuffix("proxy") } }
    @Test func oneWayOnly() {
        let other = ["https_proxy": "http://office.example:3128", "ALL_PROXY": "socks5://office.example:1080", "NO_PROXY": "*", "no_proxy": "*"]
        let ours = VPNLaunch.variables(port: 48732)
        #expect(environment(other) { $0.by = "apps"; $0.apps = ["codex"] } == ours); #expect(environment(other) { $0.by = "vendors" } == ours)
        // Not covered, or off: whatever the owner had stays, and only our own old address goes.
        #expect(environment(other) { $0.by = "apps"; $0.apps = ["claude"] } == other); #expect(environment(other) { $0.enabled = false } == other)
        #expect(environment(["HTTPS_PROXY": "http://127.0.0.1:48732", "http_proxy": "http://office.example:3128"]) { $0.enabled = false } == ["http_proxy": "http://office.example:3128"])
        #expect(environment(other) { $0.by = "vendors"; $0.domains = VPNVendor.anthropic.sites } == other)
    }
    /// The way Settings shows: a yes or no for each app. The list of the older ways is left over then, or empty, and says nothing.
    @Test func aYesOrNoForEachApp() {
        let ours = VPNLaunch.variables(port: 48732)
        #expect(environment([:]) { $0.by = "chosen"; $0.through = ["codex"]; $0.domains = [] } == ours); #expect(environment([:]) { $0.by = "chosen"; $0.through = ["claude"] } == [:]); #expect(environment([:]) { $0.by = "chosen" } == [:])
        // From the older way by app, as a person gets there.
        #expect(environment([:]) { $0.by = "apps"; $0.apps = ["codex"]; $0.domains = []; VPNChange(sites: ["claude.ai": true]).apply(to: &$0, browsers: []) } == ours)
    }
}
