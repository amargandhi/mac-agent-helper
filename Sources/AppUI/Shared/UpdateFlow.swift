import Foundation
import HelperCore
import Observation

/// The person's way to a new version: one quiet line in the menu and in Settings, and what a click on it does. The helper finds and checks the version;
/// Sparkle, behind `door`, puts it in place. Without Sparkle in the app our own installer does it, as for `MacAgentHelper update`.
@MainActor @Observable public final class UpdateFlow {
    public static let one = UpdateFlow()
    public enum DoorSaid: Sendable { case mayItGoIn, goesIn, ended }
    /// Set by the app. It loads Sparkle, which is why nothing of it is in memory before a click. false: there is none.
    @ObservationIgnored public var door: ((_ build: String, _ signature: String, _ said: @escaping @MainActor (DoorSaid) -> Void) -> Bool)?
    @ObservationIgnored public var goIn: (() -> Void)?
    /// `checking`: only looks for a newer one, so no line may say that something is being updated.
    enum Phase: Equatable { case idle, checking, working, waiting(UpdateReason?) }
    private(set) var phase = Phase.idle
    private(set) var trouble: UpdateReason?
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var saidGo = false
    @ObservationIgnored private var chosen: [String: JSONValue] = [:]
    init() {}

    // MARK: What the line says
    enum Act: Equatable { case none, update, allow(String), others }
    struct Line: Equatable { var text: String, act: Act }
    /// Nothing at all without an address for new versions, and nothing while there is nothing to do.
    static func line(_ me: MacSnapshot?, others: [MacSnapshot], phase: Phase, now: Date = Date()) -> Line? {
        guard let g = me?.update, g.hasSource else { return nil }
        func waits(_ r: UpdateReason?) -> Line { Line(text: PanelWords.join([say("Update.waiting"), wait(r)]), act: .none) }
        switch phase { case .working: return Line(text: say("Update.working"), act: .none); case .waiting(let r): return waits(r); case .idle, .checking: break }
        if let j = g.job, !j.isOver {
            if j.waitsForOwner { return Line(text: say("Update.asked", Text.safe(j.version, max: 16)), act: .allow(j.id)) }
            if let r = j.macs.first(where: { $0.result == .waiting && wait($0.reason) != nil })?.reason { return waits(r) }
            return Line(text: say("Update.working"), act: .none)
        }
        if let m = g.job?.macs.first(where: { $0.id == me?.id }), m.result == .putBack, m.to == g.newest?.build { return Line(text: say("Update.back"), act: .none) }
        if g.isBehind, let v = g.newest?.version { return Line(text: say("Update.available", Text.safe(v, max: 16)), act: .update) }
        let n = others.count { $0.state == .live && ($0.update.map { UpdateBuild.isNewer(g.build, than: $0.build) } ?? true) }
        return n == 0 ? nil : Line(text: say("Update.others", n), act: .others)
    }
    private static func wait(_ r: UpdateReason?) -> String? { switch r {
        case .saving, .busy: say("Update.wait.saving"); case .syncing: say("Update.wait.syncing"); case .moving: say("Update.wait.moving"); case .carrying: say("Update.wait.carrying"); case .hold: say("Update.wait.hold"); default: nil
    } }
    /// What went wrong, in one sentence.
    static func problem(_ r: UpdateReason?) -> String? { switch r {
        case nil: nil
        case .offline, .cutOff: say("Update.bad.offline"); case .signature, .team, .notChecked: say("Update.bad.signature"); case .space: say("Update.bad.space"); case .feed: say("Update.bad.unread"); default: say("Update.bad.other")
    } }
    func line(_ m: AppModel) -> Line? { let f = m.fleet; return Self.line(m.me, others: (f?.macs ?? []).filter { $0.id != f?.me }, phase: phase) }
    /// Also what the helper found out by itself, for example an agent's request that was allowed and then refused.
    func problem(_ m: AppModel) -> String? { Self.problem(trouble ?? m.me?.update.flatMap { g in g.job?.macs.first { $0.id == m.me?.id && $0.result == .refused && $0.to == g.newest?.build }?.reason }) }

