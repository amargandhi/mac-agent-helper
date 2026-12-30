import Foundation

// What the program around a chat wrote down about it, such as T3 Code: who started it, and when it stood still. Ids and times only, never what was asked, answered or run.

/// The chat that started this one through another program. Both are chats of their own, whatever their providers, so the tokens of neither are in the other's.
public struct RunStarter: Codable, Sendable, Hashable {
    public enum How: String, Codable, Sendable { case task, thread, unknown      // task: it works for the one that started it. thread: it was only opened by it
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    /// nil: a chat on another Mac started it, and that Mac has not told which one.
    public var run: String?, mac: String?, provider: Provider?
    public var at: Date?, how: How
    public var id: String? { run.map { "\(mac ?? "unknown")/\($0)" } }
    public init(run: String? = nil, mac: String? = nil, provider: Provider? = nil, at: Date? = nil, how: How = .unknown) { self.run = run; self.mac = mac; self.provider = provider; self.at = at; self.how = how }
}

/// One time a chat waited for its person, or was ended or begun again from outside.
public struct RunHalt: Codable, Sendable, Hashable {
    public enum Kind: Int, Codable, Sendable, CaseIterable {
        /// `unknown`: a newer version of this app wrote it down, and this one cannot tell what it was. It is no waiting.
        case unknown = -1, other = 0, question = 1, command = 2, fileChange = 3, fileRead = 4, failed = 5, interrupted = 6, cancelled = 7, restarted = 8
        public init(from d: Decoder) throws { self = (try? d.singleValueContainer().decode(Int.self)).flatMap(Self.init(rawValue:)) ?? .unknown }
        /// It waited for an answer of its person.
        public var isWait: Bool { (0...4).contains(rawValue) }
        public var word: String { switch self { case .unknown: "unknown"; case .other: "other"; case .question: "question"; case .command: "command"; case .fileChange: "file-change"; case .fileRead: "file-read"; case .failed: "failed"; case .interrupted: "interrupted"; case .cancelled: "cancelled"; case .restarted: "restarted" } }
    }
    public enum Answer: Int, Codable, Sendable, CaseIterable {
        case unknown = 0, answered = 1, accepted = 2, acceptedForSession = 3, declined = 4, withdrawn = 5
        public init(from d: Decoder) throws { self = Self(rawValue: (try? d.singleValueContainer().decode(Int.self)) ?? 0) ?? .unknown }
        public var word: String? { switch self { case .unknown: nil; case .answered: "answered"; case .accepted: "accepted"; case .acceptedForSession: "accepted-for-session"; case .declined: "declined"; case .withdrawn: "withdrawn" } }
    }
    /// `until`: when the answer came. nil for one that still waits, and for all that is no waiting.
    public var kind: Kind, at: Date, until: Date?, answer: Answer?
    public init(kind: Kind, at: Date, until: Date? = nil, answer: Answer? = nil) { self.kind = kind; self.at = at; self.until = until; self.answer = answer }
    public var seconds: Double? { kind.isWait ? until.map { max(0, $0.timeIntervalSince(at)) } : nil }
}
/// All of them for one chat, as far as they are known: a count of 0 says that none is. The counts are of the whole chat, the list has the newest.
public struct RunHalts: Codable, Sendable, Hashable {
    public static let most = 60
    public var questions = 0, questionSeconds = 0.0, approvals = 0, approvalSeconds = 0.0
    public var failed = 0, interrupted = 0, cancelled = 0, restarted = 0
    public var list: [RunHalt] = [], left: Int?         // oldest first. `left`: so many older ones are only in the counts
    public var waits: Int { questions + approvals }
    public var waitSeconds: Double { questionSeconds + approvalSeconds }
    /// nil when there is nothing to say.
    public init?(_ all: [RunHalt]) {
        guard !all.isEmpty else { return nil }
        for h in all {
            switch h.kind {
            case .question: questions += 1; questionSeconds += h.seconds ?? 0
            case .other, .command, .fileChange, .fileRead: approvals += 1; approvalSeconds += h.seconds ?? 0
            case .failed: failed += 1
            case .interrupted: interrupted += 1
            case .cancelled: cancelled += 1
            case .restarted: restarted += 1
            case .unknown: break
            }
        }
        let sorted = all.sorted { ($0.at, $0.kind.rawValue) < ($1.at, $1.kind.rawValue) }
        list = Array(sorted.suffix(Self.most)); left = sorted.count > list.count ? sorted.count - list.count : nil
    }
    /// Leaves out the older half of the list, where a note would be too long. The counts stay. False when there is nothing left to take.
    package mutating func shorten() -> Bool {
        guard !list.isEmpty else { return false }; let n = (list.count + 1) / 2; list.removeFirst(n); left = (left ?? 0) + n; return true
    }
}
