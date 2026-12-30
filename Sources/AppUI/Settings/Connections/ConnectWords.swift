import Foundation
import HelperCore

/// How a person's Macs reach each other, in words. Every state of the notes and of the chats on their way home has one.
enum ConnectWords {
    static let tab = say("Connect.tab"), ways = say("Connect.ways"), home = say("Connect.way.home"), homeTitle = say("Connect.home.title"), homeOn = say("Connect.home.on"), homeNone = say("Connect.home.none")
    static let mail = say("Connect.mail.title"), mailAbout = say("Connect.mail.about"), openICloud = say("Connect.mail.openICloud"), newKey = say("Connect.mail.newKey"), newKeyAsk = say("Connect.mail.newKey.ask"), newKeyBody = say("Connect.mail.newKey.body")
    static let coloursAsk = say("Connect.colours.ask")
    static let carry = say("Carry.title"), carryAbout = say("Carry.about"), through = say("Carry.through"), limit = say("Carry.limit"), noLimit = say("Carry.limit.none"), spool = say("Carry.spool"), guests = say("Carry.guests"), send = say("Carry.send"), stop = say("Carry.stop")

    /// The helper's line about the folder used before, in the reader's language. The name in it is all that is needed.
    static func earlier(_ s: String?) -> String? {
        guard let s, let a = s.firstIndex(where: { "\"“".contains($0) }), let b = s.lastIndex(where: { "\"”".contains($0) }), a < b else { return s }
        let name = String(s[s.index(after: a)..<b]), l = Locale(identifier: Language.current.code)
        return say("Connect.history.earlier", (l.quotationBeginDelimiter ?? "“") + name + (l.quotationEndDelimiter ?? "”"))
    }
    /// In a line of its own a short state needs no full stop.
    static func plain(_ s: String) -> String { let t = s.hasSuffix(".") || s.hasSuffix("。") ? String(s.dropLast()) : s; return t.contains(". ") || t.contains("。") || t.count > 60 ? s : t }

    /// The way to a Mac now: at home, over Tailscale, by its note, or when it was last heard. `hasNotes`: iCloud status is on here, so a note is news and no leftover.
    static func way(_ m: MacSnapshot, now: Date = Date(), hasNotes: Bool = true) -> String {
        if m.state == .live { return m.way?.kind == .tailscale ? say("Tailscale.way") : home }
        if hasNotes, let n = m.mail, n.isCurrent(at: now) { return say("Connect.way.note", When.at(n.note.at)) }
        return away(m)
    }
    static func away(_ m: MacSnapshot?) -> String { m.flatMap { $0.takenAt.timeIntervalSince1970 > 0 ? say("Connect.way.away", When.at($0.takenAt)) : nil } ?? say("Connect.way.never") }

    static func mail(_ r: MailboxReport) -> String {
        switch r.state {
        case .off: mailAbout
        case .starting: say("Connect.mail.starting")
        case .waitingForApp: say("Connect.mail.waiting_for_app")
        case .noDrive: say("Connect.mail.no_drive")
        case .notAllowed: say("Connect.mail.not_allowed")
        case .keyTrouble: say("Connect.mail.key_trouble")
        case .failed: say("Connect.mail.failed")
        case .waitingForMacs: say("Connect.mail.waiting_for_macs")
        case .ready: say("Connect.mail.ready", r.macs.count { $0.state == .ready })
        }
    }
    /// Notes are locked. Which Macs have to be at home once before theirs can be read here.
    static func lacksKey(_ r: MailboxReport) -> String? {
        guard r.on, [.ready, .waitingForMacs].contains(r.state) else { return nil }
        let names = r.macs.filter { $0.state == .needsKey }.map { SettingsWords.mac($0.title, max: 24) }
        return names.isEmpty ? nil : say("Connect.mail.needsKey", SettingsWords.list(names))
    }
    static func mail(_ s: MailboxReport.Mac.State) -> String {
        switch s {
        case .ready: say("Connect.mail.mac.ready")
        case .needsKey: say("Connect.mail.mac.needs_key")
        case .off: say("Connect.mail.mac.off")
        case .older: say("Connect.mail.mac.older")
        case .waiting: say("Connect.mail.mac.waiting")
        case .otherAccount: say("Connect.mail.mac.other_account")
        case .unreadable: say("Connect.mail.mac.unreadable")
        }
    }
    /// Under "Waiting for mini": when it was last tried, and that nobody has to do anything.
    static func tries(_ r: CarryReport) -> String? {
        guard r.state == .waiting, r.waitingFor?.what == CarryWait.macAway.rawValue else { return nil }
        return r.lastTry.map { say("Carry.tried", When.at($0)) } ?? say("Carry.triesAlone")
    }
    static func carry(_ r: CarryReport) -> String {
        let to = SettingsWords.mac(r.through?.title ?? "")
        return switch r.state {
        case .off: carryAbout
        case .notSaving: say("Carry.state.not_saving")
        case .home: say("Carry.state.home")
        case .done: say("Carry.state.done")
        case .left: say("Carry.state.left")
        case .sending: say("Carry.state.sending", to)
        case .held: say("Carry.state.held", to)
        case .waiting: r.waitingFor.flatMap { CarryWait(rawValue: $0.what) }.map { wait($0, to) } ?? say("Carry.state.left")
        }
    }
    static func wait(_ w: CarryWait, _ to: String) -> String {
        switch w {
        case .macAway: say("Carry.waitsFor", to)
        case .refused: say("Carry.wait.refused", to)
        case .notReady: say("Carry.wait.not_ready", to)
        case .oldVersion: say("Carry.wait.old_version", to)
        case .driveAway: say("Carry.wait.drive_away", to)
        case .carrierFull: say("Carry.wait.carrier_full", to)
        case .driveFull: say("Carry.wait.drive_full")
        case .hotspot: say("Carry.wait.hotspot")
        case .lowData: say("Carry.wait.low_data")
        case .battery: say("Carry.wait.battery")
        case .offline: say("Carry.wait.offline")
        case .busy: say("Carry.wait.busy")
        case .paused: say("Carry.wait.paused")
        case .stopped: say("Carry.wait.stopped")
        case .thisMacFull: say("Carry.wait.this_mac_full")
        case .failed: say("Carry.wait.failed")
        }
    }
}
