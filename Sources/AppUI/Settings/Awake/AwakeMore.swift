import SwiftUI
import HelperCore

struct AwakeMore: View {
    let r: JSONValue, target: SettingsAim
    @Environment(SettingsStore.self) private var store
    @Environment(\.showsDeeper) private var shows
    @State private var isOpen = false

    private var settings: JSONValue { r["settings"] ?? .null }
    private var hasWorkSettings: Bool {
        // The helper can omit every default setting. Even an empty sleep list identifies the new report.
        if r["slept"] != nil || r["lid"] != nil { return true }
        return ["after", "answer", "quiet", "commands", "remote", "builds", "strong", "mains_only", "disks"].contains { settings[$0] != nil }
    }
    private var lidNote: String? {
        guard case .object? = r["lid"] else { return nil }
        return say("AwakeMore.lid")
    }
    var body: some View {
        if hasWorkSettings {
            work
        }
        if let sleeps = r["slept"]?.items, !sleeps.isEmpty {
            SettingsCard(say("AwakeMore.sleeps")) {
                ForEach(sleeps.prefix(5), id: \.["id"]) { sleep in
                    let line = SleepLine(sleep)
                    SettingsLine(line.when, line.detail, icon: { LineSymbol(line.hadWork ? Symbols.search : Part.awakeOff.name, line.hadWork ? .calm : .old) }) {
                        if line.hadWork { InfoNote(say("AwakeMore.look")) }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private var work: some View {
        let open = isOpen || shows
        return SettingsCard(say("AwakeMore.work"), note: lidNote) {
            menu("after", say("AwakeMore.after"), "timer", minutes: Self.after, fallback: 600)
            toggle("commands", say("AwakeMore.commands"), "terminal")
            toggle("remote", say("AwakeMore.remote"), "network")
            toggle("builds", say("AwakeMore.builds"), "hammer")
            menu("answer", say("AwakeMore.answer"), Symbols.waiting, minutes: Self.answer, fallback: 3600)
            toggle("strong", say("AwakeMore.strong"), "display", note: say("AwakeMore.strongNote"))
            if r["hasBattery"]?.bool == true { toggle("mains_only", say("AwakeMore.mainsOnly"), "powerplug", fallback: false) }
            FoldRow(title: SettingsWords.moreOptions, detail: say("AwakeMore.more"), symbol: Symbols.settings, isOpen: open) { isOpen.toggle() }
            if open {
                menu("quiet", say("AwakeMore.quiet"), "clock", minutes: Self.quiet, fallback: 14400)
                toggle("disks", say("AwakeMore.disks"), Symbols.hardDisk, fallback: false)
            }
        }
    }
    private func menu(_ name: String, _ title: String, _ symbol: String, minutes: [Int], fallback: Double) -> some View {
        // Keep the helper's seconds even when a custom choice is not a whole minute.
        let now = settings[name]?.double ?? fallback
        let choices = Set(minutes.map { Double($0 * 60) } + [now]).sorted().map { ($0, Self.length($0)) }
        return SettingsLine(title, keys: ["awake/" + name], icon: { LineSymbol(symbol) }) {
            HelperMenu(title, value: now, choices: choices) { await save(name, .number($0)) }
        }
    }
    /// Minutes to choose from, here and for all Macs.
    static let after = [2, 5, 10, 20, 30, 60], answer = [0, 15, 60, 240], quiet = [10, 30, 60, 120, 240, 480, 720]
    static func length(_ seconds: Double) -> String {
        if seconds == 0 { return SettingsWords.off }
        guard seconds > 0, let whole = Int(exactly: seconds.rounded(.towardZero)) else { return FleetWords.unknown }
        if seconds == Double(whole), whole.isMultiple(of: 60) { return SettingsWords.length(minutes: whole / 60) }
        return Measurement(value: seconds, unit: UnitDuration.seconds).formatted(.measurement(width: .abbreviated, usage: .asProvided).locale(Figures.locale))
    }
    private func toggle(_ name: String, _ title: String, _ symbol: String, fallback: Bool = true, note: String? = nil) -> some View {
        SettingsLine(title, note, keys: ["awake/" + name], icon: { LineSymbol(symbol) }) {
            HelperSwitch(title, value: settings[name]?.bool ?? fallback) { await save(name, .bool($0)) }
        }
    }
    private func save(_ name: String, _ value: JSONValue) async -> Bool {
        await store.awake("awake/" + name, "set", ["name": .string(name), "value": value], on: target)
    }
}

/// Only the helper knows why the Mac slept and what was running at the time.
private struct SleepLine {
    let when: String, detail: String, hadWork: Bool
    init(_ sleep: JSONValue) {
        let at = sleep["at"]?.date, until = sleep["until"]?.date
        let length: String
        if let at, let until, until >= at { length = Figures.span(until.timeIntervalSince(at)) }
        else { length = say("AwakeMore.lengthUnknown") }
        when = SettingsWords.join(at.map(When.at) ?? SettingsWords.unknown, length)
        let why = Self.reason(sleep["why"]?.string)
        if case .array(let work)? = sleep["work"] {
            // Up in the dark for most of it: the work went on, so there is nothing to look at.
            let ran = sleep["ran"]?.double ?? 0, went = at.flatMap { a in until.map { $0.timeIntervalSince(a) } } ?? 0
            hadWork = !work.isEmpty && !(ran >= 60 && ran >= went * 0.9)
            detail = SettingsWords.join(why, Self.activity(work), ran >= 60 && !work.isEmpty ? say("AwakeMore.ran", Figures.span(ran)) : nil)
        } else {
            hadWork = false
            detail = why
        }
    }
    private static func reason(_ why: String?) -> String {
        switch why {
        case "idle": say("AwakeMore.why.idle")
        case "lid": say("AwakeMore.why.lid")
        case "battery": say("AwakeMore.why.battery")
        case "heat": say("AwakeMore.why.heat")
        case "chosen": say("AwakeMore.why.chosen")
        default: say("AwakeMore.why.unknown")
        }
    }
    private static func activity(_ work: [JSONValue]) -> String {
        guard let first = work.first else { return say("AwakeMore.nothing") }
        let agents = Provider.allCases.filter { provider in work.contains { $0["kind"] == "agent" && $0["tool"]?.string == provider.rawValue } }
        if !agents.isEmpty { return say("AwakeMore.while", SettingsWords.tools(agents)) }
        switch first["kind"]?.string {
        case "agent":
            if let name = first.words("name", max: 30), !name.isEmpty { return say("AwakeMore.while", SettingsWords.quote(name)) }
            return say("AwakeMore.while.agent")
        case "answer": return say("AwakeMore.while.answer")
        case "command": return say("AwakeMore.while.command")
        case "remote": return say("AwakeMore.while.remote")
        case "build": return say("AwakeMore.while.build")
        default: return say("AwakeMore.while.other")
        }
    }
}
