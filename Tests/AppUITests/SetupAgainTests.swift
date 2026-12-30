import Foundation
import Testing
import HelperCore
@testable import AppUI

/// Set-up once more, from the settings in force, and set-up while an agent is at it.
@Suite(.serialized) @MainActor struct SetupAgainTests {
    private final class Seen: @unchecked Sendable {
        private let l = NSLock(); private var r: [Request] = [], now: SetupReport
        init(_ r: SetupReport) { now = r }
        var report: SetupReport { get { l.withLock { now } } set { l.withLock { now = newValue } } }
        func add(_ x: Request) { l.withLock { r.append(x) } }
        var acts: [JSONValue?] { l.withLock { r.filter { !["config", "setup", "snapshot"].contains($0.verb) }.map { $0.args["action"] ?? .string($0.verb) } } }
        var windows: [JSONValue?] { l.withLock { r.filter { $0.verb == "setup" }.map { $0.args["window"] } } }
    }
    private func bench(_ r: SetupReport) async throws -> (TinyHelper, Seen, SettingsStore) {
        let seen = Seen(r), path = NSTemporaryDirectory() + "again\(UUID().uuidString.prefix(6)).s"; var c = Config(macID: "pro", macTitle: "Pro"); c.setupDone = r.value("setup.done")?.bool == true; c.peers = [SettingsPreview.mini]; let config = c
        let server = try TinyHelper(path) { q in
            seen.add(q)
            return switch q.verb {
            case "config": Answer(req: q.id, data: Wire.value(config))
            case "setup": Answer(req: q.id, data: Wire.value(seen.report))
            case "snapshot": Answer(req: q.id, data: Wire.value(PreviewData.fleet(needs: false, bare: true)))
            default: Answer(req: q.id)
            }
        }
        let s = SettingsStore(model: AppModel(socket: path)); await s.reload(); return (server, seen, s)
    }
    private func memory() throws -> (UserDefaults, String) { let n = "again-\(UUID().uuidString)"; return (try #require(UserDefaults(suiteName: n)), n) }

    @Test func nothingChangedSendsNothing() async throws {
        let (server, seen, s) = try await bench(SettingsPreview.agentChose.report!), (m, name) = try memory(); defer { server.stop(); m.removePersistentDomain(forName: name) }
        let g = SetupGuide(memory: m); g.begin(s); #expect(g.isAgain && g.page == .ask(.macs) && !g.hasChanges)
        for x in g.steps { g.go(.ask(x)) }
        #expect(await g.finish(s)); #expect(seen.acts.isEmpty, "\(seen.acts)")
        // The answers on the screen are the settings in force.
        let r = s.report!; #expect(g.draft.isKeeping(r) && g.draft.hours(r) == r.value("history.every_h")?.double && g.draft.place(r) == r.value("history.place")?.string && g.draft.level(r) == r.access.level)
        g.add("mini.local", s); #expect(g.known.isEmpty)       // a Mac on the list is not installed again
    }
    @Test func onlyWhatWasChangedIsSent() async throws {
        let (server, seen, s) = try await bench(SettingsPreview.agentChose.report!); defer { server.stop() }
        let g = SetupGuide(memory: nil); g.begin(s); g.change(.access, s) { $0.level = "read" }; #expect(await g.finish(s)); #expect(seen.acts == ["set", "done"])
    }
    /// Left half-way, nothing lingers: the next time starts from the settings in force again. A first set-up goes on where it was.
    @Test(arguments: [true, false]) func leavingHalfwayKeepsTheSettings(_ wasDone: Bool) async throws {
        var r = SettingsPreview.agentChose.report!; if !wasDone, let i = r.fields.firstIndex(where: { $0.id == "setup.done" }) { r.fields[i].value = false }
        let (server, seen, s) = try await bench(r), (m, name) = try memory(); defer { server.stop(); m.removePersistentDomain(forName: name) }
        let g = SetupGuide(memory: m); g.begin(s); g.go(.ask(.history)); g.change(.history, s) { $0.everyHours = 24 }; #expect(seen.acts.isEmpty)
        let next = SetupGuide(memory: m); next.begin(s); #expect(next.draft.hours(s.report!) == (wasDone ? s.report!.value("history.every_h")?.double : 24)); #expect((next.page == .ask(.macs)) == wasDone)
        // An older draft is not put over what was finished since.
        m.set(try JSONEncoder().encode(Old(mac: "pro", step: .history, draft: g.draft, lost: [:])), forKey: "setupDraft"); let late = SetupGuide(memory: m); late.begin(s); #expect(late.hasChanges == !wasDone)
    }
    private struct Old: Codable { var mac: String, step: SetupStep?, draft: SetupDraft, lost: [SetupStep: String] }

    @Test func anAgentsChoicesAreNamed() {
        let r = SettingsPreview.agentChose.report!
        #expect(ChosenBy.words(.history, r) == "Claude chose where chats are saved and how often"); #expect(ChosenBy.words(.access, r) == nil)
        for s in SetupStep.allCases { #expect(SetupWindow.fields[s.rawValue]?.isEmpty == false && Set(s.fields).isSubset(of: SetupWindow.fields[s.rawValue]!)) }
    }
    /// The window says which question is open, and shows an agent at work by itself, but never over answers of the person's own.
    @Test func anAgentCanFollowAndBeFollowed() async throws {
        let (server, seen, s) = try await bench(SettingsPreview.first.report!); defer { server.stop() }
        let g = SetupGuide(memory: nil); g.begin(s); g.go(.ask(.history)); await s.shows(g.window)
        let w = try #require(seen.windows.last ?? nil); #expect(w["group"] == "history" && w["page"] == "ask" && w["number"]?.double == g.steps.firstIndex(of: .history).map { Double($0 + 1) })
        g.follow(s); #expect(g.page == .ask(.history)); seen.report.progress = SetupProgress(agent: "claude", run: nil, step: "Looking", startedAt: Date(), at: Date()); await s.loadReport()
        let own = SetupGuide(memory: nil); own.begin(s); own.go(.ask(.history)); own.change(.history, s) { $0.keeps = true }; own.follow(s); #expect(own.page == .ask(.history))
        g.follow(s); #expect(g.page == .agent); g.go(.ask(.macs)); g.follow(s); #expect(g.page == .ask(.macs))       // once: Back stays Back
        await s.shows(nil); #expect(seen.windows.last == .some(.null))
    }
    @Test func waitingForTheSwitchIsNoFailure() {
        let why = InstallFailure(reason: .loginItems, message: "x", fix: "y"), stages: [InstallRun.Update] = [.stage(InstallEvent(stage: .switch, state: .done)), .stage(InstallEvent(stage: .start, state: .failed, failure: why))]
        for p in [InstallProgress(stages), InstallProgress(stages + [.ended(InstallResult(outcome: .waiting, seconds: 1, failure: why))])] { #expect(p.state(of: .start) == .held && p.problem(isRunning: true, mac: "Air") == nil) }
        let bad = InstallProgress([.ended(InstallResult(outcome: .unchanged, seconds: 1, failure: why))]); #expect(!bad.isWaiting && bad.problem(isRunning: false, mac: "Air")?.message == SettingsWords.helperOff)
        #expect(bad.problem(isRunning: false, other: true, mac: "Air")?.fix == SettingsWords.helperOnThere)
    }
    /// The first screen says what was found, with the year only when it is another one.
    @Test func whatWasFoundIsSaid() throws {
        let c = Calendar.current, now = try #require(c.date(from: DateComponents(year: 2026, month: 12, day: 27))), old = try #require(c.date(from: DateComponents(year: 2025, month: 11, day: 28)))
        #expect(!SettingsWords.day(now, now: now).contains("2026") && SettingsWords.day(old, now: now).contains("2025")); #expect(SettingsWords.found(ChatsFound(count: 1, oldest: nil)) == "1 chat")
        #expect(SettingsWords.why(.history).contains("30 days") && SetupStep.allCases == [.macs, .history, .access])
    }
    /// What is pasted leads to the guide, which says the rest.
    @Test func theLinesLeadToTheGuide() {
        #expect(SettingsWords.agentPrompt.contains("MacAgentHelper setup guide")); #expect(SettingsWords.agentInstall("/Volumes/New/Mac Agent Helper.app").contains("\"/Volumes/New/Mac Agent Helper.app/Contents/MacOS/MacAgentHelper\" setup guide"))
    }
}
