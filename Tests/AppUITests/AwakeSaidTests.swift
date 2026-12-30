import Foundation
import Testing
import HelperCore
@testable import AppUI

struct AwakeSaidTests {
    private func reason(_ kind: String, _ title: String, quoted: Bool = false, by: String = "owner", until: Date? = nil) -> AwakeReason {
        AwakeReason(id: kind, kind: kind, title: title, quoted: quoted, by: by, proof: "owner", until: until, display: false, state: .active)
    }
    @Test func theLineComesFromTheStateAndNotFromTheEnglish() {
        #expect(AwakeSaid.word(.idle, [], sent: "Automatic") == PanelWords.automatic && AwakeSaid.word(.off, [], sent: "Off") == PanelWords.off)
        #expect(AwakeSaid.word(.active, [reason("timer", "Timer"), reason("always", "Always")], sent: "2 reasons") == say("Helper.awake.reasons", 2))
        #expect(AwakeSaid.word(.active, [reason("request", "iOS build", quoted: true)], sent: nil) == "“iOS build”")
        #expect(AwakeSaid.word(.active, [reason("request", "", quoted: true)], sent: nil) == say("Helper.awake.awake"))
        #expect(AwakeSaid.word(nil, [], sent: "Something new") == "Something new")
    }
    @Test func aReasonIsNamedByItsKind() {
        #expect(AwakeSaid.title(reason("automatic", "Codex working", by: "codex")) == say("Helper.awake.agent", "Codex"))
        #expect(AwakeSaid.title(reason("automatic", "Claude and Codex working", by: "agents")) == say("Helper.awake.agent", Figures.list(["Claude", "Codex"])))
        #expect(AwakeSaid.title(reason("session", "Until stopped")) == say("Helper.awake.untilStopped"))
        #expect(AwakeSaid.condition("above:40", sent: "Battery above 40%") == say("Helper.cond.above", "40%"))
        #expect(AwakeSaid.condition("drive:d1", sent: "Work SSD") == "Work SSD" && AwakeSaid.condition("moon:full", sent: "Full moon") == "Full moon")
        #expect(AwakeSaid.condition("usb:05ac", sent: "Desk key") == say("Helper.cond.usb", "Desk key") || AwakeSaid.condition("usb:05ac", sent: "Desk key") == "Desk key")
    }
    @Test func aPauseKeepsItsFigure() {
        let p = AwakePause(why: "battery", word: "Battery 19%", since: .now, clears: "Connect power, or charge to 25%.")
        #expect(AwakeSaid.word(p) == say("Helper.awake.pause.battery", "19%") && AwakeSaid.clears(p) == say("Helper.awake.clears.battery", "25%"))
        #expect(AwakeSaid.word(AwakePause(why: "new", word: "New reason", since: .now, clears: "")) == "New reason")
    }
    @Test func aNoteWithoutCodesStaysAsItWasSent() {
        #expect(AwakeSaid.note(nil, sent: "Old note.") == "Old note." && AwakeSaid.note([Said("awake.note.moon")], sent: "Old note.") == "Old note." && AwakeSaid.note([], sent: "Paused.") == nil)
    }
    /// Every code that the helper sends has its texts.
    @Test func everyCodeHasWords() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sent = try ["PowerEngine", "MacPower"].map { try String(contentsOf: root.appending(path: "Sources/PowerKit/\($0).swift"), encoding: .utf8) }.joined()
        let codes = sent.matches(of: #/Said\("(awake\.note\.[A-Za-z]+)"/#).map { String($0.1) } + ["unasked", "unconfirmed", "display"].map { "awake.problem." + $0 }
        #expect(Set(codes).count == 11)
        for c in codes { #expect(["en-GB", "zh-Hans", "ja"].allSatisfy { Language($0).text("Helper.\(c)", c.hasSuffix("offHeld") || c.hasSuffix("setAside") ? [2] : c.hasSuffix("batteryLow") ? ["9%"] : []) != nil }, "\(c)") }
    }
    @Test func savingIsSaidFromItsCodes() {
        #expect(HistorySaid.line(["state": "off", "counts": ["versions": 0, "waiting": 0]])?.more == say("Helper.hist.off.none") && HistorySaid.line(["state": "off", "counts": ["versions": 3]])?.more == say("Helper.hist.off.kept"))
        #expect(HistorySaid.line(["state": "waiting", "waitingFor": ["what": "power", "text": "Waiting for mains power."]], in: Language("ja"))?.title == Language("ja").text("Helper.hist.wait.power", []))
        #expect(HistorySaid.line(["state": "waiting", "waitingFor": ["what": "space", "text": "Drive full. 2 GB needed."]]) == nil)
        #expect(HistorySaid.line(["state": "waiting", "waitingFor": ["what": "moon", "text": "New."]], in: Language("ja")) == nil && HistorySaid.line(["state": "checked", "counts": ["items": 4]]) == nil)
        #expect(HistorySaid.left(["why": "shot", "text": "Sent.", "count": 2]) == say("Helper.hist.left.shot", 2) && HistorySaid.left(["why": "moon", "text": "Sent.", "count": 2]) == "Sent.")
        for why in ["private", "opaque", "shot", "too_big", "changing", "short", "t3_text", "no_drive", "older_check", "unreadable"] { #expect(Language("ja").text("Helper.hist.left.\(why)", [2])?.contains("2") == true, "\(why)") }
        for what in ["drive", "drive_unknown", "heat", "limit", "move", "power", "power_unknown", "quiet", "space", "this_mac_full", "wifi", "wifi_unknown"] { #expect(Language("zh-Hans").text("Helper.hist.wait.\(what)", []) != nil, "\(what)") }
    }
    @Test func aPriceIsMadeFromItsFigures() {
        let p = ModelPrice(from: Day("2026-10-01")!, rates: TokenRates(4, 20, 0.4), source: "", checked: Day("2026-10-01")!), s = PriceSaid.words(p)
        #expect(s.contains(say("Helper.price.in", "$4")) && s.contains(say("Helper.price.out", "$20")) && s.contains("$0.40") && s.contains("2026"))
    }
}
