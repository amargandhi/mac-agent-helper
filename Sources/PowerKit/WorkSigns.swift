import Foundation
import HelperCore

/// A missing sign starts to count down only when somebody actually looked.
struct WorkSigns: Sendable {
    static let blind: TimeInterval = 1800, screen: TimeInterval = 300      // the screen goes sooner than the Mac: nobody needs it for the next turn
    private struct Sign: Sendable {
        var seen: Date, work: [AwakeWork]
        // Two jobs from the same tool need separate grace periods. A child changing its name is still the same job.
        var busyAt: [Date: Date] = [:]
        init(seen: Date, work: [AwakeWork], previous: Sign? = nil) {
            self.seen = seen
            self.work = work
            for w in work {
                if w.busy { busyAt[w.since] = seen }
                else if busyAt[w.since] == nil { busyAt[w.since] = previous?.busyAt[w.since] }
            }
        }
        func moved(_ s: TimeInterval, _ w: [AwakeWork]) -> Sign {
            var copy = self
            copy.seen += s
            copy.work = w
            copy.busyAt = [:]
            for (old, new) in zip(work, w) {
                if let at = busyAt[old.since] { copy.busyAt[new.since] = at + s }
            }
            return copy
        }
    }
    private var signs: [String: Sign] = [:], readAt: Date?, completeAt: Date?, shown: Date?     // shown: the last look at which something for the screen was going on
    private(set) var agentsReadAt: Date?, work: [AwakeWork] = []
    var settings = AwakeSettings()

    private static func key(_ w: AwakeWork) -> String {
        if w.kind == .agent { return w.tool ?? "agents" }
        return w.kind.rawValue + (w.tool.map { "/" + $0 } ?? "")
    }
    mutating func feed(_ working: Set<String>, at: Date, work other: [AwakeWork], complete: Bool) {
        if let readAt, at <= readAt { return }
        let all = working.sorted().map { AwakeWork(kind: .agent, tool: $0, since: at) } + other
        work = all.map { w in
            guard w.kind == .answer || w.kind == .agent else { return w }
            let old = signs[Self.key(w)]
            var w = w
            if let old, old.seen >= (completeAt ?? old.seen), let first = old.work.first { w.since = first.since }
            else { w.since = at }
            return w
        }
        readAt = at
        if complete { completeAt = at; agentsReadAt = at }
        for (key, list) in Dictionary(grouping: work, by: Self.key) { signs[key] = Sign(seen: at, work: list, previous: signs[key]) }
        // A server that an agent left running keeps the Mac awake for a while, but not its screen.
        if work.contains(where: { $0.kind == .agent || $0.busy && counts($0.kind) }) { shown = at }
        // Nothing can count for more than two hours after it ended.
        signs = signs.filter { _, sign in at.timeIntervalSince(sign.seen) < 7200 }
    }
    private func counts(_ k: AwakeWork.Kind) -> Bool {
        switch k { case .agent: true; case .answer: false; case .command: settings.commands; case .remote: settings.remote; case .build: settings.builds }
    }
    /// Until when the screen stays on for agents. Like the rest, it counts to the last look and not to now.
    func screen(_ now: Date) -> Date? {
        guard let shown, let readAt, shown <= now, now < readAt + Self.blind, readAt < shown + Self.screen else { return nil }
        let end = shown + Self.screen; return end > now ? end : readAt + Self.blind      // past its end only while no look has come
    }
    func report(at now: Date) -> [AwakeWork]? {
        guard let readAt, (0..<Self.blind).contains(now.timeIntervalSince(readAt)) else { return nil }
        return work.isEmpty && agentsReadAt != readAt ? nil : work
    }
    mutating func seed(_ list: [AwakeWork], at: Date) {
        guard completeAt == nil else { return }
        // The first look after a start may have come before the saved list and not have read everything. What it did not see counts as it was saved.
        for (key, group) in Dictionary(grouping: list, by: Self.key) where signs[key] == nil { signs[key] = Sign(seen: at, work: group) }
        guard readAt == nil else { return }
        readAt = at; completeAt = at; work = list; if list.contains(where: { $0.kind == .agent || $0.busy }) { shown = at }
    }
    /// Time asleep is no evidence that work ended. Do not turn an old scan into a new one.
    mutating func woke(at: Date, slept: Date? = nil) {
        guard let readAt, readAt < at else { return }
        if let slept {
            guard slept >= readAt else { return }
            // A job that had already stopped counting must not come back with the Mac.
            signs = signs.filter { _, sign in
                let agent = sign.work.first?.kind == .agent || sign.work.first?.kind == .answer
                let checked = agent ? max(completeAt ?? sign.seen, sign.seen) : readAt
                return slept < checked + Self.blind
            }
            if signs.isEmpty { work = [] }
        }
        let gap = at.timeIntervalSince(readAt)
        signs = signs.mapValues { $0.moved(gap, $0.work) }
        shown = shown.map { $0 + gap }; self.readAt = at; completeAt = completeAt.map { $0 + gap }; agentsReadAt = nil
    }
    mutating func clockMoved(_ now: Date, by: TimeInterval = 0) {
        guard let readAt, by != 0 || readAt > now else { return }
        let shift = min(by, now.timeIntervalSince(readAt))
        func moved(_ w: AwakeWork) -> AwakeWork { var w = w; w.since += shift; return w }
        signs = signs.mapValues { $0.moved(shift, $0.work.map(moved)) }
        work = work.map(moved); self.readAt = readAt + shift; shown = shown.map { $0 + shift }
        completeAt = completeAt.map { $0 + shift }; agentsReadAt = agentsReadAt.map { $0 + shift }
    }

