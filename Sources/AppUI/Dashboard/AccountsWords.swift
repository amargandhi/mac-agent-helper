/// The words of the Accounts page that no other page has. The rest are in DashWords.
enum AccountsWords {
    static let pastWeeks = say("Accounts.pastWeeks"), weekUsed = say("Accounts.weekUsed"), weekLeft = say("Accounts.weekLeft")
    static let reading = say("Accounts.reading"), failed = say("Accounts.failed"), allFull = say("Accounts.answer.full"), allOnTrack = say("Accounts.answer.all"), pastAll = say("Accounts.past.all"), details = say("Accounts.details"), address = say("Accounts.address")
    static func lost(_ share: String, _ name: String) -> String { say("Accounts.answer.lost", share, name) }
    static func hours(_ share: String, _ name: String) -> String { say("Accounts.answer.hours", share, name) }
    static func firstBack(_ name: String, _ time: String) -> String { say("Accounts.answer.firstBack", name, time) }
    static func unused(_ share: String) -> String { say("Accounts.unused", share) }
    static func most(_ name: String) -> String { say("Accounts.answer.most", name) }
    static func oneOnTrack(_ name: String) -> String { say("Accounts.answer.oneOnTrack", name) }
    static func someOnTrack(_ n: Int) -> String { say("Accounts.answer.someOnTrack", n) }
    static func pastLost(_ share: String) -> String { say("Accounts.past.lost", share) }
    /// Whether a sentence tells a time already. Its spaces may be ones that do not break.
    static func has(_ words: String, _ time: String) -> Bool { words.filter { !$0.isWhitespace }.contains(time.filter { !$0.isWhitespace }) }
    static func weekOf(_ day: String) -> String { say("Accounts.weekOf", day) }
    static func without(_ macs: String) -> String { say("Accounts.without", macs) }
}