    // MARK: A click
    func click(_ m: AppModel) {
        guard phase == .idle, let act = line(m)?.act, act != .none else { return }; trouble = nil
        switch act {
        case .none: break
        case .allow(let id): send(m, ["action": "install", "ask": .string(id)])
        case .others: send(m, ["action": "install", "on": "all"])
        case .update: phase = .working; Task { await update(m) }
        }
    }
    func check(_ m: AppModel) { guard phase == .idle else { return }; trouble = nil; phase = .checking; Task { do { _ = try await m.send("update", ["action": "check"]) } catch { trouble = Self.reason(error) }; phase = .idle } }
    /// For the app's own menu. false: this copy has no address for new versions, and then the menu says nothing of them.
    public static func canCheck(_ m: AppModel) -> Bool { m.me?.update?.hasSource == true }
    /// General shows what is found, and the button for it.
    public func look(_ m: AppModel) { if (line(m)?.act ?? Act.none) == Act.none { check(m) } }
    private func send(_ m: AppModel, _ args: [String: JSONValue]) { phase = .working; Task { do { _ = try await m.send("update", args) } catch { trouble = Self.reason(error) }; phase = .idle } }
    private static func reason(_ e: Error) -> UpdateReason { (e as? Failure).flatMap { f in f.fix.flatMap(UpdateReason.init(rawValue:)) ?? (f.code == .peerDown ? .offline : nil) } ?? .other }

    private func update(_ m: AppModel) async {
        guard let door, m.me != nil else { return send(m, ["action": "install"]) }
        do {
            var ready: Answer?
            // A long download outlives one request. The helper goes on with it, and the next request finds it done.
            for _ in 0..<30 where ready == nil { do { ready = try await m.send("update", ["action": "ready"]) } catch let e as Failure where e.code == .unconfirmed { try await Task.sleep(for: .seconds(1)) } }
            guard let d = ready?.data, let build = d["build"]?.string, let signature = d["signature"]?.string else { throw Failure(.failed, "") }
            saidGo = false; chosen = ["build": .string(build), "signature": .string(signature)]
            guard door(build, signature, { [weak self] in self?.heard($0, m) }) else { return send(m, ["action": "install"]) }
        } catch { trouble = Self.reason(error); phase = .idle }
    }
    private func heard(_ s: DoorSaid, _ m: AppModel) {
        switch s {
        case .goesIn: phase = .working
        case .mayItGoIn:
            asking = Task {
                while !Task.isCancelled {
                    do { _ = try await m.send("update", ["action": "begun"].merging(chosen) { a, _ in a }); saidGo = true; guard !Task.isCancelled else { return await undo(m) }; phase = .working; goIn?(); return }
                    catch let e as Failure where e.code == .notMet && e.retry == "safe" { phase = .waiting(Self.reason(e)) }
                    catch { trouble = Self.reason(error); phase = .idle; return }
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        case .ended: asking?.cancel(); asking = nil; phase = .idle; if saidGo { Task { await undo(m) } }
        }
    }
    private func undo(_ m: AppModel) async { saidGo = false; _ = try? await m.send("update", ["action": "begun", "undo": true]) }
}

/// After Sparkle has put a new app in place, the helper that runs is still the old one. Our installer replaces it, proves that the new one answers, and puts the
/// app of before back when it does not. The app starts that once, when it opens.
public enum UpdateFinish {
    enum Need: Equatable { case none, stale, finish(was: Bool) }
    /// `was`: the build of the copy that was kept. `helper`: of the helper that answers, when one does.
    static func need(mine: String, was: String?, helper: String?) -> Need {
        if let was { return UpdateBuild.isNewer(mine, than: was) ? .finish(was: true) : .stale }
        return helper.map { UpdateBuild.isNewer(mine, than: $0) } == true ? .finish(was: false) : .none
    }
    @MainActor public static func look(_ m: AppModel) async {
        guard ProcessInfo.processInfo.environment["AGENTHELPER_HOME"] == nil, InstallNeed.atLaunch() == .none, let info = Bundle.main.infoDictionary, UpdateSource(info) != nil, let mine = info["CFBundleVersion"] as? String else { return }
        let app = Bundle.main.bundleURL, local = LocalUpdate(), was = local.was
        // The helper has a moment to answer. With a kept copy there is nothing to wait for.
        if was == nil { for _ in 0..<20 where m.me?.update == nil { try? await Task.sleep(for: .seconds(1)) } }
        let need = need(mine: mine, was: was, helper: m.me?.update?.build); if need == .stale { local.forget() }
        guard case .finish(let withWas) = need else { return }
        for _ in 0..<60 {      // busy: once a minute for an hour. The next start of the app looks again
            guard let end = await local.run(app, withWas: withWas) else { return }
            guard end.reason == .busy || end.result == .unfinished else { return }; try? await Task.sleep(for: .seconds(60))
        }
    }
}
