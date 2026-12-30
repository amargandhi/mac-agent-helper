import Foundation
import HelperCore

/// The words of Look back. Keys that begin with "Look." are new and wait for Neon.
enum LookWords {
    static let title = say("Look.title"), questions = say("Look.questions")
    static func question(_ t: LookTopic) -> String { switch t { case .done: say("Look.ask.done"); case .tokens: say("Look.ask.tokens"); case .model: say("Look.ask.model"); case .again: say("Look.ask.again"); case .circles: say("Look.ask.circles"); case .before: say("Look.ask.before") } }

    // MARK: What came of it
    /// "Ended, no report" is its own thing: nobody said that it was done.
    static func outcome(_ o: LookOutcome) -> String { switch o { case .done: ChatWords.done; case .failed: say("Chats.result.failed"); case .limit: say("Look.outcome.limit"); case .waiting: ChatWords.askedForYou; case .ended: say("Look.outcome.ended"); case .open: ChatWords.stop(.open) } }
    static let chatsDone = say("Look.done.figure"), circles = say("Look.circles.figure"), behind = say("Look.behind"), smooth = say("Look.smooth"), byProject = say("Look.byProject"), cameOfIt = say("Look.cameOfIt")
    static func tokensDone(_ share: String) -> String { say("Look.tokens.done", share) }
    static func of(_ n: Int, _ all: Int) -> String { say("Look.of", n, all) }
    static func days(_ n: Int) -> String { Duration.seconds(max(1, n) * 86400).formatted(Duration.UnitsFormatStyle(allowedUnits: [.days], width: .wide).locale(Figures.locale)) }
    static func projects(_ n: Int) -> String { say("Dash.readFiles.projects", n) }

    // MARK: Signs. A fact each, with the number behind it
    static func sign(_ s: LookSign) -> String {
        switch s.kind {
        case .tools: if let n = s.count, let of = s.of { say("Look.sign.tools", n, of) } else { say("Look.sign.tools.some") }
        case .prompts: s.count.map { say("Look.sign.prompts", $0) } ?? say("Look.sign.prompts.many")
        case .again: say("Look.sign.again")
        case .failed: say("Chats.result.failed")
        }
    }

    // MARK: States
    static let older = say("Look.older"), whole = say("Look.whole"), copy = DashWords.copyForAgent, copyHelp = ChatWords.askHelp
    static func longer(_ days: Int) -> String { say("Look.longer", self.days(days)) }
    static let allProjects = say("Chats.allProjects"), noProject = say("Chats.noProject")
}
