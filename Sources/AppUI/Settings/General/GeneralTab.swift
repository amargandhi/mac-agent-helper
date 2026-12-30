import SwiftUI
import HelperCore
import struct SwiftUI.Text

struct GeneralTab: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        SettingsPage {
            SettingsCard { ThisMacLine(); LoginLine(); NotificationsLink() }
            SettingsCard { LanguageLine() }
            UpdatesCard()
            RefreshCard()
            ReplaysCard()
            SettingsCard {
                let isDone = store.config?.setupDone == true, isLeft = !isDone && SetupGuide.isUnfinished
                SettingsLine(isLeft ? SettingsWords.resumeSetUp : isDone ? SettingsWords.setUpAgain : SettingsWords.setUpFirst, isLeft ? SettingsWords.resumeDetail : nil, icon: { LineSymbol(Part.setup.name) }) { Button(SettingsWords.openSetUp) { SettingsLinker.openSetup() } }
                AgentSetUpLine()
                SettingsLine(SettingsWords.dataFolder, icon: { LineSymbol("folder") }) { Button(SettingsWords.showInFinder) { NSWorkspace.shared.activateFileViewerSelecting([LocalFiles.folder]) } }.help(ShortPath.of(LocalFiles.folder.path(percentEncoded: false)))
            }
            ElsewhereCard()
            if RemoveRun.isPossible { SettingsCard { RemoveLine() } }
        }
    }
}
/// Set-up by an agent: one click has the words ready to paste.
private struct AgentSetUpLine: View {
    var body: some View {
        SettingsLine(say("Settings.agentSetUp"), say("Settings.agentSetUp.what"), icon: { LineSymbol(Part.agents.name) }) {
            CopyTextButton(title: say("Settings.agentSetUp.show"), text: SettingsWords.agentPrompt).help(SettingsWords.agentPrompt + "\n\n" + SettingsWords.agentReverses)
        }
    }
}
/// macOS chooses the language, so this says which one it is and opens the page where it is chosen.
private struct LanguageLine: View {
    var body: some View {
        let code = Language.current.code
        SettingsLine(say("Settings.language"), Locale(identifier: code).localizedString(forIdentifier: code), icon: { LineSymbol("character.bubble") }) { Button(say("Settings.language.open")) { SystemSettings.open("com.apple.Localization-Settings.extension") }.fixedSize() }.help(say("Settings.language.what"))
    }
}
/// This Mac as every other Mac shows it: its picture, and its name, changed where it stands.
struct ThisMacLine: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let id = store.myID, title = store.field("macs.name")?.value?.string ?? store.me?.title ?? store.config?.macTitle ?? ""
        SettingsLine(SettingsWords.mac(title), MacPicture.name(store.me?.modelCode) ?? SettingsWords.thisMac, keys: [SettingsStore.key("macs.name")], icon: { MacIcon(id, title) }) { EmptyView() }
        .named(store.naming("mac", id))
    }
}
/// The lines both General and the set-up show.
struct LoginLine: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let s = store.system
        VStack(alignment: .leading, spacing: 0) {
            SettingsLine(SettingsWords.openAtLogin, icon: { LineSymbol("menubar.arrow.up.rectangle") }) { HelperSwitch(SettingsWords.openAtLogin, value: s.login == .on || s.login == .needsApproval) { await s.setLogin($0) }.disabled(s.login == .unknown) }.help(SettingsWords.openAtLoginDetail)
            if s.login == .needsApproval { SettingsLine(SettingsWords.needsApproval, level: .fast, icon: { LineSymbol(Symbols.warning, .fast) }) { Button(SettingsWords.openLoginItems) { SystemSettings.openLoginItems() } } }
            if s.loginFailed { PanelNoteLine(text: Beside.sentences([SettingsWords.loginFailed, SettingsWords.loginFix]), level: .critical).padding(.leading, SettingsLook.toText).padding(.bottom, 6) }
        }
    }
}
/// The switch, what is in the way beside it, and once they are on, which Mac shows them and how.
struct AlertsLine: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let f = store.field("notify.on"), problem = store.alertProblem
        SettingsLine(SettingsWords.notifications, f?.what ?? SettingsWords.notificationsDetail, keys: [SettingsStore.key("notify.on")], icon: { LineSymbol(Part.notifications.name) }) {
            HelperSwitch(SettingsWords.notifications, value: f?.value?.bool ?? store.config?.notify ?? false) { await store.setAlerts($0) }.disabled(f == nil)
        }
        if let problem {
            SettingsLine(problem.text, level: .fast, icon: { LineSymbol(Symbols.warning, .fast) }) {
                if problem.asks { Button(SettingsWords.requestNotifications) { Task { await store.askForAlerts() } }.fixedSize() } else { Button(SettingsWords.openNotifications) { SystemSettings.openAlertSettings() }.fixedSize() }
            }
        }
        if f?.value?.bool == true {
            if let t = store.field("notify.target"), let all = t.choices, all.count > 1 { FieldLine("notify.target", symbol: Part.macs.name) }
            if store.notifiesHere { FieldLine("notify.sound", symbol: "speaker.wave.2") }      // another Mac goes by its own choice
        }
    }
}

private struct RefreshCard: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        if store.field(RefreshKind.local.rawValue) != nil {
            SettingsCard(say("Refresh.title"), note: say("Refresh.note")) {
                if let limits = store.field("accounts.check_every_min") {
                    row(limits, SettingsWords.readLimits, automatic: 900, choices: [300, 1800, 3600], minutes: true)
                }
                ForEach(RefreshKind.allCases, id: \.rawValue) { k in
                    if let field = store.field(k.rawValue) {
                        row(field, field.title, automatic: k.automatic, choices: k.choices)
                    }
                }
            }
        }
    }

    private func row(_ field: SetupField, _ title: String, automatic: Int, choices: [Int], minutes: Bool = false) -> some View {
        func time(_ seconds: Int) -> String {
            Duration.seconds(seconds).formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2).locale(Figures.locale))
        }
        func value(_ n: Int) -> JSONValue { minutes ? .number(Double(n / 60)) : n == automatic ? "auto" : .string(String(n)) }
        let first = value(automatic), current = field.value ?? first
        var options = [(first, "\(SettingsWords.automatic) (\(time(automatic)))")] + choices.map { (value($0), time($0)) }
        // Keep custom intervals entered in Accounts or by an earlier agent.
        if minutes, let n = current.double, (5...1440).contains(n), !options.contains(where: { $0.0 == current }) { options.append((current, time(Int(n) * 60))) }
        return SettingsLine(title, keys: [SettingsStore.key(field.id)], icon: { EmptyView() }) {
            HelperMenu(title, value: current, choices: options) { await store.choose([field.id: $0]) }
        }
        .disabled(!field.mayChange).help(field.what)
    }
}
