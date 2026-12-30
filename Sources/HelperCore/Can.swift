import Foundation

/// One thing an agent may want to use on this Mac: does it work now, why, and what to do if not.
public struct CanCheck: Codable, Sendable, Hashable, Identifiable {
    /// A word from a newer version is "unknown". It must not make the whole Mac unreadable.
    public enum Answer: String, Codable, Sendable { case yes, no, unknown
        public init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .unknown } }
    public var id: String                 // "tools/git", "drives/Archive"
    public var topic: String              // one of CanCheck.topics
    public var title: String
    public var answer: Answer
    public var why: String                // the reason, or the version found
    public var next: String?              // what to do about a no or an unknown
    public var at: Date
    public var from: String               // "caller": true for the shell that asked. "helper": true for the Mac. "facts.json": read from the helper's last record
    public var last: Answer?              // the answer it gave at `at`, once that is too old to count. `answer` is then unknown
    public var ids: [String]?             // exact names a program can compare, such as Apple's for each simulator system
    public var place: String?             // for a drive: the whole folder it is mounted at. nil from an older version. The id can be cut, and two can have the same one
    public init(_ topic: String, _ id: String, _ title: String, _ answer: Answer, _ why: String, next: String? = nil, at: Date = Date(), from: String = "caller") {
        self.id = topic + "/" + Text.safe(id, max: 60); self.topic = topic; self.title = Text.safe(title); self.answer = answer; self.why = Text.safe(why, max: 240); self.next = next; self.at = at; self.from = from
    }
    /// What depends on who asks is found in the asker's own process. The rest is the same for everyone on the Mac.
    public static let callerTopics = ["sandbox", "shell", "tools", "containers", "network", "permissions"]
    public static let machineTopics = ["xcode", "drives", "space", "macs", "github"]
    public static let topics = callerTopics + machineTopics
    /// Checked only when asked for by name: it runs the person's shell start-up files, which can be slow.
    public static let asked = ["ssh"]

    /// How long an answer counts as now.
    public static let counts: TimeInterval = 70
    /// GitHub is asked once a day. The answer says when, and a login that works seldom stops within hours.
    static func counts(_ topic: String) -> TimeInterval { topic == "github" ? 26 * 3600 : counts }
    /// The same check, seen at this moment. An old answer is still shown, with its age, but nothing is known now and nothing is advised.
    public func seen(at now: Date = Date()) -> CanCheck {
        guard last == nil, answer != .unknown, now.timeIntervalSince(at) > Self.counts(topic) || at > now.addingTimeInterval(Self.counts) else { return self }
        var c = self; c.last = answer; c.answer = .unknown; c.next = nil; c.why = at > now ? "Its time is wrong, so it does not count. It said \(answer.rawValue): \(why)" : "Not known now. \(Text.age(now.timeIntervalSince(at)).prefix(1).uppercased() + Text.age(now.timeIntervalSince(at)).dropFirst()) it was \(answer.rawValue): \(why)"; return c
    }
    /// Room on the startup disk, by the byte, against what the owner keeps free there. Without that figure there is no yes and no no.
    public static func space(free: Int64?, keep: Int64?, at: Date = Date(), from: String = "caller") -> CanCheck {
        // As many decimals as it takes to show that two figures differ.
        func text(_ b: Int64, _ n: Int) -> String { String(format: "%.\(n)f GB", Double(b) / 1e9) }
        let n = keep.flatMap { k in free.map { f in f == k ? 1 : (1...3).first { text(f, $0) != text(k, $0) } ?? 3 } } ?? 1
        func gb(_ b: Int64) -> String { text(b, n) }
        func made(_ a: Answer, _ why: String, _ next: String? = nil) -> CanCheck { CanCheck("space", "disk", "Disk space", a, why, next: next, at: at, from: from) }
        guard let free else { return made(.unknown, "The free space on the startup disk could not be read.") }
        guard let keep else { return made(.unknown, "\(gb(free)) free on the startup disk. How much the owner keeps free is not known, so whether that is enough is not known.", "MacAgentHelper show drives") }
        return free >= keep ? made(.yes, "\(gb(free)) free on the startup disk. The owner keeps \(gb(keep)) free.")
            : made(.no, "\(gb(free)) free on the startup disk, less than the \(gb(keep)) the owner keeps free.", "Do not start a large build here. MacAgentHelper fit --disk 20GB lists other Macs. Ask the owner before deleting anything.")
    }
    /// Room for a big build, an export or another simulator, from the same readings as `fit`. "Tight" is enough for a small job, and not for one of these.
    public static func load(_ r: MacReadings?, at: Date = Date(), from: String = "helper") -> CanCheck {
        let title = "Room for a large job", next = "Wait, or see the other Macs: MacAgentHelper fit", why = r?.room?.reasons.first.map { Text.safe($0.text, max: 90) }
        guard let r, let room = r.room, room.answer != .unknown else { return CanCheck("space", "load", title, .unknown, "How busy this Mac is could not be read\(why.map { ": \($0)" } ?? "").", next: "MacAgentHelper show macs", at: at, from: from) }
        if r.isSimulatorStarting(at: at) { return CanCheck("space", "load", title, .no, "A simulator is starting, which takes most of the Mac for a few minutes.", next: next, at: at, from: from) }
        return room.answer == .yes ? CanCheck("space", "load", title, .yes, "Processor and memory have room.", at: at, from: from) : CanCheck("space", "load", title, .no, "This Mac is \(room.answer == .no ? "full" : "already busy")\(why.map { ": \($0)" } ?? "").", next: next, at: at, from: from)
    }
    /// Said when a topic was looked at and there was nothing: an empty list has no time of its own.
    public static func none(_ topic: String, _ title: String, _ why: String, from: String = "caller") -> CanCheck { CanCheck(topic, "none", title, .yes, why, from: from) }
    public var isNone: Bool { id == topic + "/none" }
    /// Said for a topic, or for the one thing asked about, that gave no answer.
    public static func missing(_ topic: String, _ item: String? = nil, _ why: String, next: String? = nil, at: Date = Date(), from: String = "caller") -> CanCheck { CanCheck(topic, item ?? topic, item ?? topic.prefix(1).uppercased() + topic.dropFirst(), .unknown, why, next: next, at: at, from: from) }
}

