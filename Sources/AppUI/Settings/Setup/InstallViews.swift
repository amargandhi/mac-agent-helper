import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// The first thing anybody sees: what this is, and one button. The same window then shows the installation, and set-up opens in its place.
struct Welcome: View {
    let close: () -> Void
    @State private var installed = InstalledCopy()
    @State private var need: InstallNeed?
    @State private var run: InstallProgress?
    @State private var isRunning = false
    @State private var asksAgent = false
    @State private var need_: CGFloat = 0
    private let isStill: Bool, start: () -> AsyncStream<InstallRun.Update>
    private var answers: @MainActor () async -> Bool = { false }
    /// `answers`: the helper on this Mac replies.
    init(answers: @escaping @MainActor () async -> Bool, close: @escaping () -> Void) { self.answers = answers; self.close = close; isStill = false; start = { InstallRun.thisMac() } }
    /// For pictures and tests. It installs nothing.
    init(need: InstallNeed, run: InstallProgress? = nil, isRunning: Bool = false, asksAgent: Bool = false, start: @escaping () -> AsyncStream<InstallRun.Update> = { InstallRun.made(up: []) }) { close = {}; isStill = true; self.start = start; _need = State(initialValue: need); _run = State(initialValue: run); _isRunning = State(initialValue: isRunning); _asksAgent = State(initialValue: asksAgent) }

