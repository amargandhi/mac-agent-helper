import Foundation
import HelperCore

extension Router {
    /// {file?, limit?}: the files and their versions. {mark}: one version with its words. They never leave this Mac.
    func rules(_ args: Args, _ who: Who) async throws -> Answer {
        guard who.viaPeer == nil, who.mayReadTitles else { throw Failure(.usage, Who.noTitles) }
        guard let history = s.history as? any RuleListing else { throw Failure(.failed, "Chats are not read on this Mac.") }
        let off = try await ctx.db.reading { d in try [SavedPart.rules, .guides].filter { try !$0.isOn(d) } }
        if let mark = try args.text("mark") {
            guard let w = try await within(9, ends: true, { try await history.ruleWords(mark) }) else { throw Failure(.notFound, "No single version has the mark \(Say.quote(mark, max: 40)).", fix: "MacAgentHelper rules lists them.") }
            var lines = ["\(Self.word(w.kind))\(w.name.map { " · " + Say.quote($0, max: 60) } ?? "") · \(w.mark) · \(Say.n(w.bytes, "byte")) · \(Say.n(w.chats, "chat"))"]
            lines += w.places.prefix(20).map { "  \(Say.quote($0.place, max: 400)) · \(Say.clock($0.first)) to \(Say.clock($0.last))" }
            if !w.projects.isEmpty { lines.append("Projects: " + Self.uses(w.projects)) }
            if !w.providers.isEmpty { lines.append("Agents: " + Self.uses(w.providers.map { .init(name: Say.tool($0.name), chats: $0.chats) })) }
            lines.append(w.text == nil ? "Its words were not saved." : "Its words, for reading only:")
            // Whole, unlike everything else that is quoted: they are what was asked for.
            if let t = w.text { lines.append(t.split(separator: "\n", omittingEmptySubsequences: false).map { "  | " + Text.safe(String($0), max: 4000) }.joined(separator: "\n")) }
            return Answer(req: "", text: lines.joined(separator: "\n"), raw: Wire.bytes(w))
        }
        let part = try args.text("file"), limit = Int(try args.num("limit", accepting: { (1...Double(RuleFile.most)).contains($0) && $0.rounded() == $0 }) ?? Double(RuleFile.page))
        let all = try await within(9, ends: true) { try await history.ruleFiles(part, limit: limit) }
        var lines: [String] = []
        for f in all.files {
            lines.append("\(Say.quote(f.place, max: 400)) · \(Self.word(f.kind)) · \(Say.n(f.inAll, "version")) · \(Say.n(f.chats, "chat"))" + (f.projects.isEmpty ? "" : " · " + Self.uses(f.projects)))
            // All of them when a file was named, otherwise the newest alone.
            lines += f.versions.prefix(part == nil ? 1 : RuleFile.versionsShown).map { "  \($0.mark) · \(Say.clock($0.first)) to \(Say.clock($0.last)) · \(Say.n($0.bytes, "byte")) · \(Say.n($0.chats, "chat"))" + ($0.saved ? "" : " · words not saved") }
        }
        if all.files.isEmpty { lines.append(part == nil ? "No files are recorded." : "No recorded file has \(Say.quote(part ?? "", max: 80)) in its place.") }
        if all.total > all.files.count { lines.append("\(all.total - all.files.count) more. Use --limit up to \(RuleFile.most).") }
        if all.isReading { lines.append("Earlier chats are still being read, so there may be more.") }
        if off.contains(.rules) { lines.append("AGENTS.md and CLAUDE.md are not saved on this Mac.") }
        if off.contains(.guides) { lines.append("Memories and skills are not saved on this Mac.") }
        return Answer(req: "", text: lines.joined(separator: "\n"), raw: Wire.bytes(all))
    }
    private static func word(_ k: JobCard.Rule.Kind) -> String { switch k { case .user: "your CLAUDE.md"; case .project: "project"; case .memory: "memory"; case .agents: "AGENTS.md"; case .skill: "skill"; case .other: "other" } }
    private static func uses(_ u: [RuleFile.Use]) -> String { u.prefix(8).map { "\(Say.quote($0.name, max: 60)) \($0.chats)" }.joined(separator: ", ") + (u.count > 8 ? ", and others" : "") }
}
