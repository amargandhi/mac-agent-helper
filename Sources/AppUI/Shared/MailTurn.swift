import Foundation
import HelperCore

/// Whether the mailbox has anything to do after a reading. While it is off there is no reason to wake a thread for it, and its first look after that is the one that puts everything away.
public struct MailTurn {
    private var carried = true
    private let errand: () -> MailErrand?
    public init(errand: @escaping () -> MailErrand? = { let p = MailPlace(); return p.load(MailErrand.self, p.errand) }) { self.errand = errand }
    public mutating func isNeeded() -> Bool {
        let e = errand(), now = e.map { $0.on || !$0.drop.isEmpty } ?? false; defer { carried = now }
        return now || carried
    }
}