    struct Count {
        var live: [AwakeWork] = [], recent: [AwakeWork] = [], due: [Date] = [], end: Date?
        var all: [AwakeWork] { live + recent }
        var tools: [String] { Set(all.filter { $0.kind == .agent || $0.kind == .command }.compactMap(\.tool)).sorted() }
        var quiet: Bool { !live.isEmpty && live.allSatisfy { !$0.busy && [.command, .remote, .build].contains($0.kind) } }
        func reason(_ paused: Bool, _ state: AwakeReason.State, _ display: Bool, now: Date) -> AwakeReason? {
            guard !all.isEmpty else { return nil }
            let agents = Set(live.filter { $0.kind == .agent }.compactMap(\.tool)).sorted()
            let title: String, code: String, value: String?, by: String
            if !agents.isEmpty {
                let names = agents.compactMap { Provider(rawValue: $0)?.title }
                value = names.count == agents.count ? names.formatted(.list(type: .and).locale(Locale(identifier: "en_GB"))) : nil
                title = (value ?? "Agents") + " working"; code = "agents"; by = agents.count == 1 ? agents[0] : "agents"
            } else if live.contains(where: { $0.kind == .remote }) {
                title = "A command from another Mac"; code = "remote"; value = nil; by = "agents"
            } else if live.contains(where: { $0.kind == .build }) {
                title = "A build or export"; code = "build"; value = nil; by = "agents"
            } else if let first = live.first {
                let w = live.first { $0.kind == .command } ?? first
                by = w.tool ?? "agents"; value = by == "claude" ? "Claude Code" : Provider(rawValue: by)?.title
                if w.kind == .command { title = "A command " + (value.map { $0 + " " } ?? "") + "left running"; code = "command" }
                else { title = (value ?? "An agent") + " is waiting for your answer"; code = "answer" }
            } else {
                by = recent.count == 1 && recent.first?.kind == .agent ? recent.first?.tool ?? "agents" : "agents"
                value = Provider(rawValue: by)?.title; title = (value ?? "Work") + " just finished"; code = "finished"
            }
            let said = value.map { Said("awake.work." + code, .text($0)) } ?? Said("awake.work." + code)
            let until = live.isEmpty ? end.flatMap { $0 > now ? $0 : nil } : nil
            return AwakeReason(id: "auto", kind: "automatic", title: title, by: by, proof: "process", until: until, display: display, state: state, can: [paused ? "resume" : "pause"], said: said)
        }
    }
    func count(_ now: Date) -> Count {
        var out = Count()
        for key in signs.keys.sorted() {
            guard let sign = signs[key], let first = sign.work.first else { continue }
            // A partial look can still see the entire process table.
            let read = first.kind == .agent || first.kind == .answer ? completeAt : readAt
            let checked = max(read ?? sign.seen, sign.seen), stop = checked + Self.blind
            guard now < stop, sign.seen <= now, checked < sign.seen + settings.after else { continue }
            for w in sign.work {
                var cap: Date?
                switch w.kind {
                case .agent: break
                case .answer: cap = w.since + settings.answer
                case .command, .remote, .build:
                    guard w.kind == .command ? settings.commands : w.kind == .remote ? settings.remote : settings.builds else { continue }
                    // One that has worked for longer than that and falls quiet now gets the time after work, like one that ended.
                    if !w.busy { cap = max(w.since + settings.quiet, sign.busyAt[w.since].map { $0 + settings.after } ?? .distantPast) }
                }
                if let cap { if now >= cap { continue }; out.due.append(cap) }
                let end = min(sign.seen + settings.after, cap ?? .distantFuture)
                out.due += [end, stop]
                if sign.seen == checked { out.live.append(w) }
                else { out.recent.append(w); out.end = max(out.end ?? end, end) }
            }
        }
        return out
    }
}
