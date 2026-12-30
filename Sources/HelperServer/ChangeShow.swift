import Foundation
import HelperCore

extension Router {
    func showChange(_ args: Args) async throws -> Answer {
        guard args["mac"] == nil, args["on"] == nil else { throw Failure(.usage, ChangeWords.allMacs) }
        func model(_ key: String) throws -> String {
            let name = Text.safe(args[key]?.string ?? "", max: 81)
            guard !name.isEmpty else { throw Failure(.usage, ChangeWords.modelMissing) }
            guard name.utf8.count <= 80 else { throw Failure(.usage, ChangeWords.modelTooLong) }
            return name
        }
        func span(_ key: String) throws -> Double {
            guard let seconds = try? args.span(key, or: 7 * 86400), (86400...2_419_200).contains(seconds) else { throw Failure(.usage, ChangeWords.span) }
            return seconds
        }
        let ask = try ChangeAsk(model: model("model"), beforeModel: args["from_model"] == nil ? nil : model("from_model"), since: span("since"), against: span("against"))
        guard let history = s.history as? any ChangeReading else { throw Failure(.failed, ChangeWords.notAvailable) }
        let report = try await within(12, on: Lanes.work) { [self] in try await ChangeCache.shared.read(self, history, ask) }
        guard let report else { throw Failure(.notFound, ChangeWords.modelUnknown) }
        let partial = !report.before.readWhole || !report.after.readWhole || report.measures.allSatisfy { $0.code == .notEnoughRead }
        return Answer(req: "", outcome: partial ? .partial : .complete, text: Say.change(report), data: Wire.value(report))
    }

    func noteChanges() async {
        guard let history = s.history as? any ChangeReading else { return }
        do {
            try await within(30, on: Lanes.work) { [hub] in
                for n in try await history.noteChanges(now: Date()) {
                    await hub.log("usage", "change_noted model=\(changeValue(n.model)) measure=\(n.measure.rawValue) code=\(n.code.rawValue) ratio=\(changeNumber(n.ratio))")
                }
            }
        } catch { FileHandle.standardError.write(Data((ChangeWords.checkFailed + "\n").utf8)) }
    }
}

private actor ChangeCache {
    static let shared = ChangeCache()
    private struct Stamp: Equatable, Sendable {
        let revision: String, day: Int
        init(_ mark: Router.LookMark, at now: Date) {
            revision = mark.key
            // Comparison windows move at UTC midnight, even without a write.
            day = Int(floor(now.timeIntervalSince1970 / 86400))
        }
    }
    private struct Entry {
        weak var owner: Router?
        let ask: ChangeAsk, stamp: Stamp, until: ContinuousClock.Instant, report: ChangeReport?
    }
    private typealias Checked = (report: ChangeReport?, current: Bool)
    private var recent: [Entry] = []
    private var active: [ObjectIdentifier: (ask: ChangeAsk, stamp: Stamp, task: Task<Checked, Error>)] = [:]

    func read(_ router: Router, _ history: any ChangeReading, _ ask: ChangeAsk) async throws -> ChangeReport? {
        let mark = try await router.lookMark(), now = Date()
        let stamp = Stamp(mark, at: now)
        recent.removeAll { $0.owner == nil || $0.until <= .now || ($0.owner === router && $0.stamp != stamp) }
        if let hit = recent.first(where: { $0.owner === router && $0.ask == ask }) { return hit.report }
        let id = ObjectIdentifier(router)
        if let running = active[id] {
            guard running.ask == ask, running.stamp == stamp else { throw Failure(.limit, ChangeWords.busy, retry: "safe") }
            return try await running.task.value.report
        }
        // All waiters share the final check. Never hand back a report from before a clear.
        let task = Task(executorPreference: Lanes.work) {
            let report = try await history.change(ask, now: now, limit: 4)
            let after = try await router.lookMark()
            guard after.cleared == mark.cleared else {
                throw Failure(.stale, "The records changed during the comparison.", fix: "Ask again for the current figures.", retry: "safe")
            }
            return (report: report, current: Stamp(after, at: Date()) == stamp)
        }
        active[id] = (ask, stamp, task)
        // Keep the slot until the read finishes, even if the caller's deadline passes.
        defer { active[id] = nil }
        let result = try await task.value
        if result.current {
            recent.append(Entry(owner: router, ask: ask, stamp: stamp, until: .now + .seconds(60), report: result.report))
        }
        return result.report
    }
}

private func changeNumber(_ n: Double?) -> String { n.map { String(format: "%.2f", $0) } ?? "unknown" }
private func changeValue(_ s: String) -> String {
    guard !s.contains("@"), !s.contains("/"), !s.contains("\\") else { return "unknown" }
    let value = Text.safe(s)
    guard !value.isEmpty else { return "unknown" }
    return value.contains(where: { $0.isWhitespace || $0 == "=" || $0 == "\"" }) ? Say.quote(value) : value
}

extension Say {
    static func change(_ r: ChangeReport) -> String {
        func t(_ d: Date?) -> String { d.map { $0.formatted(.iso8601) } ?? "unknown" }
        let a = r.after, b = r.before, v = changeNumber
        var lines = ["change model=\(changeValue(a.model)) before_model=\(changeValue(b.model)) from=\(t(a.from)) to=\(t(a.to)) before_from=\(t(b.from)) before_to=\(t(b.to)) chats=\(b.chats)/\(a.chats) requests=\(b.requests)/\(a.requests) read_whole=\(b.readWhole && a.readWhole)"]
        for m in r.measures {
            lines.append("measure=\(m.measure.rawValue) code=\(m.code.rawValue) ratio=\(v(m.ratio)) low=\(v(m.low)) high=\(v(m.high)) seen_from=\(v(m.seenFrom)) same_cases=\(v(m.sameCases)) chats=\(m.chatsBefore)/\(m.chatsAfter) effort=\(changeValue(m.effort))")
        }
        for (label,p) in [("parts",r.parts),("provider_parts",r.providerParts)] {
            lines.append("\(label) total=\(v(p?.total)) requests=\(v(p?.requests)) model=\(v(p?.model)) effort=\(v(p?.effort)) speed=\(v(p?.speed)) mix=\(v(p?.mix)) same_case=\(v(p?.sameCase)) covered=\(v(p?.covered))")
        }
        for c in r.choices {
            lines.append("choice model=\(changeValue(c.model)) effort=\(changeValue(c.effort ?? "unknown")) speed=\(changeValue(c.speed)) steps=\(c.stepsBefore)/\(c.stepsAfter) share=\(v(c.shareBefore))/\(v(c.shareAfter)) weighted=\(v(c.weightedBefore))/\(v(c.weightedAfter))")
        }
        for (name, s) in [("before", b), ("after", a)] {
            lines.append("side=\(name) shortened_per_1000=\(v(s.shortened)) lost_cache_per_1000=\(v(s.lostCache)) first_size=\(v(s.firstSize)) effort_unknown=\(v(s.noEffort))")
        }
        lines.append("day=\(t(r.day))")
        for x in r.beside {
            lines.append("beside kind=\(changeValue(x.kind)) value=\(changeValue(x.value)) day=\(t(x.day)) share=\(v(x.shareBefore))/\(v(x.shareAfter))")
        }
        for n in r.noted {
            lines.append("noted at=\(t(n.at)) measure=\(n.measure.rawValue) code=\(n.code.rawValue) ratio=\(v(n.ratio))")
        }
        lines.append("limit_weight=not_measured_here")
        return lines.joined(separator: "\n")
    }
}
