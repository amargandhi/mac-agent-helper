import Foundation
import Testing
import HelperCore
@testable import AppUI

/// How the Macs reach each other, as the Connections page says it.
@MainActor struct ConnectionsTests {
    private let now = Date()
    private func mac(_ s: Freshness, _ change: (inout MacSnapshot) -> Void = { _ in }) -> MacSnapshot { var m = MacSnapshot(id: "mini", title: "mini", takenAt: now.addingTimeInterval(-7200), state: s); change(&m); return m }
    private func note(_ age: Double) -> MailSeen { MailSeen(note: MailNote(at: now.addingTimeInterval(-age)), arrived: now) }

    /// Directly at home, then over Tailscale, then by its note, then when it was last heard.
    @Test func eachMacHasTheWayThatIsTrueNow() {
        #expect(ConnectWords.way(mac(.live), now: now) == ConnectWords.home)
        #expect(ConnectWords.way(mac(.live) { $0.way = MacWay(.tailscale, since: self.now) }, now: now) == say("Tailscale.way"))
        let away = say("Connect.way.away", When.at(now.addingTimeInterval(-7200)))
        #expect(ConnectWords.way(mac(.lastKnown) { $0.mail = self.note(600) }, now: now) == say("Connect.way.note", When.at(now.addingTimeInterval(-600))))
        #expect(ConnectWords.way(mac(.lastKnown) { $0.mail = self.note(90_000) }, now: now) == away)      // an old note says nothing about now
        #expect(ConnectWords.way(mac(.lastKnown), now: now) == away && ConnectWords.away(nil) == say("Connect.way.never"))
    }
    /// With iCloud status off, or not known, an old note is no way to a Mac.
    @Test func aNoteCountsOnlyWhileNotesAreRead() {
        let m = mac(.lastKnown) { $0.mail = self.note(600) }
        #expect(ConnectWords.way(m, now: now, hasNotes: false) == say("Connect.way.away", When.at(now.addingTimeInterval(-7200))))
        var p = SettingsPreview.ready; p.live["mailbox"] = SettingsPreview.mailbox(.noDrive); let s = SettingsStore(model: .preview(.calm), preview: p)
        #expect(s.mailbox?.isShut == true && s.readsNotes == (s.mailbox?.on == true)); p.live["mailbox"] = nil; #expect(!SettingsStore(model: .preview(.calm), preview: p).readsNotes)
    }
    /// A list of Macs says what each is. How it was found stands in the tooltip.
    @Test func aMacsLineIsItsModel() {
        #expect(MacLook.model(SettingsPreview.mini) == "Mac mini"); #expect(MacLook.model(PeerSpec(id: "x", title: "X", hosts: ["x.local"])) == nil)
        #expect(MacLook.found(PeerSpec(id: "x", title: "X", hosts: ["x.local"])).hasPrefix(MacLook.line(PeerSpec(id: "x", title: "X", hosts: ["x.local"]))))
    }
    /// A text that is missing comes back as its key.
    @Test func everyStateHasWords() throws {
        for s in [MailboxReport.State.off, .starting, .waitingForApp, .noDrive, .notAllowed, .keyTrouble, .failed, .waitingForMacs, .ready] { let t = ConnectWords.mail(MailboxReport(on: true, state: s, everyMac: true, wrote: nil, macs: [])); #expect(!t.contains("Connect."), "\(s)") }
        for s in MailboxReport.Mac.State.allCases { #expect(!ConnectWords.mail(s).contains("Connect."), "\(s)") }
        for s in CarryState.allCases { let r = try Wire.decode(CarryReport.self, from: SettingsPreview.carry(s)), t = ConnectWords.carry(r); #expect(!t.contains("Carry."), "\(s)"); if [.sending, .held].contains(s) { #expect(t.contains("mini")) } }
        for w in CarryWait.allCases { #expect(!ConnectWords.wait(w, "mini").contains("Carry."), "\(w)") }
    }
    /// A Mac always has a name, so an emptied one is left alone. An account may go back to its first name.
    @Test func anEmptiedNameOfAMacIsNotSent() async {
        let s = SettingsStore(model: .preview(.calm), preview: .ready)
        #expect(await s.naming("mac", "mini").keep("") && s.naming("mac", "mini").key != s.naming("mac", "air").key)
    }
    /// The level from older versions is only offered where it is still in use.
    @Test func theOldLevelIsLeftOut() throws {
        var a = try #require(SettingsPreview.ready.report?.access); let old = AgentAccess.today.rawValue
        a.level = AgentAccess.manage.rawValue; #expect(!a.offered.contains { $0.id == old } && a.offered.count == a.levels.count { $0.id != old })
        a.level = old; #expect(!a.offered.contains { $0.id == old } && a.offered.count == 3)      // what holds from before is a line above the choices, never one of them
    }
    /// A drive has the name its owner gave it, also when chats are saved in a folder on it.
    @Test func aDriveHasOneName() {
        let d = PreviewData.drive("d1", "Shuttle", "Work SSD", .external, 2000, 424), r = StorageRoot(id: "ssd", title: "Shuttle", kind: .external, driveID: "d1", path: "/Volumes/Shuttle/AgentHelper")
        #expect(Place.all([r], [d]).map(\.title) == ["Work SSD"])
    }
    /// The helper's English line about the old folder is said in the reader's language, with the folder's name kept.
    @Test func theOldFolderIsSaidInTheReadersLanguage() {
        #expect(ConnectWords.earlier("Chats saved earlier stay in \"UNAS\".") == say("Connect.history.earlier", "“UNAS”") && ConnectWords.earlier("Chats saved earlier stay in “UNAS”.") == say("Connect.history.earlier", "“UNAS”") && ConnectWords.earlier("x") == "x" && ConnectWords.earlier(nil) == nil)
    }
}
