/// How a command is routed. AccessTable alone decides who may act.
public struct Verb: Sendable {
    fileprivate enum Flag: Sendable {
        case typed, plainArguments
        case isRead, looksBack, chatless, onEveryMac, slow, countsPeerInterest
        case slowPeerRead, omitPeerData, extraSyncRead, byItself
        /// These questions cannot use the recording, but a lost reply is safe to retry.
        case asksOnly
        /// The command still requires confirmation for these helper reads.
        case confirmReply
    }

    fileprivate enum Help {
        case fix(String), page(String), both(String)
    }

    public let name: String
    fileprivate let flags: Set<Flag>
    public let wait: Double?
    public let fixWord: String?
    public let helpPage: String?
    public var isRead: Bool { flags.contains(.isRead) }

    fileprivate init(_ name: String, _ flags: Flag..., wait: Double? = nil, help: Help? = nil) {
        self.name = name
        self.flags = Set(flags)
        self.wait = wait
        switch help {
        case .fix(let word), .both(let word): fixWord = word
        case .page, nil: fixWord = nil
        }
        switch help {
        case .page(let word), .both(let word): helpPage = word
        case .fix, nil: helpPage = nil
        }
    }
}

/// Every command, once. The helper, the round between Macs and the command itself take their lists from here.
///
/// To add a command, add one row, then its `case` in `Router.read` or `Router.perform` and its own file.
/// An act also needs its row in `AccessTable`. RegistryTests fails until all of them agree.
/// Keep typed commands in suggestion order. The command adds owner verbs separately.
public enum Verbs {
    public static let all: [Verb] = [
        // Current and past readings
        Verb("live", .typed, .plainArguments, .isRead, .chatless),
        Verb("now", .typed, .plainArguments, .isRead, .countsPeerInterest, help: .both("show")),
        Verb("show", .typed, .isRead, .looksBack, .countsPeerInterest),
        Verb("snapshot", .typed, .isRead, .omitPeerData),
        Verb("series", .typed, .isRead, .omitPeerData),
        Verb("fit", .typed, .isRead, .countsPeerInterest),
        Verb("find", .typed, .isRead, .omitPeerData),
        Verb("wait", .typed, .isRead, .countsPeerInterest),
        Verb("runs", .typed, .isRead, .omitPeerData),
        Verb("week", .typed, .isRead, .looksBack, .omitPeerData),
        Verb("config", .typed, .plainArguments, .isRead, .chatless, .omitPeerData),

        // Holds and reports
        Verb("hold", .typed, .onEveryMac),
        Verb("release", .typed, help: .page("hold")),
        Verb("here", .typed),
        Verb("report", .typed),
        Verb("label", .typed),

        // History, copies and updates
        Verb("history", .typed, .plainArguments, .isRead),
        Verb("history-set", .typed, .plainArguments, .slow),
        Verb("chat-ended", .typed, .plainArguments),
        Verb("restore", .typed, .slow),
        Verb("backup", .typed, .onEveryMac, .slow),
        Verb("sync", .typed, .onEveryMac, .slow),
        Verb("update", .typed, .slow),

        // Storage, VPN and catalogue
        Verb("storage-plan", .typed, .asksOnly, .extraSyncRead, .slow),
        Verb("vpn", .typed, .onEveryMac, .slow),
        Verb("vpn-state", .typed, .plainArguments, .isRead, .chatless),
        Verb("vpn-apps", .typed, .plainArguments, .isRead, .confirmReply, .chatless),
        Verb("fleet-settings", .typed, .plainArguments, .isRead, .chatless),
        Verb("catalogue", .typed),

        // Usage and runs
        Verb("usage", .typed, .isRead, .omitPeerData),
        Verb("usage-year", .typed, .isRead, .omitPeerData),
        Verb("usage-page", .typed, .plainArguments, .isRead, .omitPeerData, .byItself),
        Verb("usage-split", .typed, .isRead, .looksBack),
        Verb("limit-import-old", .typed),
        Verb("limit-periods", .typed, .isRead, .looksBack, .byItself, help: .fix("limits")),
        Verb("limit-facts", .typed, .isRead, .looksBack, .byItself, help: .fix("limits")),
        Verb("capacity", .typed, .isRead, .looksBack, .byItself, help: .fix("show")),
        Verb("run-facts", .typed, .plainArguments, .isRead, .looksBack, .omitPeerData),
        Verb("run-summary", .typed, .plainArguments, .isRead, .looksBack, .omitPeerData),
        Verb("run-line", .typed, .plainArguments, .isRead),
        Verb("run-words", .typed, .plainArguments, .isRead),
        Verb("job-card", .typed, .plainArguments, .isRead, .chatless, help: .fix("job-card")),
        Verb("run-page", .typed, .plainArguments, .isRead, .omitPeerData, .byItself),
        Verb("rules", .typed, .plainArguments, .isRead, .chatless),
        Verb("outages", .typed, .plainArguments, .isRead, .chatless),

        // Models, projects and set-up
        Verb("setup-scan", .typed, .isRead, .chatless, .slowPeerRead),
        Verb("changes", .typed, .isRead, .byItself),
        Verb("switch", .typed, .isRead, .slowPeerRead),
        Verb("projects", .typed, .plainArguments, .isRead, .asksOnly, wait: 20),
        Verb("organise", .typed, .plainArguments, wait: 20, help: .fix("projects")),
        Verb("organise-page", .typed, .plainArguments, .isRead, .asksOnly, .byItself),
        Verb("can", .typed, .isRead, .asksOnly, .chatless),
        Verb("blocked", .typed),
        Verb("setup", .typed, .plainArguments, .isRead, .chatless),
        Verb("setup-set", .typed, .plainArguments, .slow),
        Verb("awake", .typed, .plainArguments, .isRead, .chatless),
        Verb("awake-set", .typed, .plainArguments, .onEveryMac),
        Verb("open-account", .typed, .isRead, .confirmReply),

        // Reviews and exports
        Verb("review", .typed, .plainArguments, .isRead, .looksBack, wait: 45),
        Verb("reviews", .typed, .plainArguments, .isRead, help: .fix("review")),
        Verb("review-save", .typed, .plainArguments, .slow, wait: 45),
        Verb("look", .typed, .plainArguments, .isRead, .looksBack, wait: 45),
        Verb("before", .typed, .plainArguments, .isRead, .asksOnly, .byItself, wait: 20, help: .fix("history")),
        Verb("export", .typed, .plainArguments, .isRead, .asksOnly, .looksBack, wait: 30),
        Verb("export-file", .typed, .plainArguments, .slow),

        // Connections and sharing
        Verb("speed", .typed, .plainArguments, .isRead, .asksOnly, .chatless),
        Verb("speed-test", .typed, .plainArguments, .slow),
        Verb("mailbox", .typed, .onEveryMac),
        Verb("carry", .typed, .plainArguments, .isRead, .asksOnly, .chatless),
        Verb("carry-set", .typed, .plainArguments, .slow),
        Verb("github", .typed, .plainArguments, .isRead, .byItself),

        // Other names used by helpers, owner commands and help
        Verb("provider-status", .isRead, .confirmReply, .chatless),
        Verb("awake-mode", .onEveryMac),
        Verb("icon", .isRead, .chatless, .omitPeerData, .byItself),
        Verb("history-find", .extraSyncRead),
        Verb("storage-move", .slow),
        Verb("storage-delete-original", .slow),
        Verb("peer-add", .slow),
        Verb("peer-discover", .slow),
        Verb("vpn-import", .slow),
        Verb("here-set", help: .fix("here")),
        // Linking Macs through iCloud. agentbar handles these three in Links.swift.
        Verb("links", .isRead),
        Verb("link-remove"),
        Verb("link-readd"),
    ]

