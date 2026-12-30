import SwiftUI
import HelperCore

/// A chat with everything its card can hold, and chats that have only a part of it. Made-up data for the picture of the side of a chat, for the tests and for the run that reads it as VoiceOver does. Never used by the running app.
@MainActor enum ChatCardPreview: String, CaseIterable {
    case full, old, child, gaps, files
    /// The two widths the side of a chat has beside its list.
    static let width = ChatsPage.Room(1180, hasSide: true).side, least = ChatsPage.Room(700, hasSide: true).side
    static let now = Date(timeIntervalSince1970: 1_798_344_000), sha = "abcdeffedcba", title = "Count the fruit"

    static var card: AppModel { AppModel(previewFleet: FleetSnapshot(me: "pro", macs: [], accounts: [], needs: [], events: []), series: [:]) }
    var store: DashStore { store(Self.card) }
    func store(_ model: AppModel) -> DashStore {
        let s = DashStore(model: model, part: .chats, defaults: nil), chats = s.chats, now = Self.now, sha = Self.sha
        s.clock = { now }
        var f = RunFact(mac: "pro", run: "a", provider: .codex, stop: .finished)
        var c = JobCard(id: f.id)
        f.project = "Orchard"
        switch self {
        case .full:
            f.started = now - 3600; f.ended = now - 60; f.tokens = RunTokens(input: 820, output: 141)
            c.words = RunWords(first: "Check the harvest", last: "All crates counted")
            c.start = .init(at: now - 3600, head: "abcdef123456", branch: "harvest", uncommitted: 0)
            c.changes = .init(at: now, head: sha, uncommitted: 0, files: 3, added: 18, removed: 7)
            c.commits = [.init(sha: "123456abcdef", files: 1, added: 8, removed: 4, paths: ["Apple.swift"]),
                         .init(sha: sha, files: 2, added: 10, removed: 3, paths: ["Pear.swift", "Plum.swift"])]
            c.tests = (1...50).map { .init(id: $0, at: now - Double(51 - $0) * 60, family: .swiftTesting, result: .passed, ran: 37, passed: 37) }
            c.testsInAll = 50; c.testsPassed = 50
            c.rules = [.init(mark: "first", kind: .project, name: "Orchard rules", bytes: 120, at: now - 3600),
                       .init(mark: "second", kind: .skill, name: "Counting", bytes: 85, at: now - 3500)]
        case .old: c.gaps = [.older]
        case .child: f.parent = "main"; c.gaps = [.parentCheckout]
        case .gaps: c.gaps = JobCard.Gap.allCases
        case .files:
            let paths = (1...100).map { "Sources/Orchard/Harvest/Crate-\($0).swift" }
            c.commits = [.init(sha: sha, files: 100, paths: paths)]
        }
        chats.reads.keep(RunFactPage(runs: [f], titles: [f.run: Self.title]), for: chats.query, now: now)
        chats.reads.keep(words: c.words ?? RunWords(), of: f.id, now: now, card: c)
        chats.choose([f.id])
        return s
    }
    /// The side of the chat alone, as wide as whoever shows it.
    static func side(_ s: DashStore) -> some View { ChatSide(store: s, chats: s.chats).environment(\.locale, Language.current.locale) }
}

/// What must be read in the side of a chat, and what must not, in the language of this run. The answer of `CardLook` to somebody who reads it from outside.
public struct CardReading: Sendable {
    /// Each is what one thing says, whole: its name or its value.
    public var says: [String] = [], never: [String] = []
    /// Stands in what something says.
    public var holds: [String] = [], nowhere: [String] = []
}
/// The side of one chat in a state, with what is to be read in it, and again after each press.
public struct CardLook {
    public var name: String, view: AnyView, held: Any, width: CGFloat
    public var first: CardReading
    /// The button whose name holds `press`, and what is read after it.
    public var steps: [(press: String, then: CardReading)] = []
}
extension AppRoots {
    /// The side of a chat by itself, for its picture.
    public static func thread(_ name: String = "full", isNarrow: Bool = false) -> (view: AnyView, size: CGSize)? {
        ChatCardPreview(rawValue: name).map { let s = $0.store; return (AnyView(ChatCardPreview.side(s).onAppear { withExtendedLifetime(s) {} }), CGSize(width: isNarrow ? ChatCardPreview.least : ChatCardPreview.width, height: 765)) }
    }
    public static var threads: [String] { ChatCardPreview.allCases.map(\.rawValue) }
    public static func card(_ name: String) -> CardLook? { ChatCardPreview(rawValue: name).map(\.look) }
}
private extension ChatCardPreview {
    var look: CardLook {
        let s = store, c = s.chats.card ?? JobCard(id: ""), headings = [say("Job.changes"), say("Job.commits"), say("Job.tests"), say("Job.rules")]
        var l = CardLook(name: rawValue, view: AnyView(Self.side(s)), held: s, width: Self.width, first: .init(holds: [Self.title]))
        l.first.says = c.gaps.map { say("Job.gap.\($0.rawValue)") }
        switch self {
        case .full:
            l.first.says += headings; l.first.holds.append("Counting")
            if let last = c.tests.last { l.steps = [(CardWords.summary(c, last), .init(says: c.tests.map(CardWords.test), holds: [Self.title]))] }
        case .old, .child, .gaps:
            // What is not known is never shown as nothing.
            l.first.never = headings; l.first.nowhere = ["0", say("Job.noFiles")]
            if self == .child { l.first.says.append(ChatWords.showParent) }
        case .files:
            let paths = (c.commits.first?.paths ?? []).map { SettingsWords.quote($0) }, half = JobCard.page
            func page(_ n: Int, _ here: some Collection<String>, _ other: some Collection<String>) -> CardReading { .init(says: [say("Job.page", n, 2)] + here, never: Array(other), holds: [Self.title]) }
            l.steps = [(Self.sha, page(1, paths.prefix(half), paths.dropFirst(half))), (DashWords.forward, page(2, paths.dropFirst(half), paths.prefix(half)))]
        }
        return l
    }
}
