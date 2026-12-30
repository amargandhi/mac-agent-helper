import Foundation
import HelperCore

/// What the helper noted on every Mac, newest first, a day under its name.
struct ActivityPicture: Equatable {
    struct Event: Equatable, Identifiable {
        var id: String, line: String, time: String, macID: String, mac: String, code: String?, symbol: String?
        /// What happened, by its icon. An agent has the maker's own.
        var part: Part?, symbolName: String?, provider: Provider?
        /// Where a press leads.
        var place = Place.mac
        var spoken: String { PanelWords.join([line, mac, time]) }
    }
    enum Place: Equatable { case mac, account(String), limits, saved, now }
    struct Day: Equatable, Identifiable { var id: Date, title: String, events: [Event] }
    var span = RunDays.day, days: [Day] = [], note: String?, isReading = true, problem: String?
    var events: [Event] { days.flatMap(\.events) }

    init() {}
    @MainActor init(_ f: DashFacts?, days span: RunDays, mac: String?, reads: DashReads, folders: [String: String] = [:], now: Date) {
        guard let f else { return }
        // The daily look at models notes codes, not words. They are shown once their texts are written.
        let t = reads.events(span), read = t?.value ?? [], all = read.filter { !$0.text.hasPrefix("change_noted ") }, say = ActivitySaid(f, folders); self.span = span; problem = t?.problem; isReading = t == nil
        let macs = Dictionary(f.panel.fleet.macs.map { ($0.id, $0) }) { a, _ in a }, title = ChatRows.dayTitle(now: now)
        for e in all {
            let m = macs[e.mac], day = Calendar.current.startOfDay(for: e.at)
            var row = Event(id: e.id, line: say.line(e), time: PanelWords.clock(e.at), macID: e.mac, mac: f.panel.title(e.mac), code: m?.modelCode, symbol: m.map(PanelFacts.symbol)); say.look(e, &row)
            if days.last?.id == day { days[days.count - 1].events.append(row) } else { days.append(.init(id: day, title: title(day), events: [row])) }
        }
        if read.count >= 200 { note = DashWords.eventsCut }
    }
}

/// One line for one event, in the reader's language and with the names the app has: an account and a project are called what they are called everywhere else.
struct ActivitySaid {
    private var accounts: [String: String] = [:], addresses: [(String, String)] = [], folders: [String: String]
    @MainActor init(_ f: DashFacts, _ folders: [String: String]) {
        self.folders = folders; let all = f.panel.fleet.accounts; accounts = AccountNames.short(all)
        for a in all { for t in [a.email, a.displayName] { if let t, t.contains("@") { addresses.append((t.lowercased(), accounts[a.id] ?? a.provider.title)) } } }
    }
    func line(_ e: EventItem) -> String {
        if let s = e.said, let w = named(s).words() { return w }
        // An older helper sends words alone. They stay as they are, but nobody is called by an address.
        var t = Text.safe(e.text, max: 200); if let i = t.range(of: " Details: MacAgentHelper") { t = String(t[..<i.lowerBound]) }
        t = plain(t); return t.hasSuffix(".") && !t.dropLast().contains(". ") ? String(t.dropLast()) : t
    }
    /// "Claude Code" and "Codex CLI" are of the maker they begin with.
    private func maker(_ s: String) -> Provider? { Provider.allCases.first { s.hasPrefix($0.title) } }
    /// The names in the facts, as this app says them.
    private func named(_ s: Said) -> Said {
        var s = s
        s.values = s.values.enumerated().map { i, v in
            guard case .text(let t) = v else { return v }
            if t == "owner" { return .text(say("Helper.event.owner")) }
            if s.code.hasPrefix("event.limit.") { return .text(accounts[t] ?? t.split(separator: "/").first.flatMap { Provider(rawValue: String($0))?.title } ?? plain(t)) }
            if s.code.hasPrefix("event.agent."), i == 1 { return .text(folders[t] ?? t) }
            return .text(plain(t))
        }
        return s
    }
    /// An address gives way to the short name of its account, and one nobody knows goes.
    func plain(_ s: String) -> String {
        guard s.contains("@") else { return s }
        return s.split(separator: " ", omittingEmptySubsequences: false).compactMap { w -> String? in
            guard w.contains("@") else { return String(w) }
            let edge = CharacterSet(charactersIn: "“”\"'‘’(),.:;"), bare = String(w).trimmingCharacters(in: edge)
            guard let n = addresses.first(where: { $0.0 == bare.lowercased() })?.1 else { return nil }
            return w.replacingOccurrences(of: bare, with: n)
        }.joined(separator: " ")
    }
    func look(_ e: EventItem, _ r: inout ActivityPicture.Event) {
        let code = e.said?.code ?? "", first: String? = if case .text(let t)? = e.said?.values.first { t } else { nil }
        switch e.kind {
        case "agent": r.provider = maker(first ?? e.text); r.part = .agents
        case "report": r.provider = first.flatMap(maker); r.part = .agents
        case "drive": r.symbolName = Symbols.externalDrive
        case "storage", "storage-error": r.part = .storage
        case "hold": r.part = .awake
        case "limit": r.part = .limits; r.provider = first.flatMap { Provider(rawValue: String($0.prefix { $0 != "/" })) }; r.place = first.map { accounts[$0] != nil ? .account($0) : .limits } ?? .limits
        case "sync": r.part = .sync
        case "backup": r.part = .backups; r.place = .saved
        case "vpn": r.part = .vpnOff
        case "need": r.part = .requests; r.place = .now
        case "review": r.part = .reviews
        case "tools", "catalogue", "usage": r.part = .models
        case "setting", "owner", "setup", "helper", "update": r.part = .general
        case "refusal", "refusal-unknown", "blocked": r.symbolName = Symbols.keep
        default: r.part = code.hasPrefix("event.mac") || e.kind == "mac" ? nil : .activity
        }
    }
}
