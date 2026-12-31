import Foundation
import HelperCore

/// How saving stands, in the reader's language, from the codes of the helper's report. A code this app does not know stays in the helper's words.
enum HistorySaid {
    /// Titles, and the sentence under one. nil: the helper's own message says it.
    /// `setupLeft`: saving is off because the first set-up was left before Finish; the sentence says the answers are kept, beside a button that goes on.
    static func line(_ r: JSONValue, in l: Language = .current, setupLeft: Bool = false) -> (title: String, more: String?)? {
        func say(_ key: String) -> String { l.text(key, []) ?? key }
        let c = r["counts"], n = { (k: String) in Int(c?[k]?.double ?? 0) }
        switch r["state"]?.string {
        case "off" where setupLeft: return (say("Saving.offSetupLeft"), say("Settings.resumeDetail"))
        case "off": return (say("Helper.hist.off"), say(n("versions") + n("waiting") > 0 ? "Helper.hist.off.kept" : "Helper.hist.off.none"))
        case "paused": return (say("Helper.hist.paused"), nil)
        case "no_place": return (say("Helper.hist.noPlace"), nil)
        case "running": return (say("Helper.hist.running"), nil)
        case "waiting":
            guard let w = r["waitingFor"], w != .null else { return r["message"]?.string.map { $0 == "Nothing saved yet." } == false ? nil : (say("Helper.hist.nothingYet"), nil) }
            // The English of the helper also has the figure or the name, so an English reader gets that.
            guard !l.code.hasPrefix("en"), let what = w["what"]?.string, let t = l.text("Helper.hist.wait.\(what)", []) else { return nil }
            return (t, nil)
        case "checked" where c != nil && n("items") == 0: return (say("Helper.hist.noChats"), nil)
        case "incomplete" where (r["problems"]?.items ?? []).isEmpty: return (say("Helper.hist.incomplete"), nil)
        default: return nil
        }
    }
    static func left(_ x: JSONValue) -> String {
        let sent = x.words("text") ?? ""; guard let why = x["why"]?.string, let n = x["count"]?.double else { return sent }
        return Language.current.text("Helper.hist.left.\(why)", why == "kept" ? [] : [Int(n)]) ?? sent
    }
}
