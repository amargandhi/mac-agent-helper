import Accessibility
import Foundation
import HelperCore

/// What the panel can ask the app itself to do.
@MainActor public struct PanelLinks {
    public var openDashboard: () -> Void, openSettings: (String) -> Void, quit: () -> Void, close: () -> Void
    public init(openDashboard: @escaping () -> Void, openSettings: @escaping (String) -> Void, quit: @escaping () -> Void, close: @escaping () -> Void) { self.openDashboard = openDashboard; self.openSettings = openSettings; self.quit = quit; self.close = close }
    public static let none = PanelLinks(openDashboard: {}, openSettings: { _ in }, quit: {}, close: {})
}

/// Runs one request at a time per row, and keeps its error beside that row until the next try.
@MainActor @Observable final class PanelActions {
    private(set) var busy: Set<String> = []
    private(set) var problem: [String: String] = [:]
    /// What starting the helper is up to, on its own button.
    private(set) var stage: String?
    private let model: AppModel
    init(model: AppModel) { self.model = model }

    /// Changes whose results never came back, by exactly what was asked for. Asking for the same again looks up what became of it, however long ago
    /// that was. Anything else, such as ending a timer, is a change of its own and goes ahead. It is only made again after a look that found nothing.
    @ObservationIgnored private var unsure: [String: (id: String, at: Date)] = [:]
    /// Meant for this Mac unless another is named. Said out loud, because the helper would otherwise look for the same id on other Macs.
    private static let here: Set = ["awake-set", "clear-need", "snooze-need", "undo-need", "release"]

    func run(_ row: String, _ verb: String, _ args: [String: JSONValue] = [:], then done: @escaping @MainActor () -> Void = {}, made: @escaping @MainActor (_ request: String, _ a: Answer?) -> Void = { _, _ in }) {
        send(row, verb, args, then: done, made: made, failed: {})
    }
    /// The same for something already shown as done, which has to go back when it was not.
    func attempt(_ row: String, _ verb: String, _ args: [String: JSONValue], then done: @escaping @MainActor () -> Void, failed: @escaping @MainActor () -> Void) { send(row, verb, args, then: done, made: { _, _ in }, failed: failed) }
    private func send(_ row: String, _ verb: String, _ args: [String: JSONValue], then done: @escaping @MainActor () -> Void, made: @escaping @MainActor (_ request: String, _ a: Answer?) -> Void, failed: @escaping @MainActor () -> Void) {
        var args = args; if args["on"] == nil, Self.here.contains(verb), let me = model.me?.id { args["on"] = .string(me) }
        // An id and nothing else: the helper would look for a gone Mac by name, and might find another.
        if let on = args["on"]?.string, on != "all" { args["on_exact"] = true }
        let what = row + " " + verb + " " + args.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ")
        perform(row, failed: failed) { [self, model, args] in
            if let u = unsure[what] { try await settle(what, u); made(u.id, nil); return done() }
            if let on = args["on"]?.string, on != "all", model.fleet?.macs.contains(where: { $0.id == on }) == false { throw Failure(.notFound, PanelWords.macGone) }
            let r = model.request(verb, args), a: Answer
            do { a = try await model.reply(to: r, timeout: AppModel.patience(verb)) } catch let f as Failure where f.retry == "look_up_first" { unsure[what] = (r.id, Date()); await model.refreshAfterChange(); throw Failure(.unconfirmed, PanelWords.notConfirmed) }
            let lost = isLost(a); if lost { unsure[what] = (r.id, Date()) } else if a.error == nil, a.outcome != .notDone { unsure = unsure.filter { !$0.key.hasPrefix(row + " ") } }   // a newer change here, so the old one no longer matters
            await model.refreshAfterChange()
            if let words = farTrouble(a) { throw Failure(.failed, lost ? words + "\n" + PanelWords.notConfirmed : words) }
            if lost { throw Failure(.unconfirmed, PanelWords.notConfirmed) }
            if let e = a.error { throw e }
            if a.outcome == .notDone { throw Failure(.failed, a.text.isEmpty ? PanelWords.notDone : Text.safe(a.text, max: 300)) }
            made(r.id, a); done()   // only for a change that was made
        }
    }
    private func settle(_ what: String, _ u: (id: String, at: Date)) async throws {
        let a = try await model.reply(to: model.request("show", ["topic": "request", "id": .string(u.id)]), timeout: 20)
        await model.refreshAfterChange()
        // No record, or no result after ten minutes, does not say that it failed. The next click does it again, and the owner has been told so.
        if a.error?.code == .notFound { unsure[what] = nil; throw Failure(.unconfirmed, PanelWords.noRecord) }
        if isLost(a) || a.error?.code == .unconfirmed {
            let gone = u.at.timeIntervalSinceNow < -600; if gone { unsure[what] = nil }
            throw Failure(.unconfirmed, [farTrouble(a), gone ? PanelWords.noRecord : PanelWords.notConfirmed].compactMap { $0 }.joined(separator: "\n"))
        }
        if let e = a.error, e.code == .appDown { throw e }
        unsure[what] = nil
        if let words = farTrouble(a) { throw Failure(.failed, words) }
        if a.outcome == .notDone || a.error != nil { throw Failure(.failed, PanelWords.notDone) }
    }
    /// The result of the change, or of its part on one of the Macs, never came back.
    private func isLost(_ a: Answer) -> Bool {
        if a.outcome == .unconfirmed { return true }
        guard case .array(let all)? = a.data?["macs"] else { return false }; return all.contains { $0["outcome"]?.string == Outcome.unconfirmed.rawValue }
    }
    /// When every Mac was asked: only the ones that did not do it, each by name.
    private func farTrouble(_ a: Answer) -> String? {
        guard case .array(let all)? = a.data?["macs"] else { return nil }
        let bad = all.compactMap { r -> String? in
            guard let id = r["id"]?.string, let o = r["outcome"]?.string.flatMap(Outcome.init), o != .complete else { return nil }
            return PanelWords.partly(Text.safe(model.fleet?.macs.first { $0.id == id }?.title ?? id, max: 30), o != .unconfirmed, r["error"]?["message"]?.string.flatMap { $0.isEmpty ? nil : Text.safe($0, max: 120) })
        }
        return bad.isEmpty ? nil : bad.joined(separator: "\n")
    }
    // MARK: Requests
    /// The last request cleared or snoozed here, and the way back.
    struct Undo: Equatable { var words: String, request: String?, mac: String? }
    private(set) var undo: Undo?
    func clear(_ i: PanelPicture.Item, then done: @escaping @MainActor () -> Void = {}) { settle(i, "clear-need", then: done) }
    func snooze(_ i: PanelPicture.Item, then done: @escaping @MainActor () -> Void = {}) { settle(i, "snooze-need", ["minutes": 60], then: done) }
    /// Only as it was read: a run can ask something else under the same id.
    private func settle(_ i: PanelPicture.Item, _ verb: String, _ more: [String: JSONValue] = [:], then done: @escaping @MainActor () -> Void) {
        clear("undo")
        run(i.row, verb, ["id": .string(i.id), "text": .string(i.asked)].merging(more) { $1 }.merging(i.mac.map { ["on": .string($0)] } ?? [:]) { $1 }, then: done) { [self] request, a in
            let until = a?.data?["snoozedUntil"].flatMap { try? Wire.decode(Date.self, from: $0) }, wasGone = a?.data?["already"]?.bool == true
            let words = verb == "clear-need" ? (wasGone ? PanelWords.clearedBefore : PanelWords.cleared) : until.map { PanelWords.snoozedUntil(PanelWords.when($0, now: Date())) } ?? PanelWords.snoozed
            undo = .init(words: words, request: wasGone ? nil : request, mac: i.mac); AccessibilityNotification.Announcement(words).post()
        }
    }
    func undoLast() {
        guard let u = undo, let id = u.request else { return }
        run("undo", "undo-need", ["id": .string(id)].merging(u.mac.map { ["on": .string($0)] } ?? [:]) { $1 }) { [self] in if undo == u { undo = nil } }
    }
    func forgetUndo() { if undo != nil { undo = nil }; clear("undo") }
    func showPreview(undo u: Undo) { undo = u }
    func showPreview(stage s: String?, problem p: String? = nil) { problem["helper"] = p; stage = s }

