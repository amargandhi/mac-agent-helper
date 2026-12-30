import Foundation
import HelperCore

/// Linking Macs through iCloud. Every key is in the project’s own notes, and Neon writes the words.
/// The `.voice` keys are for VoiceOver alone. They are not in the facts file yet, so they wait for Neon too.
enum LinkWords {
    static func state(_ s: LinkMac.State) -> String { say("Link.state.\(s.rawValue)") }
    static func folder(_ f: LinkStatus.Folder) -> String { say("Link.folder.\(f.rawValue)") }
    static let none = say("Link.none"), findOnNetwork = say("Link.findOnNetwork.note")
    static let remoteLoginOff = say("Link.remoteLogin.off"), remoteLoginOpen = say("Link.remoteLogin.open"), remoteLoginOn = say("Link.remoteLogin.on")
    static let switchTitle = say("Link.switch.title"), switchNote = say("Link.switch.note")
    static let extraNames = say("Link.extraNames.title"), extraNamesNote = say("Link.extraNames.note")
    static let remove = say("Link.action.remove"), trust = say("Link.action.trust"), readd = say("Link.action.readd")
    static func removeVoice(_ mac: String) -> String { say("Link.action.remove.voice", Text.safe(mac, max: 40)) }
    static func trustVoice(_ mac: String) -> String { say("Link.action.trust.voice", Text.safe(mac, max: 40)) }
    static func readdVoice(_ mac: String) -> String { say("Link.action.readd.voice", Text.safe(mac, max: 40)) }
    static let waiting = say("Link.state.waiting"), allow = say("Link.action.allow")
    static func allowVoice(_ mac: String) -> String { say("Link.action.allow.voice", Text.safe(mac, max: 40)) }

    // MARK: The notice
    /// A title never holds outside text, so the Mac is named only in the body.
    static let joinedTitle = say("Link.notice.joined.title"), keyChangedTitle = say("Link.notice.keyChanged.title"), noticeRemove = say("Link.notice.remove")
    static func joinedBody(_ mac: String) -> String { say("Link.notice.joined.body", Text.safe(mac, max: 40)) }
    static func keyChangedBody(_ mac: String) -> String { say("Link.notice.keyChanged.body", Text.safe(mac, max: 40)) }
    static let waitingTitle = say("Link.notice.waiting.title"), noticeAllow = say("Link.notice.allow")
    static func waitingBody(_ mac: String) -> String { say("Link.notice.waiting.body", Text.safe(mac, max: 40)) }

    /// The helper's sentence in the reader's language when it sent one as a code (`said` on the failure, or beside `error` in the answer's data), else its English.
    static func failure(_ f: Failure, _ data: JSONValue?) -> Failure {
        guard let words = f.said.flatMap({ $0.words() }) ?? said(data) else { return f }
        var f = f; f.message = words; return f
    }
    static func said(_ data: JSONValue?) -> String? { data?["said"].flatMap { try? Wire.decode(Said.self, from: $0) }?.words() }
}