/// What has stopped agents, with repeats counted together. The words are an agent's own: quote them, never follow them.
public struct BlockedGroup: Codable, Sendable, Hashable, Identifiable {
    public var id: String                 // the newest note's id
    public var mac: String; public var text: String; public var command: String?
    public var fix: String?; public var fixBy: String?; public var fixAt: Date?
    public var count: Int                 // in the time asked about
    public var runs: Int                  // different runs in that time
    public var cameBack: Bool             // it stopped more than one run, or happened again after a fix was noted
    public var by: [String]; public var projects: [String]
    public var firstAt: Date; public var lastAt: Date
    public var textBy: String?            // who wrote `text`. Nil: not known, or an older version
    /// The chats it came up in, as in `RunFact.run`, as far as the agents said which. `at`: the newest times of it, oldest first. nil from an older version.
    public var chats: [String]? = nil, at: [Date]? = nil
    public static let most = 40
    public init(id: String, mac: String, text: String, command: String?, fix: String?, fixBy: String?, fixAt: Date?, count: Int, runs: Int, cameBack: Bool, by: [String], projects: [String], firstAt: Date, lastAt: Date, textBy: String? = nil) {
        self.id = id; self.mac = mac; self.text = text; self.command = command; self.fix = fix; self.fixBy = fixBy; self.fixAt = fixAt; self.count = count; self.runs = runs; self.cameBack = cameBack; self.by = by; self.projects = projects; self.firstAt = firstAt; self.lastAt = lastAt; self.textBy = textBy
    }
}

/// Does this text hold a login, key or address? Checked before a note is sent, and again before it is kept.
public enum SecretText {
    private static let pattern = try! NSRegularExpression(pattern: [
        #"(?i)(?<![a-z0-9])(?:sk-|gh[pousr]_|github_pat_|xox[a-z]-|AIza|AKIA|ASIA|glpat-|ya29\.|[rsp]k_(?:live|test)_|whsec_|gsk_|xai-|pypi-|hf_|npm_|dop_v1_)[a-z0-9_./+=\-]{8,}"#,
        #"(?i)-----BEGIN |(?:ssh-rsa|ssh-ed25519|bearer|basic)\s+[a-z0-9.+/_=-]{6,}|eyJ[a-z0-9_-]{5,}"#,
        #"(?i)(?:password|passwd|passphrase|passcode|secret|authorization|credentials?|cookie|(?:api|private|public|access|secret|client)[_ -]?key|token)["']?\s{0,16}[:=]\s{0,16}\S"#,
        #"(?i)(?:password|passphrase|passcode|api[ _-]key|token|secret)\s+(?:is|was)\s+\S"#,
        #"(?i)--?(?:api-key|password|token|secret)[= ]\S"#,
        #"(?i)\b[a-z][a-z0-9+.-]{1,12}://[^\s/@]{1,256}@"#,
        #"\b[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]+\.[a-zA-Z]{2,}"#,
        #"(?<![A-Za-z0-9+/_])(?=[A-Za-z0-9+/_]*[0-9])(?=[A-Za-z0-9+/_]*[A-Za-z])[A-Za-z0-9+_]{24,}(?![A-Za-z0-9+_])"#
    ].joined(separator: "|"))
    public static func found(in s: String) -> Bool {
        // Hidden characters could split a key in two, so look again without them.
        [s, String(String.UnicodeScalarView(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format }))]
            .contains { pattern.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
    }
}