    func startHelper() {
        perform("helper") { [self, model] in
            await model.checkApproval(); if model.needsApproval { return }   // macOS would refuse, and the button now opens Login Items instead
            stage = PanelWords.helperStarting; defer { stage = nil }
            switch await LocalInstall.startHelper() {
            case .missing: try await Self.putBack(InstallRun.thisMac()); return await model.refresh()     // This very app puts the job back.
            case .refused(let err): throw Failure(.failed, PanelWords.helperNoStart, fix: err.isEmpty ? nil : PanelWords.quote(Text.safe(err)))
            case .asked: break
            }
            stage = PanelWords.helperWaiting
            for _ in 0..<10 { await model.refresh(); if model.connection == .live { return }; try await Task.sleep(for: .milliseconds(500)) }
            throw Failure(.unconfirmed, PanelWords.helperNoStart, fix: StartWait.why())
        }
    }
    /// The installer in this app checks the app, its login job and its link, and starts the helper. It replaces nothing.
    static func putBack(_ run: AsyncStream<InstallRun.Update>) async throws {
        var end: InstallResult?; for await u in run { if case .ended(let r) = u { end = r } }
        guard let end, end.outcome.worked else { throw Failure(.failed, end?.failure.map { Text.safe($0.message, max: 200) } ?? PanelWords.helperMissing, fix: end?.failure.map { Text.safe($0.fix, max: 200) } ?? PanelWords.reinstall) }
    }
    /// Something the app itself could not do, said beside what was clicked.
    func say(_ words: String, beside row: String) {
        problem[row] = words
        AccessibilityNotification.Announcement(words).post()   // the words are beside the button, where VoiceOver is not looking
    }
    func clear(_ row: String) { if problem[row] != nil { problem[row] = nil } }
    private func perform(_ row: String, failed: @escaping @MainActor () -> Void = {}, _ work: @escaping () async throws -> Void) {
        guard !busy.contains(row) else { return }
        busy.insert(row); problem[row] = nil
        Task { do { try await work() } catch { failed(); say(AppModel.words(error), beside: row) }; busy.remove(row) }
    }
}
