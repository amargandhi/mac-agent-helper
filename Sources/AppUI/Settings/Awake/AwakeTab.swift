import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// A Mac may send a number outside the range a menu can represent.
/// Only an explicit null means that the battery limit was switched off.
enum AwakeNumbers {
    static func battery(_ value: JSONValue?) -> Int? {
        if value == .null { return 0 }
        guard let n = value?.double, let percent = Int(exactly: n),
              AwakeSettings.batteryRange.contains(percent) else { return nil }
        return percent
    }

    static func duration(_ value: JSONValue?) -> Int? {
        guard let seconds = value?.double, (60...604800).contains(seconds),
              let whole = Int(exactly: seconds.rounded(.towardZero)) else { return nil }
        return whole / 60
    }
}

struct AwakeTab: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let aim = store.aim
        AimedPage(about: .awake) {
            if let r = store.live[aim.key("awake")] {
                AwakeNow(r: r)
                SettingsCard { if aim == .here { AwakeChoices(hasTimer: false) } else { MacModes(mode: r["mode"]?.string) } }
                SettingsCard { StartLine(r: r) }
                ScreenCard(r: r, target: aim)
                ReasonsCard(r: r); RulesCard(r: r); AwakeMore(r: r, target: aim); LimitsCard(r: r, target: aim)
            } else if let id = aim.far { MissingMacReport(id: id) } else { AwakeBefore() }
        }
    }
}
/// What holds the Mac awake and what stops it, in the helper's own words.
private struct AwakeNow: View {
    let r: JSONValue
    var body: some View {
        let state = r["state"]?.string ?? "unknown", pause = r["pause"].flatMap { try? Wire.decode(AwakePause.self, from: $0) }, reasons = r["reasons"].flatMap { try? Wire.decode([AwakeReason].self, from: $0) }, word = pause.map(AwakeSaid.word) ?? AwakeSaid.word(reasons == nil ? nil : AwakeReport.State(rawValue: state), reasons ?? [], sent: r.words("word")), isAwake = state == "active" || state == "other", isPaused = state == "paused"
        VStack(alignment: .leading, spacing: 6) {
            NowHeader(isPaused ? "pause.circle" : isAwake ? Part.awake.name : Part.awakeOff.name, isAwake ? SettingsWords.awakeNow : isPaused ? SettingsWords.state(state)! : state == "unknown" ? SettingsWords.awakeUnknown : SettingsWords.canSleep,
                      SettingsWords.join(r["until"]?.date.map { PanelWords.until(When.at($0)) } ?? word, pause.map(AwakeSaid.clears), isAwake && r["display"]?.bool != true ? SettingsWords.screenMayTurnOff : nil), level: isPaused ? .fast : isAwake ? .calm : .old) { EmptyView() }
            if let n = AwakeSaid.note(r["noteSaid"].flatMap { try? Wire.decode([Said].self, from: $0) }, sent: r.words("note")) { InfoNote(n).underHeader() }
            if let p = AwakeSaid.problem(r["problemSaid"].flatMap { try? Wire.decode(Said.self, from: $0) }, sent: r.words("problem")) { PanelNoteLine(text: p, level: .critical).underHeader() }
        }
    }
}
/// The one click, and other lengths behind the same menu.
private struct StartLine: View {
    let r: JSONValue
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let running = r["preset"]?.string, drives = (r["choices"]?.items ?? []).filter { $0["kind"] == "drive" && $0["now"] == "yes" }
        SettingsLine(SettingsWords.keepAwakeFor, keys: ["awake-start"], icon: { LineSymbol("timer") }) {
            if let running { ActButton(SettingsWords.endTimer, key: "awake-start") { await store.awake("awake-start", "end", ["id": .string(running)]) } } else {
                Menu(SettingsWords.start) {
                    SessionLengths(start: start)
                    if !drives.isEmpty { Divider(); ForEach(drives, id: \.["id"]) { d in Button(SettingsWords.whileThere(d["title"]?.string ?? "")) { start(["while": d["id"] ?? .null]) } } }
                }
                .fixedSize().disabled(store.running.contains("awake-start")).accessibilityLabel(SettingsWords.keepAwakeFor)
            }
        }
    }
    private func start(_ a: [String: JSONValue]) { Task { await store.awake("awake-start", "start", a) } }
}
struct SessionLengths: View {
    let start: ([String: JSONValue]) -> Void
    var body: some View {
        ForEach([1, 2, 4, 8], id: \.self) { h in Button(SettingsWords.length(minutes: h * 60)) { start(["for_s": .number(Double(h) * 3600)]) } }
        if let m = Morning.next { Button(PanelWords.until(When.at(m))) { start(["until": Wire.value(m)]) } }
        Button(SettingsWords.untilIEnd) { start(["indefinite": true]) }
    }
}
private struct ReasonsCard: View {
    let r: JSONValue
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let all = r["reasons"]?.items ?? [], on = all.filter { [nil, "active"].contains($0["state"]?.string) }, held = all.filter { a in !on.contains { $0["id"] == a["id"] } }, others = SettingsWords.otherApps((r["others"]?.items ?? []).compactMap { $0["name"]?.string })
        SettingsCard(store.far == nil ? SettingsWords.reasons : FleetWords.reasons, note: others) {
            if on.isEmpty { SettingsLine(SettingsWords.noReasons, icon: { LineSymbol(Part.awakeOff.name) }) { EmptyView() } }
            ForEach(on, id: \.["id"]) { line($0) }
        }
        if !held.isEmpty { SettingsCard(SettingsWords.pausedReasons) { ForEach(held, id: \.["id"]) { line($0) } } }
    }
    /// Three buttons with one name do not say what they pause.
    private static func said(_ title: String, _ act: String) -> String { "\(act), \(HelperCore.Text.safe(title, max: 40))" }
    @ViewBuilder private func line(_ a: JSONValue) -> some View {
        let id = a["id"]?.string ?? "", key = "awake/" + id, ours = a["quoted"].map { $0 != true } ?? ["automatic", "always", "timer"].contains(a["kind"]?.string), by = a["by"]?.string.flatMap(Provider.init), title = (try? Wire.decode(AwakeReason.self, from: a)).map(AwakeSaid.title) ?? a["title"]?.string ?? "", can = Set((a["can"]?.items ?? []).compactMap(\.string)), state = a["state"]?.string ?? ""
        SettingsLine(ours ? HelperCore.Text.safe(title, max: 60) : SettingsWords.quote(title), SettingsWords.join(by.flatMap { a["proof"] == "claimed" ? say("AwakeTab.reportedBy", $0.title) : title.contains($0.title) ? nil : $0.title }, a["until"]?.date.map { say("AwakeTab.until", When.at($0)) }, a["while"].flatMap { w in w["title"]?.string.map { SettingsWords.quote(AwakeSaid.condition(w["id"]?.string, sent: $0), max: 30) } }, SettingsWords.state(state)), level: ["limited", "unconfirmed"].contains(state) ? .fast : .calm, keys: [key], icon: { if let by { ProviderIcon(provider: by, size: PanelLook.icon) } else { LineSymbol("clock") } }) {
            HStack(spacing: 8) {
                if can.contains("extend") { MoreMenu(HelperCore.Text.safe(title, max: 60)) { Button(SettingsWords.halfHour) { act(key, "extend", ["id": .string(id), "for_s": 1800]) } } }
                if can.contains("resume") { ActButton(SettingsWords.resume, key: key, spoken: Self.said(title, SettingsWords.resume)) { await store.awake(key, "resume", ["id": .string(id)]) } }
                else if can.contains("end") { ActButton(SettingsWords.end, key: key, spoken: Self.said(title, SettingsWords.end)) { await store.awake(key, "end", ["id": .string(id)]) } }
                else if can.contains("pause") { ActButton(SettingsWords.pause, key: key, spoken: Self.said(title, SettingsWords.pause)) { await store.awake(key, "pause", ["id": .string(id)]) } }
            }
        }
    }
    private func act(_ key: String, _ action: String, _ a: [String: JSONValue]) { Task { await store.awake(key, action, a) } }
}
/// Screen, battery, Low Power Mode and the length of one click.
private struct LimitsCard: View {
    let r: JSONValue, target: SettingsAim
    @Environment(SettingsStore.self) private var store
    @State private var isOpen = false
    @Environment(\.showsDeeper) private var shows
    /// The guards that hold now. The bell and the length of one click guard nothing.
    private func on(_ s: JSONValue) -> Int {
        let hasBattery = r["hasBattery"]?.bool != false
        return [r["screen"] == nil && s["display"]?.bool == true, hasBattery && (AwakeNumbers.battery(s["battery"]) ?? 0) > 0, hasBattery && s["low_power"]?.bool == true, s["drives"]?.items.isEmpty == false].count { $0 }
    }
    var body: some View {
        let s = r["settings"] ?? .null, open = isOpen || shows
        SettingsCard {
            FoldRow(title: SettingsWords.limits, detail: SettingsWords.safeguardsOn(on(s)), symbol: "checkmark.shield", isOpen: open) { isOpen.toggle() }
            if open {
            if r["screen"] == nil { toggle("display", SettingsWords.displayToo, "display", s) }
            if r["hasBattery"]?.bool != false {
                SettingsLine(SettingsWords.stopBattery, keys: ["awake/battery"], icon: { LineSymbol("battery.25percent") }) {
                    if let limit = AwakeNumbers.battery(s["battery"]) {
                        HelperMenu(SettingsWords.stopBattery, value: limit, choices: Choices.of([0, 10, 20, 30, 40, 50], and: limit) { $0 == 0 ? SettingsWords.noLimit : say("AwakeTab.orLess", $0) }) { await save("battery", $0 == 0 ? .null : .number(Double($0))) }
                    } else { InfoNote(FleetWords.unknown) }
                }
                toggle("low_power", SettingsWords.lowPower, "bolt.slash", s)
            }
            DrivesAwake(r: r)
            if target.far != nil || store.field("awake.notify")?.inUse != false { toggle("notify", SettingsWords.tellMe, "bell", s) }
            SettingsLine(SettingsWords.oneClick, keys: ["awake/duration"], icon: { LineSymbol("timer") }) {
                if let now = AwakeNumbers.duration(s["duration"]) {
                    HelperMenu(SettingsWords.oneClick, value: now, choices: Choices.of([30, 60, 120, 240, 480], and: now) { SettingsWords.length(minutes: $0) }) { await save("duration", .number(Double($0) * 60)) }
                } else { InfoNote(FleetWords.unknown) }
            }
            }
        }
    }
    private func toggle(_ name: String, _ title: String, _ symbol: String, _ s: JSONValue) -> some View { SettingsLine(title, keys: ["awake/" + name], icon: { LineSymbol(symbol) }) { HelperSwitch(title, value: s[name]?.bool ?? false) { await save(name, .bool($0)) } } }
    private func save(_ name: String, _ v: JSONValue) async -> Bool {
        return await store.awake("awake/" + name, "set", ["name": .string(name), "value": v], on: target)
    }
}
/// Drives that must not go to sleep while the Mac is kept awake. One that was chosen and is away stays in the list.
private struct DrivesAwake: View {
    let r: JSONValue
    @Environment(SettingsStore.self) private var store
    private static let key = "awake/drives"
    var body: some View {
        let chosen = r["settings"]?["drives"]?.items.compactMap(\.string) ?? [], now = r["drives"]?.items ?? [], here = (r["choices"]?.items ?? []).filter { $0["kind"] == "drive" }.compactMap { c in c["id"]?.string.map { (id: $0.hasPrefix("drive:") ? String($0.dropFirst(6)) : $0, title: c["title"]?.string ?? $0) } }
        let all = here + chosen.filter { c in !here.contains { $0.id == c } }.map { c in (id: c, title: now.first { $0["id"]?.string == c }?["title"]?.string ?? c) }
        if !all.isEmpty {
            let bad = now.first { $0["state"] == "unavailable" }?.words("note")
            SettingsLine(SettingsWords.drivesAwake, bad ?? SettingsWords.drivesAwakeDetail, level: bad == nil ? .calm : .fast, keys: [Self.key], icon: { LineSymbol(Symbols.externalDrive) }) {
                Menu(chosen.isEmpty ? SettingsWords.none : chosen.count == 1 ? all.first { $0.id == chosen[0] }.map { HelperCore.Text.safe($0.title, max: 24) } ?? SettingsWords.someChosen(1) : SettingsWords.someChosen(chosen.count)) {
                    ForEach(all, id: \.id) { d in Toggle(HelperCore.Text.safe(d.title, max: 40), isOn: Binding { chosen.contains(d.id) } set: { set(chosen.filter { $0 != d.id } + ($0 ? [d.id] : [])) }).disabled(chosen.count >= 8 && !chosen.contains(d.id)) }
                }
                .fixedSize().disabled(store.running.contains(Self.key)).accessibilityLabel(SettingsWords.drivesAwake)
            }
        }
    }
    private func set(_ ids: [String]) { Task { await store.awake(Self.key, "set", ["name": "drives", "value": ids.isEmpty ? .null : .array(ids.map(JSONValue.string))]) } }
}
extension SettingsStore {
    @discardableResult func awake(_ key: String, _ action: String, _ args: [String: JSONValue], on picked: SettingsAim? = nil) async -> Bool {
        let target = picked ?? aim
        guard target != .all else { return false }
        if target == .here, aim == .here, action == "set", args["name"] == "notify", args["value"] == true, system.alerts == .notAsked { await system.requestAlerts() }
        let request = args.merging(["action": .string(action)]) { $1 }.merging(target.args) { $1 }
        let ok = await run(key, "awake-set", request, reloads: target == .here) != nil
        await look("awake", target.args.merging(["choices": true]) { $1 })
        return ok
    }
}
enum Morning { static var next: Date? { Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 8), matchingPolicy: .nextTime) } }