    var body: some View {
        let bad = run?.problem(isRunning: isRunning, mac: SettingsWords.mac(Host.current().localizedName ?? SettingsWords.thisMac)), still: SetupStill? = isWaiting ? .asleep : asksAgent && run == nil ? .agent : nil
        GeometryReader { g in
            let l = SetupLayout(g.size, need: need_, small: still != nil)
            ZStack(alignment: .top) {
                SetupLook.ground
                page(bad).onPreferenceChange(PageNeed.self) { [$need_] h in MainActor.assumeIsolated { if h > 0, abs($need_.wrappedValue - h) > 0.5 { Motion.run(Motion.move) { $need_.wrappedValue = h } } } }.id(shown).modifier(SetupTurn())
                if let still { SetupStillPicture(still: still, unit: l.unit, scale: l.scale).frame(height: max(0, l.words - l.top - 28 * l.unit), alignment: .bottom).offset(y: l.top).id(still).transition(.opacity).allowsHitTesting(false) }
                SetupFilm(hello, says: "").frame(width: l.film).scaleEffect(l.scale, anchor: .top).offset(y: l.top).opacity(still == nil ? 1 : 0).accessibilityHidden(true).zIndex(1)
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .top).environment(\.setupSize, g.size)
        }
        .ignoresSafeArea().frame(minWidth: AppRoots.setupLeast.width, minHeight: AppRoots.setupLeast.height - AppRoots.titleBar)
        // The switch is on: the installed app opens by itself, and set-up with it.
        .task(id: isWaiting) {
            guard isWaiting, !isStill, await InstalledCopy.waitUntilAllowed(isHeld: HelperApproval.isNeeded) else { return }
            openInstalled()
        }
        .task {
            guard !isStill else { return }
            let initial = await InstallNeed.now()
            guard !Task.isCancelled else { return }
            if InstalledCopy.shouldHandOver(initial, isOpen: InstalledCopy.isOpen) { return close() }
            need = initial
            // An agent may install it meanwhile, from the line on this screen. Then the installed one opens and this copy goes. When this is the installed one, no other opens and it goes on by itself.
            while need == .install || need == .repair || need == .same, !isWaiting, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(400)); guard run == nil, !Task.isCancelled else { continue }
                if InstalledCopy.shouldHandOver(need, isOpen: InstalledCopy.isOpen) { return close() }
                if need == .same { continue }
                if await InstalledCopy.isPutRight(InstallNeed.atLaunch(), answers: answers, isHeld: HelperApproval.isNeeded), run == nil { return close() }
            }
        }
    }
    private var hello: SetupFilmFacts { var f = SetupFilmFacts(.hello); f.isInstalling = isRunning; return f }
    private enum Shown: Hashable { case hello, agent, installs, waits }
    private var shown: Shown { isWaiting ? .waits : run != nil ? .installs : asksAgent ? .agent : .hello }
    @ViewBuilder private func page(_ bad: Failure?) -> some View {
        switch shown {
        case .hello:
            SetupPage(SettingsWords.app, line) { } foot: {
                if offers { FootButton(SetupSay.agent) { turn { asksAgent = true } } }
                FootButton(button, isMain: true, isBusy: need == nil) { if offers { Task { await install() } } else { openInstalled() } }
            }
        case .agent:
            SetupPage(SettingsWords.pasteHere, SetupSay.agentHow, small: true) { SetupPaste(SettingsWords.agentInstall(isStill ? "/Volumes/Mac Agent Helper/Mac Agent Helper.app" : Bundle.main.bundlePath)); SetupNote(SettingsWords.waitingAgent, isBusy: true) }
                foot: { FootButton(SettingsWords.back, key: .init("[")) { turn { asksAgent = false } } }
        case .installs:
            SetupPage(SettingsWords.app, bad == nil ? SetupSay.installing : nil) {
                if let run { InstallRows(run: run, other: false).frame(maxWidth: 230) }
                if let bad { SetupNote(Beside.sentences([bad.message, bad.fix]), level: .critical).help(run?.said ?? "") }
            } foot: {
                if run?.failure?.reason == .loginItems { FootButton(SetupSay.switchOpen) { HelperApproval.open() } }
                if !isRunning, run?.isNotOpen == true { FootButton(SettingsWords.open, isMain: true) { openInstalled() } }
                else if !isRunning, run?.isInstalled != true { FootButton(SettingsWords.tryAgain, isMain: true) { Task { await install() } } }
            }
        case .waits:      // installed: only the person can let the helper start, and then it does so by itself
            SetupPage(SetupSay.switchTitle, SetupSay.switchSentence, small: true) { SwitchPicture(plays: !isStill); SetupNote(SetupSay.switchWaits, isBusy: true) }
                foot: { FootButton(SettingsWords.openApp) { openInstalled() }; FootButton(SetupSay.switchOpen, isMain: true) { HelperApproval.open() } }
        }
    }
    private func turn(_ f: () -> Void) { Motion.run(Motion.turn, f) }
    private var isWaiting: Bool { run?.isWaiting == true }
    private var offers: Bool { switch need { case .install, .update, .repair: true; default: false } }
    private var button: String {
        return switch need { case .update: SettingsWords.update; case .repair: SettingsWords.repair; case .same, .older, .some(.none): SettingsWords.open; default: SetupSay.install }
    }
    private var line: String {
        switch need {
        case .update(let from, let to): SettingsWords.updates(from, to)
        case .older(let v): SettingsWords.newerInstalled(v)
        case .same, .some(.none): SettingsWords.alreadyInstalled
        case .repair: SettingsWords.needsRepair
        default: SetupSay.hello
        }
    }
    /// This copy leaves once the installed one is open.
    private func openInstalled() {
        guard !isStill else { return }
        Task { if await installed.open() { close() } }
    }
    private func install() async {
        guard !isRunning else { return }
        isRunning = true; defer { isRunning = false }
        var p = InstallProgress(); turn { run = p }
        for await u in start() { p.take(u); Motion.run(Motion.move) { run = p } }
        if p.isInstalled, !p.isNotOpen { close() }      // the installer has opened the installed app
    }
}
/// The parts of one installation, waiting ones faint, each with what is known of it.
struct InstallRows: View {
    let run: InstallProgress, other: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(run.rows(other: other), id: \.row) { r, state in
                HStack(spacing: 10) {
                    Group {
                        switch state {
                        case .running: ProgressView().controlSize(.mini)
                        case .done: Image(systemName: Symbols.confirmed).foregroundStyle(.green)
                        case .failed: Image(systemName: "xmark.circle").foregroundStyle(.red)
                        case .waiting: Image(systemName: "circle").foregroundStyle(.tertiary)
                        case .held: Image(systemName: "clock").foregroundStyle(PanelLook.quiet)
                        }
                    }
                    .frame(width: 18, height: 18)
                    Text(state == .held ? SettingsWords.waitsToStart : SettingsWords.installing(r)).foregroundStyle(state == .waiting ? AnyShapeStyle(PanelLook.quiet) : AnyShapeStyle(.primary)); Spacer(minLength: 0)
                }
                .accessibilityElement(children: .ignore).accessibilityLabel(state == .held ? SettingsWords.waitsToStart : SettingsWords.installing(r)).accessibilityValue(SettingsWords.spoken(state))
            }
        }
    }
}
extension AppRoots {
    /// The first window and the set-up after it are one window to a person: as large, in the same place, and the films have room in it. A person can make them as small as `setupLeast`.
    /// What the title bar takes from the height of these windows.
    static let titleBar: CGFloat = 40
    public static let setupSize = CGSize(width: 680, height: 600), welcomeSize = setupSize, setupLeast = CGSize(width: 600, height: 530)
    /// Shown when the app is opened from anywhere but its installed place.
    public static func welcome(_ model: AppModel, close: @escaping () -> Void) -> some View { Welcome(answers: { (try? await model.send("config")) != nil }, close: close) }
}
extension SettingsWords {
    static let whatItIs = say("Settings.whatItIs"), repair = say("Settings.repair"), open = say("Settings.open")
    static let alreadyInstalled = say("Settings.alreadyInstalled"), needsRepair = say("Settings.needsRepair")
    static func updates(_ from: String, _ to: String) -> String { say("Settings.updates", HelperCore.Text.safe(from, max: 20), HelperCore.Text.safe(to, max: 20)) }
    static func newerInstalled(_ v: String) -> String { say("Settings.newerInstalled", HelperCore.Text.safe(v, max: 20)) }
    static func installing(_ r: InstallProgress.Row) -> String {
        switch r { case .connect: say("Settings.installing.connect"); case .copy: say("Settings.installing.copy"); case .place: say("Settings.installing.place"); case .start: say("Settings.installing.start"); case .undo: say("Settings.installing.undo") }
    }
    static func spoken(_ s: InstallProgress.State) -> String { switch s { case .waiting: say("Settings.spoken.waiting"); case .running: say("Settings.spoken.running"); case .done: say("Settings.spoken.done"); case .failed: say("Settings.spoken.failed"); case .held: say("Settings.spoken.held") } }
    static func installOn(_ macs: [PeerSpec]) -> String { say("Settings.installOn", macs.count, quote(macs[0].title, max: 24)) }
}
