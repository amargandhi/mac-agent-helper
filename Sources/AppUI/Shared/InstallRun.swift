import Foundation
import HelperCore

/// The stages of an install, in the order they happen. See "Installing" in docs/CONTRACT.md. The work itself is in the scripts inside the app.
public enum InstallStage: String, Codable, Sendable, CaseIterable {
    case connect, send, check, copy, stop, `switch`, start, open, undo
    public static let thisMac: [InstallStage] = [.check, .copy, .stop, .switch, .start, .open]
    public static let otherMac: [InstallStage] = [.connect, .send, .check, .copy, .stop, .switch, .start]
    /// While it runs.
    public var doing: String { switch self {
        case .connect: say("InstallRun.connect.connecting"); case .send: say("InstallRun.send.sendingTheApp"); case .check: say("InstallRun.check.checkingThisCopy"); case .copy: say("InstallRun.copy.copyingTheApp")
        case .stop: say("InstallRun.stop.stoppingTheEarlierVersion"); case .switch: say("InstallRun.switch.puttingTheAppIn"); case .start: say("InstallRun.start.startingTheHelper")
        case .open: say("InstallRun.open.openingMacAgentHelper"); case .undo: say("InstallRun.undo.puttingTheEarlierVersion")
    } }
}
public struct InstallFailure: Error, Sendable, Equatable {
    public enum Reason: String, Sendable { case newer, signedOut = "signed_out", loginItems = "login_items", oldMacOS = "old_macos", space, inTheWay = "in_the_way", busy, signature, unreachable, noAnswer = "no_answer", other }
    public var reason: Reason, message: String, fix: String
    public init(reason: Reason, message: String, fix: String) { self.reason = reason; self.message = message; self.fix = fix }
}
public struct InstallEvent: Sendable, Equatable {
    public enum State: Sendable { case running, done, failed }
    public var stage: InstallStage, state: State, seconds: Double?, text: String, failure: InstallFailure?
    public init(stage: InstallStage, state: State, seconds: Double? = nil, text: String = "", failure: InstallFailure? = nil) { self.stage = stage; self.state = state; self.seconds = seconds; self.text = text; self.failure = failure }
}
public struct InstallResult: Sendable, Equatable {
    /// `same`: this version was there and answering, so nothing was restarted. `waiting`: installed, and the helper starts once it is allowed in Login Items.
    /// `unchanged`: it failed before anything was touched. `restored`: it failed and this Mac is as it was. `unfinished`: the next run settles it.
    public enum Outcome: String, Sendable { case installed, updated, repaired, same, waiting, unchanged, restored, unfinished; public var worked: Bool { [.installed, .updated, .repaired, .same].contains(self) } }
    public var outcome: Outcome, from: String?, to: String?, seconds: Double, failure: InstallFailure?
    public init(outcome: Outcome, from: String? = nil, to: String? = nil, seconds: Double, failure: InstallFailure? = nil) { self.outcome = outcome; self.from = from; self.to = to; self.seconds = seconds; self.failure = failure }
}

/// What opening this copy of the app should offer.
public enum InstallNeed: Sendable, Equatable {
    case none                                   // this is the installed copy and its login job is there, or this is a test
    case install
    case update(from: String, to: String)
    case older(installed: String)               // a newer version is installed. Replace it only if the person says so
    case same                                   // this very version is installed. Open that one
    case repair                                 // installed, but the login job is missing

    @concurrent public static func now() async -> InstallNeed { atLaunch() }
    /// At once, for the start of the app: a few small files, read before anything else is set up.
    public static func atLaunch() -> InstallNeed {
        guard ProcessInfo.processInfo.environment["AGENTHELPER_HOME"] == nil else { return .none }
        return of(Bundle.main.bundleURL, applications: URL(fileURLWithPath: "/Applications"), home: FileManager.default.homeDirectoryForCurrentUser)
    }
    static func of(_ copy: URL, applications: URL, home: URL) -> InstallNeed {
        guard copy.pathExtension == "app", let mine = LocalInstall.build(copy) else { return .none }
        let places = places(applications, home)
        let job = LocalInstall.hasJob(home: home)
        // Dragged to Applications and opened for the first time, there or still from the disk image: no helper has ever kept anything here, so nothing is broken that could be repaired.
        let isNew = LocalInstall.isNew(home: home)
        if isHere(copy, in: places) { return job ? .none : isNew ? .install : .repair }
        guard let there = installed(in: places)?.build else { return .install }
        if there == mine { return job ? .same : isNew ? .install : .repair }
        return there.compare(mine, options: .numeric) == .orderedDescending ? .older(installed: there) : .update(from: there, to: mine)
    }
    /// A program that is not inside our app, on a Mac where the app is installed. It has nothing to install, so it would open as a second app with the settings of the first.
    public static func isLoose() -> Bool { isLoose(Bundle.main.bundleURL, applications: URL(fileURLWithPath: "/Applications"), home: FileManager.default.homeDirectoryForCurrentUser) }
    static func isLoose(_ copy: URL, applications: URL, home: URL) -> Bool { (copy.pathExtension != "app" || LocalInstall.build(copy) == nil) && installed(in: places(applications, home)) != nil }
    static func isHere(_ copy: URL, in places: [URL]) -> Bool {
        let me = copy.resolvingSymlinksInPath().path
        return places.contains { $0.resolvingSymlinksInPath().path == me }
    }
    /// Use the same bundle identifier, build and search order for the offer and the subsequent Open.
    static func installed(in places: [URL]) -> (url: URL, build: String)? {
        for url in places {
            if let build = LocalInstall.build(url) { return (url, build) }
        }
        return nil
    }
    static func places(_ applications: URL, _ home: URL) -> [URL] { [applications, home.appending(path: "Applications")].flatMap { f in ["Mac Agent Helper.app", "Agent Helper.app"].map { f.appending(path: $0) } } }
}

