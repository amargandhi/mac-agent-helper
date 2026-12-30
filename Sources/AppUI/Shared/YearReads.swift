import Foundation
import HelperCore
import Observation

@concurrent private func decodeYear(_ answer: Answer) async -> UsageYear? {
    guard !Task.isCancelled, let data = answer.data, !Task.isCancelled else { return nil }
    return try? Wire.decode(UsageYear.self, from: data)
}

/// The window and panel can be looking at the same year. Closing either must leave the other's read alone.
@MainActor @Observable final class YearReads {
    typealias Ask = UsageYear.Ask
    struct Reading {
        let answer: UsageYear?
        let at: Date
        let failedAt: Date?
        var failed: Bool { failedAt != nil }
    }
    private struct Flight {
        let task: Task<Void, Never>
        var readers: Set<UUID> = []
    }
    private var kept: [Ask: Reading] = [:]
    @ObservationIgnored private var pending: [Ask: Flight] = [:]
    private(set) var revision = 0
    subscript(_ ask: Ask) -> Reading? { kept[ask] }
    func readers(_ ask: Ask) -> Int { pending[ask]?.readers.count ?? 0 }

    func keep(_ answer: UsageYear?, for ask: Ask, at: Date = .now) {
        if kept[ask] == nil, kept.count >= 8, let oldest = kept.min(by: { $0.value.at < $1.value.at })?.key { kept[oldest] = nil }
        let old = kept[ask]
        if let answer { kept[ask] = Reading(answer: answer, at: at, failedAt: nil) }
        else { kept[ask] = Reading(answer: old?.answer, at: old?.at ?? at, failedAt: at) }
        revision &+= 1
    }

    func needs(_ ask: Ask, after age: TimeInterval, now: Date = .now) -> Bool {
        guard let last = kept[ask] else { return true }
        if ask.year == nil, ask.to == nil, let y = last.answer, !y.calendar.isDate(y.start(of: y.length - 1), inSameDayAs: now) { return true }
        if let failedAt = last.failedAt { return now.timeIntervalSince(failedAt) >= min(age, 60) }
        return now.timeIntervalSince(last.at) >= age
    }

    func load(_ ask: Ask, after age: TimeInterval, model: AppModel) async {
        guard !model.isPreview else { return }
        await load(ask, after: age) {
            guard let answer = try? await model.ask("usage-year", ask.args(), timeout: 12) else { return nil }
            guard let year = await decodeYear(answer) else { return nil }
            // Older helpers can ignore explicit bounds and return a whole year.
            if let from = ask.from, let to = ask.to {
                guard abs(year.from.timeIntervalSince(from)) < 1, abs(year.to.timeIntervalSince(to)) < 1 else { return nil }
            }
            return year
        }
    }

    func load(_ ask: Ask, after age: TimeInterval, read: @escaping @MainActor () async -> UsageYear?) async {
        guard !Task.isCancelled, pending[ask] != nil || needs(ask, after: age) else { return }
        let id = UUID()
        if pending[ask] == nil {
            let task = Task {
                guard !Task.isCancelled else { return }
                let answer = await read()
                guard !Task.isCancelled else { return }
                keep(answer, for: ask)
                pending[ask] = nil
            }
            pending[ask] = Flight(task: task)
        }
        pending[ask]?.readers.insert(id)
        let task = pending[ask]?.task
        await withTaskCancellationHandler {
            await task?.value
        } onCancel: {
            Task { @MainActor in
                guard self.pending[ask]?.readers.remove(id) != nil, self.readers(ask) == 0 else { return }
                self.pending.removeValue(forKey: ask)?.task.cancel()
            }
        }
    }
}
