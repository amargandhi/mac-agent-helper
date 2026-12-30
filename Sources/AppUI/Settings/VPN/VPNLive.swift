import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// The state in the helper's words. "On" means a real connection has gone through, never that a switch was pressed.
struct VPNLiveNow: View {
    let r: JSONValue
    var target: SettingsAim = .here
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let state = r["state"]?.string ?? "", key = SettingsStore.key("vpn.on"), isBad = ["stopped", "direct", "failed"].contains(state), engine = r["engine"], todo = r["todo"].flatMap { $0 == .null ? nil : $0 }
        // The country a website saw, once a check has proven it.
        let leaves = r["proven"]?.bool == true && r["exit"]?["same"]?.bool != true ? r["exit"]?["code"]?.string.map { ChosenWords.way("vpn", $0) } : nil
        VStack(alignment: .leading, spacing: 6) {
            NowHeader(isBad ? Part.vpnProblem.name : r["proven"]?.bool == true ? Part.vpn.name : Part.vpnOff.name, VPNSaid.state(r) ?? SettingsWords.unknown, state == "not_set_up" ? "" : todo?.words("what", max: 400) ?? leaves ?? VPNSaid.traffic(r) ?? r.words("note") ?? "", level: isBad ? .fast : r["proven"]?.bool == true ? .calm : .old) {
                if state != "not_set_up" { HelperSwitch(SettingsWords.vpnScope, value: r["on"]?.bool ?? !["not_set_up", "off", ""].contains(state)) { on in
                    if target.far != nil { return await store.vpn(key, ["action": .string(on ? "on" : "off")], on: target) != nil }
                    let ok = await store.choose(["vpn.on": .bool(on)]); await store.look("vpn-state"); return ok
                }.controlSize(.regular).disabled(state.isEmpty) }
            }
            if r["by"] != "chosen", let s = VPNSaid.scope(r) { InfoNote(s).underHeader() }
            if let p = store.problems[key] { ProblemNote(p).underHeader() }
            if ["missing", "refused"].contains(engine?["state"]?.string), let n = engine?.words("note") { PanelNoteLine(text: n, level: .fast).underHeader() }
        }
    }
}
/// By app or by provider. Only the list that is changed is sent, and the helper clears the other one.
struct RouteCard: View {
    let r: JSONValue
    @Environment(SettingsStore.self) private var store
    /// The list on screen. Looking at the other one changes nothing until something in it is ticked.
    @State private var shown: Bool?
    var body: some View {
        let byApp = shown ?? (r["by"] == "apps")
        SettingsCard(note: byApp ? SettingsWords.byAppNote : SettingsWords.byVendorNote) {
            SettingsLine(SettingsWords.routeBy, icon: { LineSymbol("arrow.triangle.branch") }) {
                Picker(SettingsWords.routeBy, selection: Binding { byApp } set: { shown = $0 }) { Text(SettingsWords.byApp).tag(true); Text(SettingsWords.byVendor).tag(false) }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            ForEach(r[byApp ? "apps" : "vendors"]?.items ?? [], id: \.["id"]) { line($0, byApp ? "vpn.apps" : "vpn.vendors", all: r[byApp ? "apps" : "vendors"]?.items ?? []) }
            FieldLine("vpn.if_down", symbol: "network.slash", title: SettingsWords.ifDrops)
        }
    }
    @ViewBuilder private func line(_ a: JSONValue, _ field: String, all: [JSONValue]) -> some View {
        let id = a["id"]?.string ?? "", title = a.words("title", max: 40) ?? id, key = "\(field)/\(id)", mayChoose = a["mayChoose"]?.bool != false
        SettingsLine(title, VPNSaid.covers(a), keys: [key], icon: { if field == "vpn.vendors" { LineSymbol("building.2") } else if let p = VPNIcon.provider(id) { ProviderIcon(provider: p, size: PanelLook.icon) } else if id == "t3", let b = Brand["t3-code"] { BrandIcon(brand: b, size: PanelLook.icon) } else { LineSymbol("app") } }) {
            if mayChoose { HelperSwitch(title, value: a["chosen"]?.bool ?? false) { on in
                let now = all.filter { $0["id"]?.string == id ? on : $0["chosen"]?.bool == true }.compactMap { $0["id"] }
                let ok = await store.choose([field: .array(now)], key: key); await store.look("vpn-state"); return ok
            } } else { Text(SettingsWords.vendorsOnly).font(PanelLook.note).foregroundStyle(PanelLook.quiet).fixedSize() }
        }
        .help(a.words("leaves").map { "\(SettingsWords.leavesOut): \($0)" } ?? "")
    }
}
/// What outside sites saw, with when.
struct VPNExit: View {
    let r: JSONValue
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let isSame = r["exit"]?["same"]?.bool == true
        SettingsCard {
            SettingsLine(SettingsWords.lookupExit, VPNSaid.exit(r), level: isSame ? .fast : .calm, keys: ["vpn-check"], icon: { LineSymbol("globe") }) {
                ActButton(SettingsWords.checkNow, key: "vpn-check") { await store.run("vpn-check", "vpn", ["action": "check"], reloads: false); await store.look("vpn-state") }.disabled(["not_set_up", "off"].contains(r["state"]?.string))
            }
        }
        VPNLeft(r: r)
    }
}
extension VPNSaid {
    /// Where the internet saw this Mac, and when. The address is in the tooltip: no numbers on a page.
    static func exit(_ r: JSONValue) -> String {
        guard let e = r["exit"], e != .null else { return SettingsWords.notCheckedYetExit }
        return e["same"]?.bool == true ? SettingsWords.sameAddress : SettingsWords.join(e["code"]?.string.map { ChosenWords.country($0) } ?? e.words("country", max: 40), e["at"]?.date.map { When.at($0) })
    }
}
/// A network of this Mac that still has a setting of ours, with why.
struct VPNLeft: View {
    let r: JSONValue
    var body: some View {
        let all = r["desktop"]?["left"]?.items ?? []
        if !all.isEmpty { SettingsCard { ForEach(all, id: \.["service"]) { SettingsLine(HelperCore.Text.safe($0["service"]?.string ?? "", max: 30), $0.words("why"), level: .fast, icon: { LineSymbol("network") }) { EmptyView() } } } }
    }
}
/// The makers' own rules, with links.
struct VPNTerms: View {
    let r: JSONValue
    private var links: [(String, URL)] { (r["terms"]?["links"]?.items ?? []).compactMap { l in l["url"]?.string.flatMap(URL.init).flatMap { u in u.scheme == "https" ? (l.words("title", max: 40) ?? "", u) : nil } } }
    var body: some View { if let t = r["terms"]?.words("text", max: 200) {
        VStack(alignment: .leading, spacing: 0) {
            Text(t == Self.sent ? say("VPN.rules") : t).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true).padding(.bottom, 3)
            ForEach(links, id: \.1) { l in Link(destination: l.1) { Text(Self.name(l.0)).frame(minHeight: 24).contentShape(.rect) }.foregroundStyle(.tint) }
        }
        .font(PanelLook.note).padding(.horizontal, SettingsLook.pad)
    } }
    private static let sent = VPNReport.Terms().text
    /// The helper names a page "OpenAI countries" or "OpenAI terms".
    static func name(_ t: String) -> String { let w = t.split(separator: " "), who = w.dropLast().joined(separator: " "); return who.isEmpty ? t : w.last == "countries" ? say("VPN.countries", who) : w.last == "terms" ? say("VPN.terms", who) : t }
}
/// What each app's own connections did last.
struct VPNApps: View {
    let r: JSONValue
    private var apps: [JSONValue] { r["by"] == "chosen" ? [] : (r["apps"]?.items ?? []).filter { $0["state"] != "off" } }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !apps.isEmpty {
                SettingsCard(SettingsWords.perApp) {
                    ForEach(apps, id: \.["id"]) { a in SettingsLine(a.words("title", max: 40) ?? "", Self.words(a, r["vendors"]?.items ?? []), level: a["state"] == "stopped" ? .fast : .calm, icon: { if let p = VPNIcon.provider(a["id"]?.string ?? "") { ProviderIcon(provider: p, size: PanelLook.icon) } else { LineSymbol("app") } }) { EmptyView() } }
                }
            }
            VPNTerms(r: r)
        }
    }
    static func words(_ a: JSONValue, _ vendors: [JSONValue]) -> String {
        let last = a["last"].flatMap { $0 == .null ? nil : $0 }, at = last?["at"]?.date.map { When.at($0) }, vendor = last?["vendor"].flatMap { v in vendors.first { $0["id"] == v }?.words("title", max: 30) }
        return switch a["state"]?.string { case "through": SettingsWords.join(vendor, SettingsWords.through, at); case "waiting": SettingsWords.waitingConnection; case "direct": SettingsWords.goesDirect; case "stopped": SettingsWords.isStopped; default: SettingsWords.unknown }
    }
}
enum VPNIcon {
    static func provider(_ id: String) -> Provider? { switch id { case "codex", "openai", "chatgpt-app": .codex; case "claude", "anthropic", "claude-app": .claude; case "antigravity", "google": .antigravity; default: nil } }
}
