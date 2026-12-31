import AppKit
import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// A yes or no for each provider, each website and each app. One switch is one change, and the helper lists it with who made it.
struct ChosenCards: View {
    let r: JSONValue
    var target: SettingsAim = .here
    @Environment(SettingsStore.self) private var store
    /// Every app on this Mac, once somebody asked for them.
    @State private var every: JSONValue?
    static func waits(_ choices: JSONValue) -> Bool { choices["setting"]?.string == "ask" }
    private var choices: JSONValue? { r["choices"].flatMap { $0 == .null ? nil : $0 } }
    var body: some View {
        if let c = choices {
            if let p = c["providers"]?.items { providersCard(p) }
            appsCard(c)
            // Until macOS has the administrator's yes no website goes through, so the wanted ones are only named. Their switches come with the yes, when they do something.
            let waits = Self.waits(c), wanted = (c["sites"]?.items ?? []).filter { $0["through"]?.bool == true }.compactMap { $0["id"]?.string }.map { HelperCore.Text.safe($0, max: 60) }
            SettingsCard(ChosenWords.sites) {
                permission(c["setting"]?.string, wanted)
                if !waits { ForEach(c["sites"]?.items ?? [], id: \.["id"]) { s in
                    let id = s["id"]?.string ?? ""
                    SettingsLine(HelperCore.Text.safe(id, max: 60), keys: ["vpn.site/\(id)"], icon: { LineSymbol("globe") }) { HelperSwitch(HelperCore.Text.safe(id, max: 60), value: s["through"]?.bool == true) { await choose("vpn.site/\(id)", ["sites": .object([id: .bool($0)])]) } }
                } }
                if !waits { AddVPNSite(key: "vpn.site") { await choose("vpn.site", ["sites": .object([$0: true])]) } }
            }
        }
    }
    private func appsCard(_ c: JSONValue) -> some View {
            let apps = (every ?? c)["apps"]?.items ?? []
            return SettingsCard(ChosenWords.apps, note: ChosenWords.appsWhat) {
                ForEach(apps, id: \.["id"]) { app($0) }
                CardFoot {
                    if every == nil, (c["more"]?.double ?? 0) > 0 { ActButton(ChosenWords.moreApps, key: "vpn.more") { let d = await store.run("vpn.more", "vpn-apps", target.args.merging(["all": true]) { $1 }, reloads: false)?.data; Motion.run(Motion.move) { every = d } } }
                }
                if let p = store.problems["vpn.more"] { ProblemNote(p).padding(.horizontal, SettingsLook.pad) }
            }
    }
    /// By destination: a provider's sites go through from every chosen app, so one app can send Anthropic through and OpenAI direct. A helper before 1.0.1 has no list.
    private func providersCard(_ all: [JSONValue]) -> some View {
        SettingsCard(ChosenWords.providers, note: ChosenWords.providersWhat) {
            ForEach(all, id: \.["id"]) { p in
                let id = p["id"]?.string ?? "", title = ChosenWords.provider(id) ?? p.words("title", max: 30) ?? HelperCore.Text.safe(id, max: 30)
                SettingsLine(title, keys: ["vpn.provider/\(id)"], icon: { if let x = VPNIcon.provider(id) { ProviderIcon(provider: x, size: PanelLook.icon) } else { LineSymbol("building.2") } }) {
                    HelperSwitch(title, value: p["through"]?.bool == true) { await choose("vpn.provider/\(id)", ["providers": .object([id: .bool($0)])]) }
                }
            }
        }
    }
    /// macOS lets browsers ask us only after an administrator has said yes, once.
    @ViewBuilder private func permission(_ s: String?, _ sites: [String]) -> some View {
        if target.far != nil {
            if s == "ask" || s == "left" { SettingsLine(FleetWords.permission, SettingsWords.list(sites), icon: { LineSymbol("lock.shield") }) { EmptyView() } }
        } else if s == "ask" { SettingsLine(ChosenWords.allowWhat, SettingsWords.list(sites), keys: ["vpn.allow"], icon: { LineSymbol("lock.shield") }) { ActButton(ChosenWords.allow, key: "vpn.allow", isMain: true) { await act("vpn.allow", "allow") } } }
        else if s == "left" { SettingsLine(ChosenWords.restoreWhat, keys: ["vpn.restore"], icon: { LineSymbol("arrow.uturn.backward") }) { ActButton(ChosenWords.restore, key: "vpn.restore") { await act("vpn.restore", "restore") } } }
    }
    private func app(_ a: JSONValue) -> some View {
        let id = a["id"]?.string ?? "", title = a.words("title", max: 40) ?? HelperCore.Text.safe(id, max: 40), last = a["last"]?["at"]?.date, isOn = a["through"]?.bool == true, state = a["state"]?.string
        let now = !isOn ? nil : state == "through" ? SettingsWords.join(SettingsWords.through, last.map { When.at($0) }) : state == "stopped" ? SettingsWords.isStopped : a["start"] == "command" ? ChosenWords.fromTerminal : ChosenWords.waits
        return SettingsLine(title, now, keys: ["vpn.app/\(id)"], icon: { VPNMark(state: !isOn ? .off : state == "through" ? .through : .waiting, size: PanelLook.icon) { AppPicture(path: target.far == nil ? a["path"]?.string : nil, id: id) } }) { HelperSwitch(title, value: isOn) { await choose("vpn.app/\(id)", ["apps": .object([id: .bool($0)])]) } }
    }
    private func choose(_ key: String, _ what: [String: JSONValue]) async -> Bool {
        let ok = await store.vpn(key, ["action": "choose"].merging(what) { $1 }, on: target) != nil
        if every != nil, store.aim == target {
            every = await store.run("vpn.more", "vpn-apps", target.args.merging(["all": true]) { $1 }, reloads: false)?.data
        }
        return ok
    }
    private func act(_ key: String, _ action: String) async { await store.vpn(key, ["action": .string(action)], reloads: false, on: .here) }
}
struct AddVPNSite: View {
    let key: String, save: (String) async -> Bool
    @State private var new = ""
    @State private var adds = false
    @FocusState private var isTyping: Bool
    var body: some View {
        // The field comes when it is asked for, so a page that opens is not already waiting for typing.
        if adds {
            SettingsLine(ChosenWords.addSite, keys: [key], icon: { LineSymbol("plus") }) {
                HStack(spacing: 8) {
                    TextField(ChosenWords.addSite, text: $new, prompt: Text(verbatim: SettingsWords.siteExample)).labelsHidden().accessibilityLabel(ChosenWords.addSite).autocorrectionDisabled().frame(width: 170).focused($isTyping).onSubmit(add).onExitCommand { new = ""; Motion.run(Motion.quick) { adds = false } }.onAppear { isTyping = true }
                    Button(SettingsWords.add, action: add).keyboardShortcut(.defaultAction).disabled(VPNRules.domain(from: new) == nil)
                }
            }
        } else { CardFoot { Button(ChosenWords.addSite + "…") { Motion.run(Motion.quick) { adds = true } } } }
    }
    /// What was typed stays until it is saved.
    private func add() { guard let d = VPNRules.domain(from: new) else { return }; Task { if await save(d) { new = "" } } }
}
/// Which way each one leaves, from a real look at each.
struct ChosenCheck: View {
    let r: JSONValue
    @Environment(SettingsStore.self) private var store
    @State private var last: JSONValue?
    var body: some View {
        // What was seen before another choice, or with the address of no VPN, is no proof now.
        let isSame = r["exit"]?["same"]?.bool == true, seen = isSame ? nil : last
        SettingsCard {
            SettingsLine(ChosenWords.test, seen.map { $0["ok"]?.bool == true ? ChosenWords.testGood : ChosenWords.testBad } ?? VPNSaid.exit(r), level: seen?["ok"]?.bool == false || isSame ? .fast : .calm, keys: ["vpn.test"], icon: { LineSymbol("checkmark.shield") }) {
                ActButton(SettingsWords.checkNow, key: "vpn.test") {
                    let target = store.aim
                    await store.run("vpn.test", "vpn", target.args.merging(["action": "check"]) { $1 }, reloads: false)
                    guard store.aim == target else { return }
                    if let d = await store.vpn("vpn.test", ["action": "test"], reloads: false)?.data { Motion.run(Motion.move) { last = d } }
                }
            }
            ForEach(seen?["rows"]?.items ?? [], id: \.["id"]) { w in
                SettingsLine(w["kind"] == "rest" ? ChosenWords.rest : w.words("title", max: 60) ?? "") {
                    Text(ChosenWords.way(w["route"]?.string, w["code"]?.string)).font(PanelLook.note).foregroundStyle(w["ok"]?.bool == false ? AnyShapeStyle(Look.fault) : AnyShapeStyle(PanelLook.quiet)).fixedSize()
                }
            }
        }
        .help(r["exit"]?.words("address", max: 45).map { say("Settings.vpn.test.address", $0) } ?? "")
        .onChange(of: chosen) { last = nil }
    }
    private var chosen: [String] { ["apps", "sites"].flatMap { r["choices"]?[$0]?.items ?? [] }.filter { $0["through"]?.bool == true }.compactMap { $0["id"]?.string } }
}
struct AppPicture: View {
    let path: String?, id: String
    /// An app of another Mac, when this one has it too.
    private static func here(_ id: String) -> URL? { id.contains(".") ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) : nil }
    var body: some View {
        if let path, path.hasSuffix(".app") { Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: PanelLook.icon, height: PanelLook.icon).accessibilityHidden(true) }
        else if path == nil, let u = Self.here(id) { Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().frame(width: PanelLook.icon, height: PanelLook.icon).accessibilityHidden(true) }
        else if let p = VPNIcon.provider(id) { ProviderIcon(provider: p, size: PanelLook.icon) } else { LineSymbol("app") }
    }
}
enum ChosenWords {
    static let apps = say("Field.vpn.through"), appsWhat = say("Field.vpn.through.what"), sites = say("Field.vpn.sites"), whileAway = say("Settings.vpn.whileAway")
    static let providers = say("Field.vpn.vendors"), providersWhat = say("Field.vpn.vendors.what"), moreApps = say("Settings.vpn.moreApps"), addSite = say("Settings.vpn.addSite"), fromTerminal = say("Settings.vpn.fromTerminal"), waits = say("VPN.waits")
    static let allow = say("Settings.vpn.allow"), allowWhat = say("Settings.vpn.allow.what"), restore = say("Settings.vpn.restore"), restoreWhat = say("Settings.vpn.restore.what")
    static let test = say("Settings.vpn.test"), rest = say("Settings.vpn.test.rest"), testGood = say("Settings.vpn.test.good"), testBad = say("Settings.vpn.test.bad")
    /// A provider by the products people know it for, with the company. Nil: one this version does not know, which keeps the helper's name.
    static func provider(_ id: String) -> String? { switch id { case "anthropic": say("Field.vpn.vendor.anthropic"); case "openai": say("Field.vpn.vendor.openai"); case "google": say("Field.vpn.vendor.google"); default: nil } }
    /// The country in the reader's language.
    static func country(_ code: String?) -> String { code.flatMap { Language.current.locale.localizedString(forRegionCode: $0) } ?? SettingsWords.unknown }
    static func way(_ route: String?, _ code: String?) -> String {
        switch route { case "vpn": say("Settings.vpn.test.vpn", country(code)); case "direct": say("Settings.vpn.test.direct", country(code)); case "stopped": say("Settings.vpn.test.stopped"); default: say("Settings.vpn.test.failed") }
    }
    static func file(_ a: JSONValue?) -> String? {
        switch a?["answer"]?.string { case "works": say("Settings.vpn.file.works", country(a?["exit"]?["code"]?.string)); case "silent": say("Settings.vpn.file.silent"); case "refused": say("Settings.vpn.file.refused"); case "unchecked": say("Settings.vpn.file.unchecked"); default: nil }
    }
}
