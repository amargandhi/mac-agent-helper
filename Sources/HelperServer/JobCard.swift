import Foundation
import HelperCore

extension Router {
    func jobCard(_ args: Args, _ who: Who) async throws -> Answer {
        guard who.viaPeer == nil, who.mayReadTitles else { throw Failure(.usage, Who.noTitles) }
        guard let history = s.history as? any JobCarding else { throw Failure(.failed, "Chats are not read on this Mac.") }
        let id = try args.whole("id", most: 200), git = s.mac as? any CheckoutLooking
        let missing = Failure(.notFound, "This Mac has no record of that chat.", fix: "Choose a chat listed by MacAgentHelper runs.")
        let run: String
        if let slash = id.firstIndex(of: "/") {
            guard id[..<slash] == hub.macID else { throw missing }
            run = String(id[id.index(after: slash)...])
        } else { run = id }
        let after = try args.num("after", accepting: { $0 >= 0 && Int(exactly: $0) != nil }).map { Int($0) }
        let limit = Int(try args.num("limit", accepting: { (1...200).contains($0) && $0.rounded() == $0 }) ?? Double(JobCard.page))
        guard let card = try await within(9, ends: true, { try await history.jobCard(run, after: after, limit: limit, git: git) }) else { throw missing }
        var lines = [String]()
        if let first = card.words?.first { lines.append("Asked \(Say.quote(first, max: 200))") }
        if let n = card.changes?.files { lines.append(Say.n(n, "file") + " changed.") }
        if !card.commits.isEmpty { lines.append(Say.n(card.commits.count, "commit") + " recorded.") }
        if card.testsInAll > 0 { lines.append("\(Say.n(card.testsInAll, "test run")): \(card.testsPassed) passed, \(card.testsFailed) failed.") }
        if !card.rules.isEmpty { lines.append(Say.n(card.rules.count, "rule") + " recorded.") }
        if !card.gaps.isEmpty || lines.isEmpty { lines.append("Some details of this chat are unknown.") }
        return Answer(req: "", text: lines.joined(separator: "\n"), raw: Wire.bytes(card))
    }
}
