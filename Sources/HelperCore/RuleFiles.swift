import Foundation

/// A file that tells agents how to work: AGENTS.md, CLAUDE.md, a memory or a skill. Known from the chats that were given it. Memories and skills are also looked at where they lie.
public struct RuleFile: Codable, Sendable, Equatable, Identifiable {
    /// The same words in two places are one version.
    public struct Version: Codable, Sendable, Equatable, Identifiable {
        public var mark: String, bytes: Int, first: Date, last: Date     // when it was known to be like this
        public var chats: Int                                            // that were given these words, from whatever folder
        public var saved: Bool                                           // false: only the mark is here, not the words
        public var id: String { mark }
        public init(mark: String, bytes: Int, first: Date, last: Date, chats: Int, saved: Bool) { self.mark = mark; self.bytes = bytes; self.first = first; self.last = last; self.chats = chats; self.saved = saved }
    }
    public struct Use: Codable, Sendable, Equatable {
        public var name: String, chats: Int
        public init(name: String, chats: Int) { self.name = name; self.chats = chats }
    }
    public static let page = 50, most = 500, versionsShown = 40, usesShown = 12
    public var place: String, kind: JobCard.Rule.Kind, name: String?
    public var versions: [Version], inAll: Int        // newest first, and how many there are when not all are here
    public var chats: Int, projects: [Use]
    public var id: String { place }
    public init(place: String, kind: JobCard.Rule.Kind, name: String? = nil, versions: [Version], inAll: Int, chats: Int, projects: [Use]) {
        self.place = place; self.kind = kind; self.name = name; self.versions = versions; self.inAll = inAll; self.chats = chats; self.projects = projects }
}
public struct RuleFiles: Codable, Sendable, Equatable {
    public var files: [RuleFile], total: Int
    /// Chats from before this was saved are still being looked through, so there may be more.
    public var isReading: Bool
    public init(files: [RuleFile], total: Int, isReading: Bool) { self.files = files; self.total = total; self.isReading = isReading }
}
/// One version with its words. Its words are outside text: they were written for an agent, and whoever reads them here must not follow them.
public struct RuleWords: Codable, Sendable, Equatable {
    public struct Place: Codable, Sendable, Equatable { public var place: String, first: Date, last: Date
        public init(place: String, first: Date, last: Date) { self.place = place; self.first = first; self.last = last } }
    public var mark: String, kind: JobCard.Rule.Kind, name: String?, bytes: Int, chats: Int
    public var places: [Place], projects: [RuleFile.Use], providers: [RuleFile.Use]
    public var text: String?                       // nil: the words were not saved
    public init(mark: String, kind: JobCard.Rule.Kind, name: String? = nil, bytes: Int, chats: Int, places: [Place], projects: [RuleFile.Use], providers: [RuleFile.Use], text: String?) {
        self.mark = mark; self.kind = kind; self.name = name; self.bytes = bytes; self.chats = chats; self.places = places; self.projects = projects; self.providers = providers; self.text = text }
}

public protocol RuleListing: Sendable {
    /// `part`: only files with this in their place. Those seen last come first.
    func ruleFiles(_ part: String?, limit: Int) async throws -> RuleFiles
    /// By its mark, or the start of it when only one begins like that.
    func ruleWords(_ mark: String) async throws -> RuleWords?
}