/// For a helper that does not send the full report yet.
private struct AwakeBefore: View {
    @Environment(SettingsStore.self) private var store
    private var more: [SetupField] { (store.report?.fields ?? []).filter { $0.group == "awake" && $0.id != "awake.mode" } }
    var body: some View {
        let a = store.me?.awake
        NowHeader(a?.awake == true ? Part.awake.name : Part.awakeOff.name, a.map { $0.awake ? SettingsWords.awakeNow : SettingsWords.canSleep } ?? SettingsWords.awakeUnknown, a?.note.map { HelperCore.Text.safe($0, max: 160) } ?? (a?.awake == true ? SettingsWords.screenMayTurnOff : ""), level: a?.awake == true ? .calm : .old) { EmptyView() }
        SettingsCard { AwakeChoices() }
        FieldsCard(fields: more)
        SettingsCard(SettingsWords.requests, note: SettingsWords.otherApps(a?.otherHolders ?? [])) {
            let holds = a?.holds ?? []
            if holds.isEmpty { SettingsLine(SettingsWords.noRequests, icon: { LineSymbol(Part.requests.name) }) { EmptyView() } }
            ForEach(holds) { h in
                let key = "hold/" + h.id, tool = Provider(rawValue: h.by)
                SettingsLine(SettingsWords.quote(h.reason), SettingsWords.join(tool?.title ?? HelperCore.Text.safe(h.by, max: 30), say("AwakeTab.until2", When.at(h.until))), keys: [key], icon: { if let tool { ProviderIcon(provider: tool, size: PanelLook.icon) } else { LineSymbol(Part.agents.name) } }) {
                    ActButton(SettingsWords.endRequest, key: key, spoken: "\(SettingsWords.endRequest), \(HelperCore.Text.safe(h.reason, max: 40))") { await store.run(key, "release", ["id": .string(h.id)]) }
                }
            }
        }
    }
}
/// One of a few. The time is chosen in its own menu, so nothing is set until a time is.
struct AwakeChoices: View {
    var hasTimer = true
    @Environment(SettingsStore.self) private var store
    @State private var wanted: AwakeMode?
    private var key: String { SettingsStore.key("awake.mode") }
    private var mode: AwakeMode? { store.config?.awakeMode ?? store.me?.awake?.mode }
    private var until: Date? { store.config?.awakeUntil ?? store.me?.awake?.modeUntil }
    var body: some View {
        line(.auto, SettingsWords.automatic, SettingsWords.automaticDetail, isOn: mode == .auto || !hasTimer && mode == .timed)
        line(.on, SettingsWords.always, nil, isOn: mode == .on)
        if hasTimer {
            HStack(spacing: 0) {
                ChoiceLine(SettingsWords.until, mode == .timed ? until.map { "\(PanelWords.until(When.at($0))) · \(SettingsWords.untilDetail)" } : SettingsWords.untilDetail, isOn: mode == .timed, isBusy: wanted == .timed) { if let m = Morning.next { set(.timed, m) } }
                Menu(SettingsWords.untilChoose) {
                    ForEach([1, 2, 4, 8], id: \.self) { h in Button(SettingsWords.length(minutes: h * 60)) { set(.timed, Date().addingTimeInterval(Double(h) * 3600)) } }
                    if let m = Morning.next { Button(PanelWords.until(When.at(m))) { set(.timed, m) } }
                }
                .fixedSize().padding(.trailing, SettingsLook.pad)
            }
        }
        line(.off, SettingsWords.off, SettingsWords.offDetail, isOn: mode == .off)
        if let p = store.problems[key] { ProblemNote(p).padding(.horizontal, SettingsLook.pad).padding(.bottom, 6) }
    }
    private func line(_ m: AwakeMode, _ title: String, _ detail: String?, isOn: Bool) -> some View { ChoiceLine(title, detail, isOn: isOn, isBusy: wanted == m) { set(m, nil) } }
    private func set(_ m: AwakeMode, _ until: Date?) {
        guard wanted == nil else { return }; wanted = m
        Task {
            if m == .timed || store.field("awake.mode") == nil { await store.run(key, "awake-mode", ["mode": .string(m.rawValue)].merging(until.map { ["until": Wire.value($0)] } ?? [:]) { $1 }) } else { await store.choose(["awake.mode": .string(m.rawValue)]) }
            wanted = nil
        }
    }
}
