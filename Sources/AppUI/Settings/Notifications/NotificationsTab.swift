import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Whether, where and how it is told, then a switch for each kind, then Keep awake, which works without the others.
struct NotificationsTab: View {
    @Environment(SettingsStore.self) private var store
    private static let symbols: [NoticeKind: String] = [.need: Part.requests.name, .finished: Part.agents.name, .expiring: "hourglass", .limits: Part.limits.name, .drive: Part.storage.name, .mac: Part.macs.name, .provider: "antenna.radiowaves.left.and.right"]
    var body: some View {
        let isOn = store.field("notify.on")?.value?.bool == true, isHere = store.notifiesHere
        SettingsPage {
            SettingsCard { AlertsLine(); if isOn, isHere { TestLine() } }
            SettingsCard(say("News.kinds"), note: isOn && !isHere ? say("News.elsewhere") : nil) {
                ForEach(NoticeKind.choices, id: \.self) { k in
                    FieldLine(k.field, symbol: Self.symbols[k])
                    if k == .finished, let f = store.field("notify.long_min"), store.field(k.field)?.value?.bool == true { LongMenu(field: f) }
                }
            }
            .disabled(!isOn || !isHere).opacity(isOn && isHere ? 1 : 0.55)
            SettingsCard(say("News.thisMac")) { FieldLine("awake.notify", symbol: Part.awake.name) }
        }
    }
}
private struct LongMenu: View {
    let field: SetupField
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let now = Int(field.value?.double ?? Double(NoticeChoice.long))
        SettingsLine(field.title, keys: [SettingsStore.key(field.id)], icon: { Color.clear.frame(width: 1, height: 1) }) {
            HelperMenu(field.title, value: now, choices: Choices.of(NoticeChoice.longOffered, and: now) { PanelWords.span(Double($0) * 60) }) { await store.choose([field.id: .number(Double($0))]) }
        }
        .disabled(!field.mayChange).help(field.what)
    }
}
/// Shows one as it will look and sound, now.
private struct TestLine: View {
    @Environment(SettingsStore.self) private var store
    @State private var sent: Bool?
    var body: some View {
        SettingsLine(say("News.test"), sent == true ? say("News.test.sent") : sent == false ? say("News.test.failed") : nil, level: sent == false ? .fast : .calm, icon: { LineSymbol("paperplane") }) {
            ActButton(say("News.test.send"), key: "notify.test") { sent = await store.system.sendTest(sound: store.field("notify.sound")?.value?.bool == true) }
        }
        .task(id: sent) { if sent == true { try? await Task.sleep(for: .seconds(6)); if !Task.isCancelled { sent = nil } } }
    }
}
/// General says how it stands and where it is chosen.
struct NotificationsLink: View {
    @Environment(SettingsStore.self) private var store
    @Environment(SettingsNavigator.self) private var navigator
    var body: some View {
        let isOn = store.field("notify.on")?.value?.bool
        SettingsLine(SettingsWords.notifications, store.alertProblem?.text ?? isOn.map { $0 ? say("News.on") : say("News.off") }, level: store.alertProblem == nil ? .calm : .fast, icon: { LineSymbol(Part.notifications.name) }) { Button(say("News.open")) { navigator.tab = .notifications }.fixedSize() }
    }
}
