import Foundation
import HelperCore

extension Hub {
    static let mailJobs = 8
    /// What this Mac would leave in its note now. Counts, codes and times only.
    func mailNote(_ m: MacSnapshot, now: Date = Date()) -> (note: MailNote, glance: Glance) {
        let g = Glance(m, room: Say.verdict(m).answer, why: [], sharesPerson: false, now: now); var n = MailNote(at: now)
        n.holds = g.promise; n.life = m.life?.state ?? .here; n.because = m.life?.because; n.mains = g.mains; n.battery = g.battery; n.net = g.net.flatMap { MailNote.Net(rawValue: $0.rawValue) }
        n.spareBytes = g.spareBytes; n.room = g.room
        if let a = m.awake, a.awake { n.awakeUntil = a.report?.until ?? a.modeUntil ?? a.holds.map(\.until).max() }
        if m.state == .live {
            let at = m.agents.filter { $0.isWorking || $0.load?.waiting != nil }; n.working = g.working
            n.jobs = at.sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }.prefix(Self.mailJobs).map { .init(tool: $0.tool, since: $0.startedAt, waiting: !$0.isWorking) }
        }
        for a in m.accounts where a.signedInOn.contains(m.id) && a.limits.state == .live {
            n.limits += (a.limits.value ?? []).filter { $0.extra != true && $0.isCurrent(at: now) }.map { w in .init(account: a.id, window: w.id, used: w.usedPercent.flatMap { $0.isFinite ? Int(min(max(0, $0), 100)) : nil }, resets: w.resetsAt) }
        }
        n.limits = Array(n.limits.prefix(48)); return (n, g)
    }
    func beatMail() async {
        guard let box = mailService else { return }
        let m = me(), (note, glance) = mailNote(m), live = Set(livePeers.map(\.id))
        // Nothing true can be said of this Mac before its first readings.
        guard m.state == .live else { let new = await box.notes(); if new != mails { mails = new }; return }
        _ = await box.beat(note, glance, live: live); let new = await box.notes(); if new != mails { mails = new }
    }
    func leaveMail(_ life: MacLife) async {
        guard let box = mailService else { return }; var (n, _) = mailNote(me()); n.life = life.state; n.because = life.because; await box.leaving(n)
    }
}

extension Router {
    /// `mailbox-word`: between helpers, over SSH only. It can carry the key, so it goes past the log of requests.
    func mailboxWord(_ args: Args, _ who: Who, _ peer: PeerInfo) async throws -> Answer {
        guard who.viaPeer != nil, peer.overSSH, let box = s.mailbox else { throw Self.unknownCommand("mailbox-word") }
        return Answer(req: "", data: try await box.heard(args))
    }
    func mailbox(_ args: Args) async throws -> Answer {
        guard let box = s.mailbox else { throw Failure(.notMet, "This helper has no iCloud mailbox. Nothing was changed.") }
        let r = await box.report(); return Answer(req: "", text: MailWords.lines(r).joined(separator: "\n"), data: Wire.value(r))
    }
    func mailboxSet(_ id: String, _ args: Args, _ who: Who) async throws -> Answer {
        guard let box = s.mailbox else { throw Failure(.notMet, "This helper has no iCloud mailbox. Nothing was changed.") }
        let every = try args.flag("every_mac") ?? false
        switch args["action"]?.string {
        case "on": try await box.set(on: true, everyMac: every)
        case "off": try await box.set(on: false, everyMac: false)
        case "new-key": try await box.newKey()
        default: throw Failure(.usage, "Use mailbox show, on, off or new-key. Nothing was changed.", fix: "MacAgentHelper mailbox --help")
        }
        await hub.log("setting", MailWords.done(args["action"]?.string ?? "")); await hub.beatMail()
        let r = await box.report(); return Answer(req: id, text: MailWords.lines(r).joined(separator: "\n"), data: Wire.value(r))
    }
}

/// For the command. The app has its own words for the same codes.
enum MailWords {
    static func done(_ action: String) -> String { switch action { case "on": "iCloud mailbox turned on."; case "off": "iCloud mailbox turned off."; default: "New iCloud mailbox key made." } }
    static func lines(_ r: MailboxReport, now: Date = Date()) -> [String] {
        let top = switch r.state {
        case .off: "iCloud mailbox: off."
        case .starting: "iCloud mailbox: starting, first try in progress."
        case .waitingForApp: "iCloud mailbox: Mac Agent Helper is closed; open it on this Mac."
        case .noDrive: "iCloud mailbox: iCloud Drive is off on this Mac."
        case .notAllowed: "iCloud mailbox: macOS does not let Mac Agent Helper use iCloud Drive."
        case .keyTrouble: "iCloud mailbox: could not read the key from Keychain."
        case .failed: "iCloud mailbox: could not write the last note; will try again on its own."
        case .waitingForMacs: "iCloud mailbox: on, no note from another Mac yet."
        case .ready: "iCloud mailbox: on."
        }
        return [top] + (r.on ? r.macs.map { "\(Text.safe($0.title, max: 30)): \(line($0, now: now))" } : [])
    }
    static func line(_ m: MailboxReport.Mac, now: Date) -> String {
        let why = switch m.state {
        case .ready: ""
        case .needsKey: "needs to connect to this Mac once to share the key."
        case .off: "iCloud mailbox is off on that Mac."
        case .older: "needs a newer version of Mac Agent Helper."
        case .waiting: "no note yet."
        case .otherAccount: "uses a different Apple Account, so its notes do not arrive here."
        case .unreadable: "latest note could not be read."
        }
        guard let s = m.seen else { return why }
        return (why.isEmpty ? "" : why + " ") + note(s, now: now)
    }
    /// One line: when, and what a job needs to know.
    static func note(_ s: MailSeen, now: Date) -> String {
        let n = s.note; var p: [String] = []
        switch n.life { case .asleep: p.append("asleep"); case .off: p.append("off"); case .signedOut: p.append("logged out"); case .here: if !s.isCurrent(at: now) { p.append("may be out of date") }; case .unknown: break }
        if let m = n.mains { p.append(m ? "mains" : "battery" + (n.battery.map { " \($0)%" } ?? "")) }
        if n.net == .hotspot { p.append("hotspot") }
        if let b = n.spareBytes { p.append("\(Text.bytes(b)) spare") }
        if let r = n.room { p.append("room \(r.word.lowercased())") }
        if let w = n.working { p.append("\(w) working") }
        if let u = n.awakeUntil, u > now { p.append("awake until \(Say.clock(u, now: now))") }
        return "note from \(Say.clock(n.at, now: now))" + (p.isEmpty ? "." : ": " + p.joined(separator: ", ") + ".")
    }
}
