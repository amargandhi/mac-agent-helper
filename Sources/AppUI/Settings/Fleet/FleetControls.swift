import SwiftUI
import HelperCore
import struct SwiftUI.Text

extension FleetSettings {
    func name(_ id: String) -> String { SettingsWords.mac(macs.first { $0.id == id }?.title ?? id) }
    func names(_ ids: [String]) -> String { SettingsWords.list(ids.map(name)) }
    func onDetail(_ v: FleetValue) -> String? {
        v.state == .mixed ? Beside.label(SettingsWords.on, names(v.on)) : nil
    }
}

/// macOS sets every binding when the tick is pressed. Only the first sends the helper's one act.
struct FleetFlag<Icon: View>: View {
    let f: FleetSettings, value: FleetValue, title: String
    var note: String? = nil
    @ViewBuilder let icon: Icon
    @Environment(SettingsStore.self) private var store
    @State private var sent = OnItsWay<Bool>()
    var body: some View {
        SettingsLine(title, (sent.wanted == nil ? f.onDetail(value) : nil) ?? note, keys: [value.id], icon: { icon }) {
            if value.state == .unknown { InfoNote(FleetWords.unknown).disabled(true) }
            else {
                Toggle(title, sources: sources, isOn: \.self)
                    .toggleStyle(.checkbox).labelsHidden().accessibilityLabel(title)
            }
        }
    }
    private var sources: [Binding<Bool>] {
        value.macs.enumerated().map { index, mac in
            Binding { sent.wanted ?? (mac.value == true) } set: { wanted in
                guard index == 0 else { return }
                Motion.run(Motion.flip) {
                    _ = sent.pick(wanted, now: value.value?.bool) { await store.fleet(value, to: .bool($0)) }
                }
            }
        }
    }
}

/// A missing battery limit is a choice in its own right, separate from Different.
struct FleetMenu: View {
    let f: FleetSettings, value: FleetValue, title: String, symbol: String, choices: [JSONValue], word: (JSONValue) -> String
    @Environment(SettingsStore.self) private var store
    @State private var sent = OnItsWay<JSONValue>()
    private var detail: String? {
        guard sent.wanted == nil, value.state == .mixed else { return nil }
        return value.macs.map { Beside.label(f.name($0.mac), word($0.value)) }.joined(separator: " · ")
    }
    var body: some View {
        let now = value.state == .mixed ? nil : value.value ?? JSONValue.null
        SettingsLine(title, detail, keys: [value.id], icon: { LineSymbol(symbol) }) {
            if value.state == .unknown { InfoNote(FleetWords.unknown).disabled(true) }
            else {
                Picker(title, selection: Binding<JSONValue?> { sent.wanted ?? now } set: { next in
                    guard let next else { return }
                    Motion.run(Motion.flip) { _ = sent.pick(next, now: now) { await store.fleet(value, to: $0) } }
                }) {
                    if now == nil { Text(FleetWords.different).tag(JSONValue?.none).disabled(true) }
                    if let now, !choices.contains(now) { Text(word(now)).tag(JSONValue?.some(now)).disabled(true) }
                    ForEach(choices, id: \.self) { Text(word($0)).tag(JSONValue?.some($0)) }
                }
                .labelsHidden().fixedSize().accessibilityLabel(title)
            }
        }
    }
}
