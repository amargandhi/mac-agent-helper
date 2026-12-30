import Foundation

// What came of a chat: the commits and pull requests it made, beside the tokens it used. No word of a chat, no path and no title of a commit is kept or answered.

/// How sure a link is. `named`: the chat's own git or gh command gave this commit or this pull request back. `time`: the chat ran a commit that answered nothing,
/// and this is the one that was made in its folder in those seconds. That is a guess: another agent could have made it.
public enum WorkLink: String, Codable, Sendable { case named, time
    public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .time } }
public struct WorkCommit: Codable, Sendable, Hashable {
    public var sha: String, link: WorkLink, at: Date?, repo: String?          // repo: owner/repo, nil when it is not on GitHub
    public var files: Int?, added: Int?, removed: Int?      // nil: not read, or a file that is not text
    public var sent: Bool?                // on a branch of a remote, as last fetched here
    public init(sha: String, link: WorkLink, at: Date? = nil, repo: String? = nil, files: Int? = nil, added: Int? = nil, removed: Int? = nil, sent: Bool? = nil) { self.sha = sha; self.link = link; self.at = at; self.repo = repo; self.files = files; self.added = added; self.removed = removed; self.sent = sent }
}
public struct WorkPull: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable { case open, merged, closed, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    public enum Checks: String, Codable, Sendable { case passed, failed, running, none, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    public var host: String, repo: String, number: Int
    public var state: State = .unknown, checks: Checks = .unknown, why: GitHubWhy?, at: Date?
    public init(host: String, repo: String, number: Int) { self.host = host; self.repo = repo; self.number = number }
    public var id: String { "\(host)/\(repo)#\(number)".lowercased() }
}
public struct ChatWork: Codable, Sendable, Hashable, Identifiable {
    public var run: String, parent: String?, project: String?, started: Date?
    public var tokens: Int?, usd: Double?, verdict: String?
    public var commits: [WorkCommit] = [], pulls: [WorkPull] = []
    public var id: String { run }
    public init(run: String) { self.run = run }
    public var isEmpty: Bool { commits.isEmpty && pulls.isEmpty }
}
/// Read from the chat's own file, on the Mac it ran on. The folders stay there.
public struct ChatMade: Sendable, Equatable {
    public struct Span: Sendable, Equatable { public var from: Date, to: Date; public init(from: Date, to: Date) { self.from = from; self.to = to } }
    public var run: String, folders: [String], started: Date?, commits: [String], quiet: [Span], pulls: [WorkPull]
    public init(run: String, folders: [String] = [], started: Date? = nil, commits: [String] = [], quiet: [Span] = [], pulls: [WorkPull] = []) { self.run = run; self.folders = folders; self.started = started; self.commits = commits; self.quiet = quiet; self.pulls = pulls }
}
public protocol ChatMadeReading: Sendable {
    /// One result per run across plain and packed files, also those that made nothing. `unread`: too large, damaged, of a tool whose commands are not read here, or out of time.
    func made(since: Date, runs: Set<String>?, seconds: Double) async -> (chats: [ChatMade], unread: Int)
}
public protocol WorkReading: Sendable {
    /// `spans`: commits that answered nothing. The commits found, by the folder's repository.
    /// Nothing new is begun after `end`; `isWhole` is false when something was left then.
    func commits(_ chat: ChatMade, until end: Date) async -> (commits: [WorkCommit], isWhole: Bool)
    /// `known`: the servers `gh` is signed in to. No other is ever asked, whatever a chat says.
    func pulls(host: String, _ asked: [WorkPull], known: Set<String>) async -> (pulls: [WorkPull], why: GitHubWhy?)
}
