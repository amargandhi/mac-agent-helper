import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// accounts.shown: one switch for each provider, beside its picture. Drawn from the field, so its words, its level and who may change it
/// are the helper's, as for every other field. The last provider shown cannot be switched off: with none there would be nothing to show.
struct ShownProviders: View {
    @Environment(SettingsStore.self) private var store
    static let id = "accounts.shown"
    var body: some View {
        if let f = store.field(Self.id) {
            let all = (f.choices ?? []).map(\.value), picked = Ticks.picked(f.value ?? .array(all), all: all)     // nothing chosen: every one shown
            SettingsCard(f.title, note: f.what) {
                ForEach(f.choices ?? [], id: \.value) { c in
                    if let p = c.value.string.flatMap(Provider.init(rawValue:)) {
                        let on = picked.contains(c.value)
                        SettingsLine(p.title, keys: [SettingsStore.key(Self.id)], icon: { ProviderIcon(provider: p, size: PanelLook.icon) }) {
                            HelperSwitch(p.title, value: on) { yes in await store.change(Self.id) { Self.next(c.value, on: yes, $0, all: all) } }
                                .disabled(on && picked.count == 1)
                        }
                    }
                }
                ForEach(f.missing, id: \.what) { MissingNote(missing: $0).padding(.horizontal, SettingsLook.pad).padding(.bottom, 6) }
            }
            .disabled(!f.mayChange)
        }
    }
    /// One provider on or off, worked out from the list as it is when its turn comes. Never an empty list.
    static func next(_ c: JSONValue, on: Bool, _ now: JSONValue?, all: [JSONValue]) -> JSONValue {
        let now = now ?? .array(all), v = Ticks.setting(c, on: on, Ticks.picked(now, all: all), all: all, alone: [])
        if case .array(let list) = v, list.isEmpty { return now }
        return v
    }
}
