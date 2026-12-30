import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// The second door: something to paste, then what the agent does as it does it. The agent uses the same fields as the questions.
struct SetupAgent: View {
    let guide: SetupGuide, finish: () -> Void
    @Environment(SettingsStore.self) private var store
    fileprivate static let stop = "setup/stop"; private static let retry = "setup/retry"
    @State private var past: Date?          // a run that was over before this page opened: a new visit gets the words to paste again
    var body: some View {
        let visit = guide.visit
        let all = store.report?.progress, p = all?.startedAt == past ? nil : all, asked = store.report?.waiting, who = (asked?.by ?? p?.agent).map(SettingsWords.agent)
        let hasFailed = p?.failed?.isEmpty == false, isOver = p?.finishedAt != nil || p?.stoppedAt != nil
        SetupPage(asked != nil ? SettingsWords.agentWaits(who ?? "") : p == nil ? SettingsWords.pasteHere : p?.stoppedAt != nil ? SettingsWords.agentStopped : hasFailed ? SettingsWords.setupPartly : isOver ? SettingsWords.agentDone : SettingsWords.agentAt(who ?? ""),
                  asked != nil ? nil : p == nil ? SettingsWords.agentReverses : p?.stoppedAt != nil ? SettingsWords.agentStoppedDetail : isOver ? nil : p?.step.map { SettingsWords.quote($0, max: 100) }, small: true) {
            AskedCard().frame(maxWidth: SetupLook.card)
            if p == nil, asked == nil { SetupPaste(SettingsWords.agentPrompt); SetupNote(SettingsWords.waitingAgent, isBusy: true) }
            if isOver, p?.stoppedAt == nil, LeftToPerson.isNeeded(store) || LeftToPerson.wantsAlerts(store) { SetupLeft() }
            if let p {
                SetupCard { ForEach(SetupStep.allCases) { AgentStepLine(step: $0, done: p.done, failed: p.failed ?? []) } }
                let mine = (p.left + (store.report?.left ?? []).filter { n in n.who == "person" && !p.left.contains(n) }).filter { $0.field != "asked" }
                if !mine.isEmpty { SetupNote(SettingsWords.needsYouNow); SetupCard { ForEach(mine, id: \.what) { NeedLine(need: $0) } } }
            }
            ForEach([Self.stop, Self.retry], id: \.self) { k in if let bad = store.problems[k] { SetupNote(Beside.sentences([HelperCore.Text.safe(bad.message, max: 200), bad.fix]), level: .critical) } }
        } foot: {
            if let b = guide.previous { FootButton(SettingsWords.back, key: .init("[")) { guide.go(b) }.disabled(guide.isSaving) }
            if asked != nil || p.map({ $0.finishedAt == nil && $0.stoppedAt == nil }) == true { FootButton(SettingsWords.stopSetup, isBusy: store.running.contains(Self.stop)) { Task { await store.run(Self.stop, "setup-set", SetupReport.about("stop", store.report?.progress, asked)) } } }
            switch guide.move(store) {
            case .retry:
                FootButton(SettingsWords.finish, isBusy: guide.isSaving, busy: SettingsWords.savingSetup, action: finish)
                if let shown = store.report?.progress { FootButton(SettingsWords.tryAgain, isMain: true, isBusy: store.running.contains(Self.retry)) { Task { await store.run(Self.retry, "setup-set", SetupReport.about("retry", shown)) } } }
            case .finish: FootButton(SettingsWords.done, isMain: true, isBusy: guide.isSaving, busy: SettingsWords.savingSetup, action: finish).disabled(!guide.canGoOn || store.isDown)
            default: EmptyView()
            }
        }
        .onAppear { if !store.model.isPreview, !LeftToPerson.isNeeded(store), let q = store.report?.progress, q.finishedAt != nil || q.stoppedAt != nil, q.failed?.isEmpty != false { past = q.startedAt } }
        .task(id: visit) { if let visit { await guide.liveAgent(store, visit: visit) } }
    }
}
/// One line to paste, with a button that copies it.
struct SetupPaste: View {
    let text: String
    @State private var copied = false
    init(_ text: String) { self.text = text }
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            FootButton(copied ? SettingsWords.copied : SettingsWords.copy) { NSPasteboard.general.clearContents(); copied = NSPasteboard.general.setString(text, forType: .string) }.buttonBorderShape(.capsule).controlSize(.large)
        }
        .padding(SetupLook.pad).background(SetupLook.paper, in: .rect(cornerRadius: SetupLook.corner)).frame(maxWidth: SetupLook.card).task(id: copied) { guard copied else { return }; try? await Task.sleep(for: .seconds(2)); copied = false }
    }
}
private struct AgentStepLine: View {
    let step: SetupStep, done: [String], failed: [SetupFailed]
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let group = step.rawValue, touched = done.contains { $0.hasPrefix(group + ".") }, bad = failed.filter { $0.field.hasPrefix(group + ".") }
        SetupRow(SettingsWords.short(step), bad.first.map { b in SettingsWords.join(store.field(b.field)?.title, HelperCore.Text.safe(b.why, max: 200)) } ?? StepNow.words(step, store), level: bad.isEmpty ? .calm : .critical) { Image(symbol: SetupLook.symbol(step)).foregroundStyle(PanelLook.quiet).frame(width: 24) }
            end: { if !bad.isEmpty { EmptyView() } else if touched { DoneMark(SettingsWords.done) } else { Text(SettingsWords.asIs).font(SetupLook.note) } }.animation(Motion.fade, value: touched)
    }
}
/// What only a person can do, with the way there.
private struct NeedLine: View {
    let need: SetupNeed
    /// The helper says these in English, for agents. In the window they are in its own language.
    private var words: (String, String?) {
        switch need.field {
        case "vpn.file": (say("Settings.vpn.file.title"), say("Settings.importMessage"))
        case "macs.others": (SettingsWords.short(.macs), say("Setup.none.sentence"))
        case "accounts.names": (Provider.allCases.first { need.what.hasPrefix("Sign in to \($0.title) again") }.map { say("Panel.signInAgainHere", $0.title) } ?? say("Panel.signInFirst"), nil)
        default: (HelperCore.Text.safe(need.what, max: 140), need.how.map { HelperCore.Text.safe($0, max: 100) })
        }
    }
    var body: some View {
        let (what, how) = words
        SetupRow(what, how) { Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(PanelLook.text(.fast)).frame(width: 24) } end: {
            if let tab = ["vpn": "vpn", "history": "storage", "macs": "macs", "accounts": "accounts", "drives": "storage"][String(need.field.prefix { $0 != "." })] { RowButton(say("Settings.openHere")) { SettingsLinker.opener?(tab) } }
        }
    }
}
/// Only what macOS leaves to a person, each ticked by itself once it is so.
struct SetupLeft: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let s = store.system
        SetupNote(SetupWord.leftTitle)
        SetupCard {
            SetupRow(SetupWord.leftSwitch, s.helperBlocked ? SetupWord.leftSwitchHow : nil) { Image(systemName: "switch.2").foregroundStyle(PanelLook.quiet).frame(width: 24) } end: {
                if s.helperBlocked { RowButton(SetupSay.switchOpen) { SystemSettings.openLoginItems() } } else { DoneMark(SettingsWords.done) }
            }
            if LeftToPerson.wantsAlerts(store) {
                SetupRow(SetupWord.leftAlerts, s.alerts == .on ? nil : SetupWord.leftAlertsHow) { Image(systemName: "bell").foregroundStyle(PanelLook.quiet).frame(width: 24) } end: {
                    if s.alerts == .on { DoneMark(SettingsWords.done) } else { RowButton(SetupWord.leftAllow) { if s.alerts == .off { SystemSettings.openAlertSettings() } else { Task { await s.requestAlerts() } } } }
                }
            }
        }
    }
}
