import AppKit
import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Under a question an agent has answered, until the person changes the answer.
struct ChosenNote: View {
    let step: SetupStep, report: SetupReport, isChanged: Bool
    var body: some View {
        if !isChanged, let t = ChosenBy.words(step, report) { Label { Text(t) } icon: { Image(symbol: Part.agents.name) }.font(PanelLook.note).foregroundStyle(PanelLook.quiet).padding(.leading, SettingsLook.pad) }
    }
}
enum ChosenBy {
    /// Only what an agent chose is named. A choice of the person's own needs no mark.
    static func words(_ s: SetupStep, _ r: SetupReport) -> String? {
        let all = SetupWindow.fields[s.rawValue]!.compactMap(r.field), agents = all.filter { $0.by == .agent }
        guard let who = agents.max(by: { $0.at ?? .distantPast < $1.at ?? .distantPast })?.byName else { return nil }
        // When a person made the rest of the choice, only the part that is the agent's is named.
        let others = all.contains { $0.by == .person }
        return others ? SettingsWords.chose(SettingsWords.agent(who), agents.map { SettingsWords.part($0.id) ?? $0.title }) : SettingsWords.chosen(SettingsWords.agent(who))
    }
}
/// What a question comes to now, in a few words, from the report.
@MainActor enum StepNow {
    static func words(_ step: SetupStep, _ store: SettingsStore) -> String {
        func words(_ id: String) -> String? { store.field(id).flatMap { f in f.value.flatMap { FieldWords.value($0, f) } } }
        switch step {
        case .macs:
            let macs = store.field("macs.others")?.value.map { $0.items.compactMap { $0["title"]?.string ?? $0["id"]?.string } } ?? store.peers.map(\.title)
            return macs.isEmpty ? SettingsWords.onlyThisMac : SettingsWords.list(macs.map { SettingsWords.mac($0, max: 24) })
        case .history: return store.field("history.on")?.value?.bool == true ? words("history.place") ?? SettingsWords.chooseCopies : SettingsWords.noExtraCopies
        case .access: return store.report?.access.levels.first { $0.id == store.report?.access.level }?.title ?? SettingsWords.unknown
        }
    }
}
extension SetupGuide {
    /// What an agent is told is on the screen, so it can answer the question a person is looking at.
    var window: SetupWindow {
        switch page {
        case .ask(let s): SetupWindow(.ask, group: s.rawValue, number: steps.firstIndex(of: s).map { $0 + 1 }, count: steps.count)
        case .side(let s): SetupWindow(.ask, group: s.step.rawValue, number: steps.firstIndex(of: s.step).map { $0 + 1 }, count: steps.count)
        case .last: SetupWindow(.ask, group: SetupStep.access.rawValue, number: steps.count, count: steps.count)
        case .agent, .far: SetupWindow(.agent)
        case .done: SetupWindow(.done)
        }
    }
}
/// Welcome may get both a click and permission from Login Items while the installer is opening the app.
@MainActor final class InstalledCopy {
    private static let places = InstallNeed.places(URL(fileURLWithPath: "/Applications"), FileManager.default.homeDirectoryForCurrentUser)
    nonisolated private static let identifier = "com.agenthelper.app"
    private var opening = false

    struct Running {
        let url: URL?, id: String?
        let activate: @MainActor () -> Bool

        func matches(_ app: URL) -> Bool {
            id == InstalledCopy.identifier && url?.resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path
        }
    }

    private static func menu(_ app: NSRunningApplication) -> Running? {
        guard !app.isTerminated else { return nil }
        return Running(url: app.bundleURL, id: app.bundleIdentifier) {
            NSApp.yieldActivation(to: app)
            return app.activate(from: .current)
        }
    }

    private static var running: [Running] { NSRunningApplication.runningApplications(withBundleIdentifier: identifier).compactMap(menu) }

    /// Leave in-place setup to isPutRight, even if there is another recognised path.
    static var isOpen: Bool {
        guard !InstallNeed.isHere(Bundle.main.bundleURL, in: places), let app = InstallNeed.installed(in: places)?.url else { return false }
        return running.contains { $0.matches(app) }
    }

    static func shouldHandOver(_ need: InstallNeed?, isOpen: @autoclosure () -> Bool) -> Bool {
        (need == .same || need == .install) && isOpen()
    }

    func open() async -> Bool {
        await open(current: Bundle.main.bundleURL, places: Self.places, running: Self.running) { url, configuration in
            guard let app = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration) else { return nil }
            return Self.menu(app)
        }
    }

    /// True closes Welcome. AppDelegate continues in place after repair, or quits the separate copy.
    func open(current: URL, places: [URL], running: [Running], launch: (URL, NSWorkspace.OpenConfiguration) async -> Running?) async -> Bool {
        guard !opening else { return false }
        if InstallNeed.isHere(current, in: places) { opening = true; return true }
        guard let app = InstallNeed.installed(in: places)?.url else { return false }
        opening = true
        if let menu = running.first(where: { $0.matches(app) }) {
            // A menu app may decline focus even though the handover has succeeded.
            _ = menu.activate()
            return true
        } else {
            // Reuse even a copy that started since the check. Never substitute this download or another build.
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.createsNewApplicationInstance = false
            configuration.allowsRunningApplicationSubstitution = false
            if let opened = await launch(app, configuration), opened.matches(app) { return true }
        }
        opening = false      // Keep Welcome open for another try.
        return false
    }

    static func waitUntilAllowed(isHeld: () async -> Bool, pause: () async -> Void = { try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(400)) }) async -> Bool {
        while !Task.isCancelled {
            await pause()
            if !Task.isCancelled, await !isHeld() { return !Task.isCancelled }
        }
        return false
    }

    /// This copy is the installed one, and somebody else has finished installing it: its helper replies, or only the person's switch is missing. The login job alone is not enough, because it is there before the helper has started.
    static func isPutRight(_ need: InstallNeed, answers: @MainActor () async -> Bool, isHeld: @MainActor () async -> Bool) async -> Bool {
        guard need == .none else { return false }
        if await answers() { return true }
        return await isHeld()
    }
}
extension SettingsWords {
    static let setUpFirst = say("Settings.setUpFirst"), resumeDetail = say("Settings.resumeDetail")
    static let setUpAgainStart = say("Settings.setUpAgainStart")
    static let agentReverses = say("Settings.agentReverses")
    static let agentInstalls = say("Settings.agentInstalls")
    static let appStays = say("Settings.appStays")
    static func chosen(_ who: String) -> String { say("Settings.chosen.chosenBy", who) }
    static func chose(_ who: String, _ what: [String]) -> String { say("Settings.chose", who, list(what)) }
    /// A part of a question, as it reads after “Claude chose”.
    static func part(_ id: String) -> String? { ["history.on": say("Settings.part"), "history.place": say("Settings.part.whereChatsAreSaved"), "history.every_h": say("Settings.part.howOften")][id] }
    static let oneSwitchLeft = say("Settings.oneSwitchLeft"), turnHelperOn = say("Settings.turnHelperOn"), waitsToStart = say("Settings.waitsToStart"), openApp = say("Settings.openApp")
    static let helperOff = say("Settings.helperOff"), helperOnFirst = say("Settings.helperOnFirst"), helperOnThere = say("Settings.helperOnThere")
}
