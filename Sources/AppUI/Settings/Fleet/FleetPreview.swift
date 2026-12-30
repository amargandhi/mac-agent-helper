import Foundation
import HelperCore

extension SettingsPreview {
    /// Let the helper's own model supply the acts and mixed choices in the pictures too.
    static let fleetReports: [String: JSONValue] = {
        var macs = PreviewData.fleet(needs: false).macs
        for i in macs.indices {
            let mini = macs[i].id == "mini", air = macs[i].id == "air", at = macs[i].takenAt
            if air { macs[i].life = MacLife(state: .asleep, at: at) }
            var settings = AwakeSettings()
            settings.display = mini; settings.battery = air ? nil : 20; settings.duration = mini ? 7200 : 3600; settings.after = mini ? 1800 : 600; settings.builds = !air
            let rule = AwakeRule(id: "r_1", name: "Desk", when: [.init(id: "screen:external", kind: "screen", title: "External screen", match: .no)], display: true, state: .waiting, by: "owner", at: at)
            let reason = AwakeReason(id: "auto", kind: "automatic", title: "Codex working", by: "codex", proof: "process", display: mini, state: .active, can: ["pause"])
            var status = AwakeStatus(mode: mini ? .auto : .on, modeUntil: nil, holds: [], otherHolders: [], awake: true, note: nil)
            status.report = AwakeReport(at: at, state: .active, word: "", until: nil, mac: true, display: mini, mode: status.mode, pause: nil, rulesPaused: false, reasons: [reason], others: [], rules: [rule], settings: settings, preset: nil, hasBattery: !mini, choices: [.init(id: "agent:any", kind: "agent", title: "Any agent working", now: .yes)])
            status.report?.screen = AwakeScreen(want: settings.screen, on: mini, offAfter: 600)
            macs[i].awake = status

            var v = VPNReport(on: !air, proven: !air, checkedAt: air ? nil : at, traffic: .init(air ? "off" : "vpn", ""), listening: !air, returned: nil, state: air ? .notSetUp : .on, note: nil, todo: nil, by: "chosen", ifDown: mini ? "direct" : "stop", apps: [], vendors: [], exit: air ? nil : .init(address: nil, code: "GB", at: at, same: false), checks: [], desktop: nil, engine: .init("ready"), outage: nil)
            v.choices = try? Wire.decode(HelperCore.VPNChoices.self, from: vpn["choices"] ?? .null)
            if mini { v.server = "pro"; if let i = v.choices?.apps.firstIndex(where: { $0.id == "codex" }) { v.choices?.apps[i].through = true } }
            else if !air { v.file = VPNFile(provider: "Example", code: "GB") }
            if air { v.choices?.sites = [] }
            macs[i].proxy?.vpn = v
        }
        let a = FleetSettings(.awake, macs, me: "pro"), v = FleetSettings(.vpn, macs, me: "pro")
        return ["fleet/awake": Wire.value(a), "fleet/vpn": Wire.value(v),
                "awake@mini": Wire.value(a.macs.first { $0.id == "mini" }?.awake),
                "vpn-state@mini": Wire.value(v.macs.first { $0.id == "mini" }?.vpn)]
    }()

    static func combined(_ about: FleetSettings.About) -> Answer {
        let rows: JSONValue = [
            ["id": "pro", "title": "Pro", "result": "done", "text": ""],
            ["id": "mini", "title": "mini", "result": "refused", "text": ""],
            ["id": "air", "title": "Air", "result": "asleep", "text": ""]]
        return Answer(req: "preview", outcome: .partial, data: ["macs": rows, "again": ["air"], "settings": fleetReports[about.key] ?? .null])
    }
}
