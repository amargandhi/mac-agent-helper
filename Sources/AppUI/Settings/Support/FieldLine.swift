import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Draws one set-up field by its kind, so a new one needs no new screen. Says when a choice is kept but not in use yet.
struct FieldLine: View {
    let id: String, symbol: String?, title: String?, detail: String?, hidesNote: Bool
    @Environment(SettingsStore.self) private var store
    init(_ id: String, symbol: String? = nil, title: String? = nil, detail: String? = nil, hidesNote: Bool = false) { self.hidesNote = hidesNote; self.id = id; self.symbol = symbol ?? Self.symbols[id]; self.title = title; self.detail = detail }

    /// One picture for each field, wherever it is drawn. Not every field needs one.
    private static let symbols = ["history.level": "square.3.layers.3d", "prices.auto": "tag", "history.data": "doc.text", "history.providers": "square.stack", "history.data_claude": "doc.text", "history.data_codex": "doc.text", "history.data_antigravity": "doc.text", "history.every_h": "repeat", "history.from": "clock", "history.after_chat": "bubble.left.and.bubble.right",
        "history.when": "powerplug", "history.wifi": "wifi", "history.away": "externaldrive.badge.questionmark", "history.keep_days": "calendar", "history.keep": "archivebox", "history.max_gb": "chart.pie", "history.starts": "arrow.triangle.branch", "history.waits": "hourglass", "history.cowork": "person.2", "history.rules": "doc.plaintext", "history.guides": "book.closed", "history.outages": "exclamationmark.icloud", "history.resets": "arrow.counterclockwise", "vpn.vendors": "building.2", "vpn.if_down": "network.slash"]
    /// Fields whose name says it all. Their sentence is under the pointer.
    private static let plain: Set = ["macs.name", "accounts.check_every_min", "notify.target", "notify.sound", "history.data", "history.providers", "history.data_claude", "history.data_codex", "history.data_antigravity", "history.after_chat", "history.wifi", "history.when", "history.from", "history.max_gb", "history.keep_days", "history.level", "drives.keep_free_gb", "vpn.if_down", "vpn.vendors"]
    var body: some View {
        if let f = store.field(id) {
            VStack(alignment: .leading, spacing: 0) {
                switch f.kind {
                case .choices: ManyChoices(field: f, symbol: symbol, title: title ?? f.title, detail: words(f))
                case .`switch`: line(f) { HelperSwitch(title ?? f.title, value: f.value?.bool ?? false) { await store.choose([id: .bool($0)]) } }
                case .choice: line(f) { menu(f) }
                case .number where id == "history.every_h": line(f) { HoursMenu(field: f) }
                case .number: line(f) { NumberField(field: f) }
                case .text: line(f) { WordField(field: f) }
                default: line(f) { EmptyView() }
                }
                ForEach(f.missing, id: \.what) { MissingNote(missing: $0).padding(.leading, symbol == nil ? SettingsLook.pad : SettingsLook.toText).padding(.trailing, SettingsLook.pad).padding(.bottom, 6) }
            }
            .disabled(!f.mayChange).help(f.what)
        }
    }
    private func words(_ f: SetupField) -> String { SettingsWords.join(detail ?? (Self.plain.contains(id) ? nil : f.what), f.inUse || hidesNote ? nil : f.note.map { HelperCore.Text.safe($0, max: 160) } ?? SettingsWords.notInUse) }
    private func line(_ f: SetupField, @ViewBuilder _ control: () -> some View) -> some View {
        SettingsLine(title ?? f.title, words(f), keys: [SettingsStore.key(id)], icon: { if let symbol { LineSymbol(symbol) } }, control: control)
    }
    private func menu(_ f: SetupField) -> some View {
        let all = f.choices ?? [], now = f.value ?? .null
        let list = (all.contains { $0.value == now } ? [] : [(now, now == .null ? SettingsWords.notChosen : now.string ?? SettingsWords.unknown)]) + all.map { ($0.value, HelperCore.Text.safe($0.title, max: 40)) }
        return HelperMenu(title ?? f.title, value: now, choices: list) { await store.choose([id: $0]) }
    }
}
/// A card of fields. When none is in use yet, that is said once, under the card.
struct FieldsCard: View {
    var heading: String? = nil
    let fields: [SetupField]
    var body: some View {
        let isLater = !fields.isEmpty && fields.allSatisfy { !$0.inUse }
        if !fields.isEmpty { SettingsCard(heading, note: isLater ? SettingsWords.laterNote : nil) { ForEach(fields) { FieldLine($0.id, title: SettingsWords.field($0.id), hidesNote: isLater) } } }
    }
}
/// What has to happen before a choice can work.
struct MissingNote: View {
    let missing: SetupNeed
    var body: some View { PanelNoteLine(text: SettingsWords.join(HelperCore.Text.safe(missing.what, max: 160), missing.how.map { HelperCore.Text.safe($0, max: 120) }), level: .fast) }
}
/// Several of a list, ticked in a small window so a long list never fills the page.
private struct ManyChoices: View {
    let field: SetupField, symbol: String?, title: String, detail: String
    @Environment(SettingsStore.self) private var store
    @State private var isOpen = false
    /// The ticks as they were just made, until the helper has them all.
    @State private var ahead: JSONValue?
    @State private var waiting = 0
    private var value: JSONValue? { ahead ?? field.value }
    /// "same", "none" and "all" stand alone. The rest can be ticked together.
    private var alone: [SetupChoice] { (field.choices ?? []).filter { Self.words.contains($0.value.string ?? "") } }
    private var all: [SetupChoice] { (field.choices ?? []).filter { !Self.words.contains($0.value.string ?? "") } }
    private static let words: Set = ["same", "none", "all"]
    private var picked: [JSONValue] { Ticks.picked(value, all: all.map(\.value)) }
    private var now: String {
        if let c = alone.first(where: { $0.value == value }) { return HelperCore.Text.safe(c.title, max: 30) }
        return picked.isEmpty ? SettingsWords.none : picked.count >= all.count ? SettingsWords.allChosen : picked.count == 1 ? all.first { $0.value == picked[0] }.map { HelperCore.Text.safe($0.title, max: 30) } ?? SettingsWords.someChosen(1) : SettingsWords.someChosen(picked.count)
    }
    var body: some View {
        SettingsLine(title, detail, keys: [SettingsStore.key(field.id)], icon: { if let symbol { LineSymbol(symbol) } }) {
            Button { isOpen = true } label: { HStack(spacing: 9) { Text(now); Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)) } }.fixedSize().accessibilityLabel(title).accessibilityValue(now)
                .keyboardPopover(isPresented: $isOpen, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(alone, id: \.title) { c in ChoiceLine(HelperCore.Text.safe(c.title, max: 60), isOn: value == c.value) { save(c.value) } }
                        if !alone.isEmpty { Divider() }
                        ForEach(all, id: \.title) { c in
                            Toggle(isOn: Binding { picked.contains(c.value) } set: { on in tick(c.value, on) }) {
                                // One label over the whole width: two texts of their own left a gap between them that took no click.
                                VStack(alignment: .leading, spacing: 1) { Text(HelperCore.Text.safe(c.title, max: 60)); if let n = c.note { Text(HelperCore.Text.safe(n, max: 120)).font(PanelLook.note).foregroundStyle(PanelLook.quiet) } }.frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                            }
                        }
                    }
                    .toggleStyle(.checkbox).padding(16).frame(minWidth: 220)
                }
        }
    }
    private func save(_ v: JSONValue) { show(v) { await store.choose([field.id: v]) } }
    private func tick(_ c: JSONValue, _ on: Bool) {
        let all = all.map(\.value), alone = alone.map(\.value)
        show(Ticks.setting(c, on: on, picked, all: all, alone: alone)) { await store.change(field.id) { Ticks.setting(c, on: on, Ticks.picked($0, all: all), all: all, alone: alone) } }
    }
    private func show(_ v: JSONValue, _ send: @escaping () async -> Bool) { ahead = v; waiting += 1; Task { _ = await send(); waiting -= 1; if waiting == 0 { ahead = nil } } }
}
/// One tick more or less, in the order of the list. With nothing left it is "none" where the field has that word.
enum Ticks {
    static func picked(_ v: JSONValue?, all: [JSONValue]) -> [JSONValue] { if case .array(let a)? = v { a } else { v == "all" ? all : [] } }
    static func setting(_ c: JSONValue, on: Bool, _ now: [JSONValue], all: [JSONValue], alone: [JSONValue]) -> JSONValue {
        let next = all.filter { $0 == c ? on : now.contains($0) }
        return next.isEmpty && alone.contains("none") ? "none" : .array(next)
    }
}
/// Saved on Return or when the field is left. An empty field means no limit where the helper allows none.
/// How often copies are made. None of the time is a choice too, once the helper takes it.
struct HoursMenu: View {
    let field: SetupField
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let now = Int(field.value?.double ?? 6)
        HelperMenu(field.title, value: now, choices: Self.choices(field, now)) { await store.choose([field.id: .number(Double($0))]) }
    }
    static func choices(_ f: SetupField?, _ now: Int) -> [(Int, String)] { Choices.of(SettingsWords.hoursOffered.filter { Double($0) >= f?.min ?? 1 }, and: now, SettingsWords.every(hours:)) }
}
/// A tick beside a field for a moment after its value was kept, so that Return is answered.
struct KeptTick: View {
    @Binding var shows: Bool
    var body: some View {
        Image(systemName: Symbols.chosen).font(.system(size: 11, weight: .bold)).foregroundStyle(Look.good).opacity(shows ? 1 : 0).scaleEffect(shows || Motion.isStill ? 1 : 0.6).moves(Motion.flip, value: shows).frame(width: 14).accessibilityHidden(!shows).accessibilityLabel(SettingsWords.savedMark)
            .task(id: shows) { guard shows else { return }; AccessibilityNotification.Announcement(SettingsWords.savedMark).post(); try? await Task.sleep(for: .seconds(1.6)); shows = false }
    }
}
struct NumberField: View {
    let field: SetupField
    @Environment(SettingsStore.self) private var store
    @State private var text = ""
    @State private var isKept = false
    @FocusState private var isHere: Bool
    private var now: String { field.value?.double.map { $0.formatted(.number.grouping(.never).precision(.fractionLength(0...1))) } ?? "" }
    var body: some View {
        HStack(spacing: 6) {
            KeptTick(shows: $isKept)
            TextField(field.title, text: $text, prompt: Text(SettingsWords.noLimit)).labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 72).focused($isHere).onSubmit(save).onExitCommand { text = now }.accessibilityLabel(field.title)
            if let u = field.unit { Text(u).foregroundStyle(PanelLook.quiet).fixedSize() }
        }
        .onAppear { text = now }.onChange(of: now) { if !isHere { text = now } }.onChange(of: isHere) { if !isHere { save() } }
    }
    private func save() {
        let t = text.trimmingCharacters(in: .whitespaces); guard t != now else { return }
        guard let v = t.isEmpty ? JSONValue.null : Double(t.replacingOccurrences(of: ",", with: ".")).map(JSONValue.number) else { text = now; return }
        Task { if await store.choose([field.id: v]) { isKept = true } else { text = now } }
    }
}
struct WordField: View {
    let field: SetupField; var width: CGFloat?
    private var isTime: Bool { field.id == "history.from" }
    @Environment(SettingsStore.self) private var store
    @State private var text = ""
    @State private var isKept = false
    @FocusState private var isHere: Bool
    private var now: String { field.value?.string ?? "" }
    var body: some View {
        HStack(spacing: 6) { KeptTick(shows: $isKept); word }
    }
    private var word: some View {
        TextField(field.title, text: $text, prompt: SettingsWords.example(field.id).map { Text($0) }).labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(isTime ? .trailing : .leading).frame(width: width ?? (isTime ? 72 : 200)).focused($isHere).onSubmit(save).onExitCommand { text = now }.autocorrectionDisabled().accessibilityLabel(field.title)
            .onAppear { text = now }.onChange(of: now) { if !isHere { text = now } }.onChange(of: isHere) { if !isHere { save() } }
    }
    private func save() { let t = text.trimmingCharacters(in: .whitespaces); guard t != now, !t.isEmpty || field.id != "macs.name" else { text = now; return }; Task { if await store.choose([field.id: t.isEmpty ? .null : .string(t)]) { isKept = true } else { text = now } } }
}