    private static func names(_ flag: Verb.Flag) -> Set<String> {
        Set(all.lazy.filter { $0.flags.contains(flag) }.map(\.name))
    }

    public static let typed = all.filter { $0.flags.contains(.typed) }.map(\.name)
    public static let plainArguments = names(.plainArguments)
    public static let reads = names(.isRead)
    public static let looksBack = names(.looksBack)
    public static let chatless = names(.chatless)
    public static let onEveryMac = names(.onEveryMac)
    public static let slow = names(.slow)
    public static let countsPeerInterest = names(.countsPeerInterest)
    public static let slowPeerReads = names(.slowPeerRead)
    public static let omitPeerData = names(.omitPeerData)
    public static let syncReads = reads.union(names(.extraSyncRead))
    public static let byItself = names(.byItself)
    public static let asksOnly = names(.asksOnly)
    public static let commandReads = reads.subtracting(asksOnly).subtracting(names(.confirmReply))

    private static func values<Value>(_ key: KeyPath<Verb, Value?>) -> [String: Value] {
        var result: [String: Value] = [:]
        for verb in all {
            result[verb.name] = verb[keyPath: key]
        }
        return result
    }

    public static let wait = values(\.wait)
    public static let fixWord = values(\.fixWord)
    public static let helpPage = values(\.helpPage)
}
