import Foundation
import HelperCore

/// `look` with the question `again`: what the person keeps typing on this Mac. Plan: the project’s own notes, point 5.
extension Router {
    static let noWords = "What you typed is only given on the Mac that has the chats, and not over SSH."
    /// Their own words, so by the rule for titles, and stricter: no other Mac gets them, not even its own window. Nothing found is kept.
    func lookAgain(_ args: Args, _ who: Who, from: Date, to: Date, zone: String) async throws -> LookAnswer {
        guard who.viaPeer == nil, who.mayReadTitles else { throw Failure(.usage, "\(Self.noWords) Nothing was read.", fix: "Run MacAgentHelper review again on that Mac.") }
        guard let h = s.history as? any Repeating else { throw Failure(.failed, "Past chats cannot be read on this Mac.") }
        let project = try args.text("project", max: 80), clock = TimeZone(identifier: zone) ?? .current, cfg = await ctx.config.value
        async let isRead = pastRead()
        let found = try await within(10, ends: true) { try await h.repeats(from: from, to: to, zone: clock, project: project, seconds: 8) }
        var a = LookAnswer(.again, from: from, to: to, zone: zone, project: project); a.prompts = found.prompts; a.chats = found.chats; a.readFrom = found.readFrom
        a.repeats = found.repeats.prefix(20).map { r in var r = r; r.projects = r.projects.compactMap { Plain.word($0, max: 60) }; return r }
        a.notLooked = cfg.peers.map { .init(id: $0.id, title: Plain.mac($0.title, $0.id), why: "keeps what was typed on it") }
        a.coverage.macs = [.init(mac: cfg.macID, title: Plain.mac(cfg.macTitle, cfg.macID), to: to, complete: await isRead && found.readFrom == nil)]
        return a
    }
}