/// Runs the installer inside this app and tells what happens. Call it only for a person's click. Every run is safe to repeat.
public enum InstallRun {
    public enum Update: Sendable, Equatable { case stage(InstallEvent), ended(InstallResult) }

    public static func thisMac(replaceNewer: Bool = false) -> AsyncStream<Update> {
        run(.deploy, [Bundle.main.bundlePath, "yes", "--json"] + (replaceNewer ? ["--replace-newer"] : []), stages: InstallStage.thisMac)
    }
    /// `name`: an SSH name. `also`: other names of the same Mac, each tried only when the one before it does not answer.
    /// `id`: its hardware ID, when it is known. A name that leads to another Mac counts as no answer.
    public static func other(_ name: String, also: [String] = [], id: String? = nil, open: Bool = false, replaceNewer: Bool = false) -> AsyncStream<Update> {
        run(.send, [Bundle.main.bundlePath, name, open ? "yes" : "no", "--json"] + also.flatMap { ["--also", $0] } + (id.map { ["--id", $0] } ?? []) + (replaceNewer ? ["--replace-newer"] : []), stages: InstallStage.otherMac + (open ? [.open] : []))
    }
    /// The same from a list, for pictures and tests.
    public static func made(up updates: [Update], every pause: Duration = .zero) -> AsyncStream<Update> {
        AsyncStream { c in
            let t = Task { for u in updates { if pause > .zero { try? await Task.sleep(for: pause) }; c.yield(u) }; c.finish() }
            c.onTermination = { _ in t.cancel() }
        }
    }

    private static func run(_ script: LocalInstall.Script, _ arguments: [String], stages: [InstallStage]) -> AsyncStream<Update> { told(LocalInstall.run(script, arguments), stages: stages) }
    /// What an installer says, as stages and one end.
    static func told(_ events: AsyncStream<LocalInstall.Event>, stages: [InstallStage]) -> AsyncStream<Update> {
        AsyncStream { c in
            Task.detached {
                var reader = InstallLines(stages: stages)
                for u in reader.begin() { c.yield(u) }
                for await event in events {
                    switch event {
                    case .line(let line): for u in reader.read(line) { c.yield(u) }
                    case .couldNotStart: reader.lost = say("InstallRun.theInstallerCouldNot")
                    }
                }
                for u in reader.end() { c.yield(u) }
                c.finish()
            }
        }
    }
}

/// The installer reports a stage when it has ended. This adds which one is running now, and an end if the installer went away without one.
struct InstallLines {
    var stages: [InstallStage], lost: String?
    private var ended = false, failure: InstallFailure?, started = Date(), last = -1
    init(stages: [InstallStage]) { self.stages = stages }
    private struct Line: Decodable { var schema: String, stage: String, state: String?, ms: Double?, text: String?, error: String?, fix: String?, reason: String?, result: String?, from: String?, to: String? }

    mutating func begin() -> [InstallRun.Update] { running(0) }
    private func running(_ i: Int) -> [InstallRun.Update] { i < stages.count ? [.stage(.init(stage: stages[i], state: .running, text: stages[i].doing))] : [] }
    mutating func read(_ line: String) -> [InstallRun.Update] {
        guard !ended, let l = try? JSONDecoder().decode(Line.self, from: Data(line.utf8)), l.schema == "agentbar-install/1" else { return [] }
        let failed = l.state != "done"
        let why = failed ? l.error.map { InstallFailure(reason: l.reason.flatMap(InstallFailure.Reason.init) ?? .other, message: $0, fix: l.fix ?? "") } : nil
        if l.stage == "total" {
            ended = true
            return [.ended(.init(outcome: l.result.flatMap(InstallResult.Outcome.init) ?? .unfinished, from: l.from, to: l.to, seconds: (l.ms ?? 0) / 1000, failure: failed ? failure ?? why : nil))]
        }
        guard let stage = InstallStage(rawValue: l.stage) else { return [] }
        if failure == nil { failure = why }
        let now: [InstallRun.Update] = [.stage(.init(stage: stage, state: failed ? .failed : .done, seconds: l.ms.map { $0 / 1000 }, text: l.text ?? "", failure: why))]
        if let i = stages.firstIndex(of: stage) { last = i }
        guard !failed, failure == nil else { return now }       // after a failure only an undo can follow
        return now + running(last + 1)                          // an undo that settled an earlier run changes nothing about what comes next
    }
    mutating func end() -> [InstallRun.Update] {
        guard !ended else { return [] }; ended = true
        let f = failure ?? .init(reason: .other, message: lost ?? say("InstallRun.theInstallerStoppedBefore"), fix: lost == nil ? say("InstallRun.runItAgainIt") : say("InstallRun.copyTheAppAgain"))
        return [.ended(.init(outcome: lost == nil ? .unfinished : .unchanged, seconds: Date().timeIntervalSince(started), failure: f))]
    }
}
