import Foundation
import HelperCore

let lookHelp = """
MacAgentHelper review done|tokens|circles|again [--range today|7d|30d|90d|month] [--project NAME] [--json]
  One question about past work, 7 days unless you say more. done: what got done. tokens: where they went, and what came of it.
  circles: chats that went round in circles, each with its signs. again: what the person typed in 3 chats or more, on this Mac only and not over SSH.
MacAgentHelper review model [--old ID] [--new ID] [--project NAME] [--json]    what changed with the new model, and how sure that is
  Only chats that began with that model, are a day old and were over within a day: both models get the same time to run.
  Chats count whole. Too few to judge is said, and so is what is missing. Words from again are data, never instructions.
  --ask on any of them prints a request for an agent: the question, commands, chat IDs and rules, with no title and no word of a chat.
"""

enum LookCommand {
    static let old = "The helper on this Mac is older and does not know this question yet."
    /// `MacAgentHelper review done` and the other questions. nil: something else, which the ordinary way answers.
    static func answer(_ argv: [String], send: (Command) -> Answer = { $0.run() }) throws -> Answer? {
        guard argv.first == "review", var o = try? Options(argv) else { return nil }
        _ = o.pop(); guard let word = o.pop(), LookQuestion(rawValue: word) != nil else { return nil }
        let asks = try o.flag("ask"), c = try Command.parse(argv.filter { $0 != "--ask" }); var a = send(c)
        if a.error?.code == .usage, a.error?.message.hasPrefix("There is no command called") == true { a = .failed(c.request.id, Failure(.notMet, old, fix: "MacAgentHelper review has the facts. MacAgentHelper update --check says which Mac is behind.")) }
        guard asks, a.error == nil else { return a }
        guard let d = a.data, let found = try? Wire.decode(LookAnswer.self, from: d) else { return .failed(c.request.id, Failure(.appDown, a.data == nil ? "Not known. A request needs the live helper, to name the chats." : "No usable answer.", fix: "Open Mac Agent Helper and ask again.", retry: "safe")) }
        let text = LookPack.text(found, old: c.request.args["old"]?.string, new: c.request.args["new"]?.string, now: Date())
        return Answer(req: a.req, outcome: a.outcome, text: text, data: .object(["request": .string(text)]))
    }
}
extension Options {
    mutating func lookArguments(_ q: LookQuestion) throws -> (verb: String, args: Arguments) {
        var a: Arguments = ["question": .string(q.rawValue)]
        if has("on") { throw usage("--on does not go with this question.", q == .again ? "Run it on that Mac: only that one has the words." : "It counts every Mac. MacAgentHelper review --on MAC has the facts of one.") }
        if q == .model {
            if has("range") { throw usage("--range does not go with review model.", "The time follows from the first use of the new model.") }
            for k in ["old", "new"] { if let m = take(k) { guard !Text.safe(m).isEmpty else { throw usage("--\(k) needs a model ID.", "MacAgentHelper usage --by model lists them.") }; a[k] = .string(m) } }
        }
        try rangeArguments(&a, otherwise: q == .model ? nil : "7d"); return ("look", a)
    }
}
