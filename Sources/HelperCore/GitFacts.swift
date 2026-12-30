import Foundation

/// What git said of one folder that chats ran in. Its worktrees share `common`, so they are one project.
public struct GitPlace: Sendable, Equatable {
    /// `top`: the top of the checkout. `common`: the repository's own folder. `remote`: where origin fetches from, without any login. `main`: the branch that origin calls its own, else main or master.
    public var top: String, common: String, remote: String?, main: String?, branch: String?, head: String?
    public init(top: String, common: String, remote: String? = nil, main: String? = nil, branch: String? = nil, head: String? = nil) {
        self.top = top; self.common = common; self.remote = remote; self.main = main; self.branch = branch; self.head = head
    }
}
/// One commit as git has it. Never what a file holds.
public struct GitCommitFact: Sendable, Equatable {
    public struct File: Sendable, Equatable {
        /// `added` and `removed` are nil for a file git does not count in lines, such as a picture.
        public var path: String, added: Int?, removed: Int?
        public init(path: String, added: Int?, removed: Int?) { self.path = path; self.added = added; self.removed = removed }
    }
    public var sha: String, parents: [String], authoredAt: Double?, committedAt: Double?
    public var author: String?, email: String?, subject: String?, coauthors: [String]
    /// The commit this one says it reverts, by git's own line.
    public var reverts: String?
    /// nil: not known. A merge has no list of its own, and one with too much to read is kept without it.
    public var files: [File]?
    public init(sha: String, parents: [String] = [], authoredAt: Double? = nil, committedAt: Double? = nil, author: String? = nil, email: String? = nil, subject: String? = nil, coauthors: [String] = [], reverts: String? = nil, files: [File]? = nil) {
        self.sha = sha; self.parents = parents; self.authoredAt = authoredAt; self.committedAt = committedAt; self.author = author; self.email = email
        self.subject = subject; self.coauthors = coauthors; self.reverts = reverts; self.files = files
    }
}
/// The commits of a project from one moment: those on its own branches and origin's, newest first, and those of them on its main branch.
public struct GitCommitList: Sendable, Equatable {
    public var all: [String], onMain: Set<String>
    public init(all: [String], onMain: Set<String>) { self.all = all; self.onMain = onMain }
}
/// Git behind GitLook's walls. nil: it was not read, which is never taken for "no commits".
public protocol GitFactReading: Sendable {
    func gitPlace(_ folder: String) async -> GitPlace?
    /// A mark of every branch head of the project, its own and origin's. The same mark: no commit came or went.
    func gitTips(_ top: String) async -> String?
    /// Committed at `since` or later, at most `most`.
    func gitCommits(in top: String, since: Double, main: String?, most: Int) async -> GitCommitList?
    /// Each that is in the repository, in the same order. A commit whose files were too many to read comes without them.
    func gitCommits(_ ids: [String], in top: String) async -> [GitCommitFact]?
}
