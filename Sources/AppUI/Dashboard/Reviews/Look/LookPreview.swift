import Foundation
import HelperCore

/// Made-up answers for pictures and tests, worked out from the made-up chats of History, so a figure and the chats behind it agree. Never used by the running app.
@MainActor enum LookPreview {
    static func fill(_ s: DashStore, _ p: DashPreview, _ all: [RunFact], _ now: Date) {
        let l = s.look, topic: LookTopic = switch p { case .lookTokens: .tokens; case .lookModel, .lookFew: .model; case .lookAgain: .again; case .lookCircles, .lookSmooth: .circles; case .lookBefore: .before; default: .done }
        l.keep(facts: all, titles: ChatPreview.titles(all)); l.pick(topic)
        switch p {
        case .lookModel: s.reads.keep(LookSamples.usage, for: LookStore.usageQuery(l.place)); l.keep(LookSamples.models)
        case .lookFew: s.reads.keep(LookSamples.usageFew, for: LookStore.usageQuery(l.place)); l.keep(LookSamples.few)
        case .lookAgain: l.pick(days: 30); l.keep(LookSamples.again)
        case .lookBefore: break
        case .lookEmpty: l.keep(answer([], days: 7, now))
        case .lookSmooth: var a = answer(all, days: 7, now); a.circles = []; a.circlesTotal = 0; l.keep(a)
        case .lookOlder: l.showPreview(problem: "There is no command called “look”.", isOlder: true)
        case .lookFirst: l.showPreview(reading: true)
        // The month was asked for, and the week is still there.
        case .lookReading: l.keep(answer(all, days: 7, now)); l.pick(days: 30); l.showPreview(reading: true)
        default: l.keep(answer(all, days: 7, now))
        }
    }
    static func answer(_ facts: [RunFact], days: Int, _ now: Date) -> LookAnswer {
        let c = Calendar.current, from = c.date(byAdding: .day, value: 1 - days, to: c.startOfDay(for: now))!, f = facts.filter { ($0.lastRequest ?? .distantPast) >= from && $0.parent == nil }
        var a = LookAnswer(.done, from: from, to: now, zone: TimeZone.current.identifier, coverage: ChatPreview.coverage(now))
        func parts(_ x: [RunFact]) -> [LookPart] { LookOutcome.allCases.compactMap { o in let m = x.filter { LookOutcome.of($0) == o }; return m.isEmpty ? nil : LookPart(o, chats: m.count, tokens: m.contains { $0.tokens != nil } ? m.reduce(0) { $0 + ($1.tokens?.total ?? 0) } : nil) } }
        a.chats = f.count; a.subagents = f.reduce(0) { $0 + ($1.subagents ?? 0) }; a.tokens = f.reduce(0) { $0 + ($1.tokens?.total ?? 0) }; a.notCounted = f.count { $0.tokens == nil }; a.projectsLeftOut = 0
        func largest(_ x: [RunFact]) -> [String] { x.filter { $0.tokens != nil }.sorted { $0.tokens!.total > $1.tokens!.total }.map(\.id) }
        a.parts = parts(f).map { p in var p = p; let m = f.filter { LookOutcome.of($0) == p.outcome }; p.runs = m.sorted { ($0.lastRequest ?? .distantPast) > ($1.lastRequest ?? .distantPast) }.map(\.id); p.largest = largest(m); return p }; a.largest = Array(largest(f).prefix(12))
        a.projects = Dictionary(grouping: f) { $0.project ?? "" }.map { id, m in
            var p = LookProject(id: id); p.chats = m.count; p.subagents = m.reduce(0) { $0 + ($1.subagents ?? 0) }; p.days = Set(m.compactMap { $0.lastRequest.map(c.startOfDay) }).count; p.tokens = m.reduce(0) { $0 + ($1.tokens?.total ?? 0) }; p.activeSeconds = m.reduce(0) { $0 + ($1.activeSeconds ?? 0) }
            p.filesChanged = m.compactMap { $0.tools?.filesChanged }.max(); p.filesKnown = m.count { $0.tools != nil }; p.parts = parts(m)
            p.models = Dictionary(grouping: m.compactMap { $0.models.first?.id }) { $0 }.sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }.map(\.key)
            let done = m.filter { LookOutcome.of($0) == .done }, rest = m.filter { LookOutcome.of($0) != .done }.sorted { $0.tokens?.total ?? 0 > $1.tokens?.total ?? 0 }; p.runs = (done + rest).prefix(5).map(\.id); return p
        }.sorted { ($1.chats, $0.id) < ($0.chats, $1.id) }
        // Three chats that kept trying, told by hand. The others went straight on.
        func chat(_ x: RunFact, _ s: [LookSign]) -> LookChat { var o = LookChat(id: x.id, signs: s); o.project = x.project; o.model = x.models.first?.id; o.tokens = x.tokens?.total; o.activeSeconds = x.activeSeconds; o.prompts = x.ownerPrompts; o.at = x.lastRequest; return o }
        let signs: [String: [LookSign]] = ["r1": [.init(.tools, count: 41, of: 118), .init(.prompts, count: 14), .init(.failed)], "6c0a11d2-8e55-4f0b-b0de-1f8c2f8e2b77": [.init(.prompts, count: 11), .init(.tools, count: 18, of: 52)], "5b1c7a90-1f7e-4c38-9a40-7d2f0a5c1e01": [.init(.tools, count: 22, of: 71), .init(.prompts, count: 9)], "r8": [.init(.tools, count: 9, of: 24), .init(.failed)]]
        a.circles = f.compactMap { x in signs[x.run].map { chat(x, $0) } }.sorted { ($1.signs.count, $0.id) < ($0.signs.count, $1.id) }; a.circlesTotal = a.circles?.count
        let calm = f.filter { LookOutcome.of($0) == .done && signs[$0.run] == nil && $0.tokens != nil }; a.smooth = calm.prefix(12).map { chat($0, []) }; a.smoothTotal = calm.count; return a
    }
}
