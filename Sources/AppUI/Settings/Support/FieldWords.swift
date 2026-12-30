import Foundation
import HelperCore

/// The names and notes of every choice in the reader's language. The helper sends them in English with an id, so `MacAgentHelper` reads the same everywhere.
/// One found on the Mac, such as a drive, a folder or a terminal, has no text here and keeps its own name.
extension SetupReport {
    func inWords(_ l: Language = .current) -> SetupReport {
        var r = self
        r.fields = fields.map { $0.inWords(l) }
        r.access.levels = access.levels.map { x in var x = x; x.title = l.text("Field.access.level.\(x.id)", []) ?? x.title; x.what = l.text("Field.access.level.\(x.id).note", []) ?? x.what; return x }
        return r
    }
}
extension SetupField {
    func inWords(_ l: Language = .current) -> SetupField {
        var f = self
        f.title = l.text("Field.\(id)", []) ?? title; f.what = l.text("Field.\(id).what", []) ?? what; f.unit = unit.map { l.text("Field.unit.\($0)", []) ?? $0 }
        if note == SetupFields.later { f.note = l.text("Field.later", []) }
        f.choices = choices?.map { c in
            if id == "history.place" { var c = c; c.title = DriveWords.title(c.title, l); return c }      // the note keeps its form: it says what kind of drive it is
            guard let v = c.value.string, v.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return c }
            let key = l.text("Field.\(id).\(v)", []) != nil ? "Field.\(id).\(v)" : "Field.kind.\(v)"; guard id.hasPrefix("history.data") || !key.hasPrefix("Field.kind") else { return c }
            var c = c; c.title = l.text(key, []) ?? c.title; c.note = c.note.map { l.text(key + ".note", []) ?? $0 }; return c
        }
        return f
    }
}
/// What the helper says of a drive or a folder: "external, 424 GB free", "New folder on Work SSD". The name and the size stay as they are.
enum DriveWords {
    static func title(_ s: String, _ l: Language = .current) -> String {
        if let m = s.wholeMatch(of: #/New folder on (.+)/#) { return l.text("Settings.place.new", [m.1]) ?? s }
        return s == "This Mac, AgentHistory" ? l.text("Settings.place.thisMac", []) ?? s : s
    }
    static func note(_ s: String, _ l: Language = .current) -> String {
        if let m = s.wholeMatch(of: #/(external|network), (.+) free/#) { return l.text(m.1 == "network" ? "Settings.place.networkFree" : "Settings.place.externalFree", [m.2]) ?? s }
        if let m = s.wholeMatch(of: #/(?:local|external|network), (\/.+)/#) { return String(m.1) }      // the symbol beside it says what kind it is
        return switch s { case "external, not connected", "network, not connected": l.text("Settings.place.away", []) ?? s; case "Same disk as your chats": l.text("Settings.place.sameDisk", []) ?? s; default: s }
    }
}
/// The VPN in the reader's language, from what the report says in codes. Whatever has no code stays as the helper sent it.
enum VPNSaid {
    static func state(_ r: JSONValue) -> String? { r["state"]?.string.flatMap(VPNReport.State.init(rawValue:))?.title ?? r.words("word") }
    static func covers(_ a: JSONValue, _ l: Language = .current) -> String? { a["id"]?.string.flatMap { l.text("Settings.vpn.covers.\($0)", []) } ?? a.words("covers") }
    static func traffic(_ now: String?, ifDown: String?, checked: String?, _ l: Language = .current) -> String? {
        switch now {
        case "off", "unconfirmed", "direct", "blocked": l.text("Settings.vpn.traffic.\(now!)", [])
        case "vpn": checked.flatMap { l.text("Settings.vpn.traffic.vpn", [$0]) }
        case "waiting": l.text(ifDown == "direct" ? "Settings.vpn.traffic.waitingThenDirect" : "Settings.vpn.traffic.waiting", [])
        default: nil
        }
    }
    static func traffic(_ r: JSONValue) -> String? { traffic(r["traffic"]?["now"]?.string, ifDown: r["ifDown"]?.string, checked: r["checkedAt"]?.date.map { When.at($0) }) ?? r["traffic"]?.words("text") }
    /// A site that somebody added by hand is only in the helper's own sentence, so that one is kept then.
    static func scope(_ r: JSONValue, _ l: Language = .current) -> String? {
        let said = r.words("scope", max: 240), byApp = r["by"] == "apps"; guard said?.contains("“") != true, let all = r[byApp ? "apps" : "vendors"]?.items else { return said }
        let names = all.filter { $0["chosen"]?.bool == true && $0["mayChoose"]?.bool != false }.compactMap { $0.words("title", max: 40) }
        return (names.isEmpty ? l.text(byApp ? "Settings.vpn.noApp" : "Settings.vpn.noProvider", []) : l.text(byApp ? "Settings.vpn.coversApps" : "Settings.vpn.coversProviders", [PanelWords.list(names)])) ?? said
    }
}
