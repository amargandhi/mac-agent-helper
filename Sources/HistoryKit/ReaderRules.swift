import HelperCore

/// What a chat was read by. Raise the version of a rule when it finds something else in the same file: the files it touches are then read again
/// at the next start, and no others. A new rule at 1 reads nothing again, so one can be split off for free: one for something newly found starts at 2.
/// RuleQueue keeps the rest.
struct ReaderRule: Sendable, Equatable {
    var name: String, version = 1
    var readers: Set<RuleQueue>, providers: Set<String>
    var plain = true, packed = true, database = false, copies = false
    /// Rules for the same thing in other places. Raising this one reads again what they touch as well.
    var with: [String] = []

    func uses(_ reader: RuleQueue) -> Bool { reader == .copies ? copies : readers.contains(reader) }
}

enum ReaderRules {
    private static let live = Set(Provider.allCases.map(\.rawValue)), all = live.union(["t3"])
    // T3's saved words go through Claude's reader. Its own token cache has no file checkpoint here.
    static let builtIn: [ReaderRule] = [
        // For Clean.secret, which decides for messages and labels alike.
        .init(name: "mask", readers: [.search], providers: all, copies: true, with: ["labels"]),
        .init(name: "labels", readers: [.search, .tokens], providers: all, database: true, copies: true),
        .init(name: "lines", readers: [.search, .tokens], providers: all, copies: true),
        .init(name: "claude.words", readers: [.search], providers: ["claude", "t3"], copies: true),
        .init(name: "codex.words", readers: [.search], providers: ["codex"], copies: true),
        .init(name: "antigravity.words", readers: [.search], providers: ["antigravity"], copies: true),
        .init(name: "claude.tokens", readers: [.tokens], providers: ["claude"]),
        .init(name: "codex.tokens", readers: [.tokens], providers: ["codex"]),
        .init(name: "antigravity.tokens", readers: [.tokens], providers: ["antigravity"]),
        .init(name: "gemini.tokens", readers: [.tokens], providers: ["gemini"]),
        // The databases hold protocol buffers, so neither line nor JSON limits apply. GravityChat reads the one beside a transcript for both readers.
        .init(name: "antigravity.db", readers: [.tokens], providers: ["antigravity"], plain: false, packed: false, database: true,
              with: ["antigravity.words", "antigravity.tokens"]),
        .init(name: "unpack", readers: [.search, .tokens], providers: live, plain: false)
    ]
    @TaskLocal static var table: [ReaderRule] = builtIn
}
