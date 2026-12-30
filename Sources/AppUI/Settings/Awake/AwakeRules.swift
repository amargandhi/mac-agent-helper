import SwiftUI
import HelperCore
import struct SwiftUI.Text

extension SettingsWords {
    static func safeguardsOn(_ n: Int) -> String { say("Settings.limits.on", n) }
    static func ruleCount(_ n: Int) -> String { say("Settings.rules.count", n) }
    static func rulesActive(_ n: Int) -> String { say("Settings.rules.active", n) }
}
struct RulesCard: View {
    let r: JSONValue
    @Environment(SettingsStore.self) private var store
    @State private var isAdding = false
    @State private var isOpen = false
    @Environment(\.showsDeeper) private var shows
    var body: some View {
        let rules = r["rules"]?.items ?? [], isPaused = r["rulesPaused"]?.bool == true, open = isOpen || shows
        SettingsCard(note: store.far == nil && (open || rules.isEmpty) ? SettingsWords.rulesNote : nil) {
            if rules.isEmpty { SettingsLine(SettingsWords.noRules, icon: { LineSymbol(Part.setup.name) }) { add } }
            else {
                // One row until somebody wants to see them.
                FoldRow(title: SettingsWords.rules, detail: SettingsWords.join(SettingsWords.ruleCount(rules.count), isPaused ? SettingsWords.state("paused") : SettingsWords.rulesActive(rules.count { $0["state"]?.string == "active" })), symbol: Part.setup.name, isOpen: open) { isOpen.toggle() }
            }
            if open { ForEach(rules, id: \.["id"]) { line($0) } }
            if open, !rules.isEmpty { SettingsLine(isPaused ? SettingsWords.state("paused")! : "", keys: ["awake/rules"], icon: { EmptyView() }) { HStack { ActButton(isPaused ? SettingsWords.resumeRules : SettingsWords.pauseRules, key: "awake/rules") { await store.awake("awake/rules", isPaused ? "resume" : "pause", ["id": "rules"]) }; add } } }
        }
        .sheet(isPresented: $isAdding) { RuleSheet(choices: r["choices"]?.items ?? [], key: "awake/new") { await store.awake("awake/new", "rule-add", $0) }.environment(store) }
    }
    /// The sheet opens with the list as it is known, and has it anew a moment later.
    private var add: some View { Button(SettingsWords.addRule) { isAdding = true; let to = store.aim; Task { await store.look("awake", to.args.merging(["choices": true]) { $1 }, fresh: true) } }.fixedSize() }
    private func line(_ a: JSONValue) -> some View {
        let id = a["id"]?.string ?? "", key = "awake/" + id, name = a["name"]?.string ?? "", state = a["state"]?.string ?? "", when = a["when"]?.items ?? []
        return SettingsLine(HelperCore.Text.safe(name, max: 40), SettingsWords.join(SettingsWords.list(when.map { HelperCore.Text.safe(AwakeSaid.choice($0), max: 30) }), state == "active" ? SettingsWords.awakeNow : SettingsWords.state(state), when.compactMap { $0.words("note") }.first), level: state == "limited" ? .fast : .calm, keys: [key], icon: { LineSymbol(Part.setup.name, state == "active" ? .calm : .old) }) {
            MoreMenu(HelperCore.Text.safe(name, max: 40)) {
                Button(state == "paused" ? SettingsWords.resume : SettingsWords.pause) { act(key, state == "paused" ? "resume" : "pause", id) }
                Button(SettingsWords.remove) { act(key, "rule-remove", id) }
            }
        }
    }
    private func act(_ key: String, _ action: String, _ id: String) { Task { await store.awake(key, action, ["id": .string(id)]) } }
}
/// A name, what has to be true, and the screen. The helper offers the conditions for the chosen Macs.
struct RuleSheet: View {
    let choices: [JSONValue], key: String, save: ([String: JSONValue]) async -> Bool
    @Environment(SettingsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var picked: Set<String> = []
    @State private var display = false
    private static let order = ["agent", "drive", "app", "power", "screen", "vpn", "network", "audio", "usb", "bluetooth", "processor", "idle"]
    private var kinds: [String] { let all = Set(choices.compactMap { $0["kind"]?.string }.filter { !["job", "command"].contains($0) }); return Self.order.filter(all.contains) + all.subtracting(Self.order).sorted() }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(SettingsWords.newRule).font(.title3.weight(.semibold))
            TextField(SettingsWords.ruleName, text: $name, prompt: Text(SettingsWords.ruleNamePrompt)).textFieldStyle(.roundedBorder)
                .accessibilityLabel(SettingsWords.ruleName)
            Text(SettingsWords.ruleWhen).font(PanelLook.note).foregroundStyle(PanelLook.quiet)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if kinds.isEmpty { Text(SettingsWords.noConditions).foregroundStyle(PanelLook.quiet) }
                    ForEach(kinds, id: \.self) { k in
                        Text(SettingsWords.kind(k)).font(PanelLook.heading).foregroundStyle(PanelLook.quiet).padding(.top, 4)
                        ForEach(choices.filter { $0["kind"]?.string == k }, id: \.["id"]) { c in
                            let id = c["id"]?.string ?? ""
                            Toggle(isOn: Binding { picked.contains(id) } set: { if $0 { picked.insert(id) } else { picked.remove(id) } }) { Text(HelperCore.Text.safe(AwakeSaid.choice(c), max: 50)); if let n = c["asks"]?.string.flatMap(SettingsWords.macAsks) ?? c.words("note", max: 100) { Text(n) } }      // nothing is sent, and macOS asks nothing, until the rule with it is saved
                        }
                    }
                }
                .toggleStyle(.checkbox).padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 240).background(.primary.opacity(0.045), in: .rect(cornerRadius: SettingsLook.corner))
            Toggle(SettingsWords.ruleDisplay, isOn: $display).toggleStyle(.checkbox)
            if let p = store.problems[key] { ProblemNote(p) }
            HStack {
                Spacer(); Button(SettingsWords.cancel) { store.clear(key); dismiss() }.keyboardShortcut(.cancelAction)
                ActButton(SettingsWords.saveRule, key: key, isMain: true) { if await save(["name": .string(name.trimmingCharacters(in: .whitespaces)), "when": .array(picked.sorted().map(JSONValue.string)), "display": .bool(display)]) { dismiss() } }
                    .keyboardShortcut(.defaultAction).disabled(picked.isEmpty || name.allSatisfy(\.isWhitespace))
            }
        }
        .padding(20).frame(width: 420)
    }
}
