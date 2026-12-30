import SwiftUI
import HelperCore
import struct SwiftUI.Text

struct FleetAwake: View {
    let f: FleetSettings
    @Environment(SettingsStore.self) private var store
    @State private var choices: [JSONValue] = []
    @State private var adds = false
    @State private var isOpen = false
    @Environment(\.showsDeeper) private var shows
    var body: some View {
        if let mode = f["awake.mode"] {
            SettingsCard { MacModes(mode: mode.value?.string, fleet: f).disabled(mode.state == .unknown) }
        }
        if let sessions = f["awake.sessions"] {
            SettingsCard {
                SettingsLine(SettingsWords.keepAwakeFor, f.onDetail(sessions), keys: [sessions.id], icon: { LineSymbol("timer") }) {
                    if sessions.state == .unknown { InfoNote(FleetWords.unknown).disabled(true) }
                    else {
                        if sessions.state == .mixed || sessions.value == true {
                            ActButton(SettingsWords.end, key: sessions.id, spoken: SettingsWords.endTimer) { await store.fleet(sessions, to: false) }
                        }
                        Menu(SettingsWords.start) {
                            SessionLengths { args in Task { await store.fleet("awake-set", args.merging(["action": "start"]) { $1 }, key: sessions.id) } }
                        }
                        .fixedSize().disabled(store.running.contains(sessions.id)).accessibilityLabel(SettingsWords.keepAwakeFor)
                    }
                }
            }
        }
        if let v = f["awake.screen"] {
            SettingsCard(say("AwakeMore.screen"), note: say("AwakeMore.screenNote")) {
                FleetMenu(f: f, value: v, title: say("AwakeScreen.title"), symbol: "display", choices: v.choices ?? []) { x in
                    x.string.flatMap(AwakeScreen.Want.init).map(ScreenCard.word) ?? FleetWords.unknown
                }
            }
        }
        SettingsCard(SettingsWords.rules) {
            flag("awake.rules_paused", SettingsWords.pauseRules, Part.setup.name)
            CardFoot { ActButton(SettingsWords.addRule, key: "awake/choices") { await addRule() } }
            if let p = store.problems["awake/choices"] { ProblemNote(p).padding(.horizontal, SettingsLook.pad) }
        }
        .sheet(isPresented: $adds) {
            RuleSheet(choices: choices, key: "awake/new") { args in await store.fleet("awake-set", args.merging(["action": "rule-add"]) { $1 }, key: "awake/new") }.environment(store)
        }
        if f["awake.after"] != nil { work }
        SettingsCard(SettingsWords.limits) {
            if f["awake.screen"] == nil { flag("awake.display", SettingsWords.displayToo, "display") }
            if let v = f["awake.battery_min"] {
                FleetMenu(f: f, value: v, title: SettingsWords.stopBattery, symbol: "battery.25percent", choices: [.null, 10, 20, 30, 40, 50]) { x in
                    AwakeNumbers.battery(x).map { $0 == 0 ? SettingsWords.noLimit : say("AwakeTab.orLess", $0) } ?? FleetWords.unknown
                }
            }
            flag("awake.low_power", SettingsWords.lowPower, "bolt.slash")
            InfoNote(FleetWords.drives).padding(.leading, SettingsLook.toText).padding(.vertical, 8)
            flag("awake.notify", SettingsWords.tellMe, "bell")
            if let v = f["awake.duration"] {
                FleetMenu(f: f, value: v, title: SettingsWords.oneClick, symbol: "timer", choices: [1800, 3600, 7200, 14400, 28800]) { x in
                    AwakeNumbers.duration(x).map { SettingsWords.length(minutes: $0) } ?? FleetWords.unknown
                }
            }
        }
    }
    /// What counts as work, as on the page of one Mac.
    private var work: some View {
        let open = isOpen || shows
        return SettingsCard(say("AwakeMore.work")) {
            length("awake.after", say("AwakeMore.after"), "timer", AwakeMore.after)
            flag("awake.commands", say("AwakeMore.commands"), "terminal")
            flag("awake.remote", say("AwakeMore.remote"), "network")
            flag("awake.builds", say("AwakeMore.builds"), "hammer")
            length("awake.answer", say("AwakeMore.answer"), Symbols.waiting, AwakeMore.answer)
            flag("awake.strong", say("AwakeMore.strong"), "display", note: say("AwakeMore.strongNote"))
            if f["awake.mains_only"]?.macs.isEmpty == false { flag("awake.mains_only", say("AwakeMore.mainsOnly"), "powerplug") }
            FoldRow(title: SettingsWords.moreOptions, detail: say("AwakeMore.more"), symbol: Symbols.settings, isOpen: open) { isOpen.toggle() }
            if open {
                length("awake.quiet", say("AwakeMore.quiet"), "clock", AwakeMore.quiet)
                flag("awake.disks", say("AwakeMore.disks"), Symbols.hardDisk)
            }
        }
    }
    @ViewBuilder private func length(_ id: String, _ title: String, _ symbol: String, _ minutes: [Int]) -> some View {
        if let v = f[id] {
            FleetMenu(f: f, value: v, title: title, symbol: symbol, choices: minutes.map { .number(Double($0 * 60)) }) { x in x.double.map(AwakeMore.length) ?? FleetWords.unknown }
        }
    }
    @ViewBuilder private func flag(_ id: String, _ title: String, _ symbol: String, note: String? = nil) -> some View {
        if let v = f[id] { FleetFlag(f: f, value: v, title: title, note: note) { LineSymbol(symbol) } }
    }
    private func addRule() async {
        guard let a = await store.run("awake/choices", "fleet-settings", ["about": "awake", "choices": true], reloads: false) else { return }
        guard let list = a.data?["choices"]?.items else { return store.fail("awake/choices", Failure(.failed, SettingsWords.cantReadSettings)) }
        choices = list; adds = true
    }
}

/// The picked Mac's report, or the helper's mode choice for all Macs.
struct MacModes: View {
    let mode: String?
    var fleet: FleetSettings?
    @Environment(SettingsStore.self) private var store
    @State private var wanted: String?
    private var key: String { fleet?["awake.mode"]?.id ?? "awake/mode" }
    var body: some View {
        line("auto", SettingsWords.automatic, SettingsWords.automaticDetail)
        line("on", SettingsWords.always, nil)
        line("off", SettingsWords.off, nil)
        if let p = store.problems[key] { ProblemNote(p).padding(.horizontal, SettingsLook.pad) }
    }
    private func line(_ choice: String, _ title: String, _ detail: String?) -> some View {
        let v = fleet?["awake.mode"], ids = v?.macs.filter { $0.value.string == choice }.map(\.mac) ?? []
        let isSome = v?.state == .mixed && !ids.isEmpty
        let note = v?.state == .unknown ? FleetWords.unknown : isSome ? fleet?.names(ids) : detail
        return ChoiceLine(title, note, isOn: mode == choice || mode == "timed" && choice == "auto", isSome: isSome, isBusy: wanted == choice) {
            guard wanted == nil else { return }
            wanted = choice
            Task {
                if let v { await store.fleet(v, to: .string(choice)) }
                else { await store.awake(key, "mode", ["mode": .string(choice)]) }
                wanted = nil
            }
        }
    }
}
