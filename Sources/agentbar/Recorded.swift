import Foundation
import HelperCore

struct Recorded {
    var snapshot: FleetSnapshot
    var now: Date

    func answer(_ request: Request) -> Answer {
        let args = request.args
        let topic = request.verb == "vpn-state" ? "vpn" : request.verb == "show" ? args["topic"]?.string ?? "now" : request.verb
        if ["usage", "usage-year", "usage-page"].contains(request.verb) {
            return Answer(req: request.id, outcome: .partial, text: "Token counts and costs are unknown. Open Mac Agent Helper to check them.")
        }
        if ["run-facts", "run-summary", "run-line", "run-words", "job-card", "run-page", "look", "rules", "outages"].contains(request.verb) { return Answer(req: request.id, outcome: .partial, text: "Unknown. What agents did needs the live helper.") }
        // What could be chosen, and what runs now, need the live helper.
        // Which Macs there are and what is left of each limit is recorded. Past chats are not.
        if topic == "review" {
            var a = request; a.verb = "show"; a.args = ["topic": "fleet"]; var out = answer(a); out.text = "Past chats need the live helper, so there is no review. This is only what was recorded of the Macs and accounts.\n" + out.text; out.data = nil; return out
        }
        guard Self.topics.contains(topic), request.verb != "awake" || Set(args.keys).isDisjoint(with: ["choices", "sleeps", "find", "folder"]), request.verb != "history", args["saved"]?.bool != true else {          // those are about copies of chats
            return Answer(req: request.id, outcome: .partial, text: "Unknown. This information needs the live helper.")
        }
        if let at = args["at"]?.string {
            return Answer(req: request.id, outcome: .partial, text: "\(Text.safe(at, max: 30)) is unknown. The recording cannot answer for a past time.")
        }
        if args["session"] == nil, args["since"] != nil, topic != "history" {
            return Answer(req: request.id, outcome: .partial, text: "Unknown. The recording cannot answer for a period.")
        }
        let target = (args["mac"] ?? args["on"] ?? (topic == "macs" ? args["id"] : nil))?.string
        var selected: String?
        if let target, target != "all" {
            // The ID first, then the one Mac with that name, as the helper does it.
            let named = snapshot.macs.filter { $0.id == target }, titled = snapshot.macs.filter { $0.title.lowercased() == target.lowercased() }
            let found = named.isEmpty ? titled : named
            guard found.count < 2 else { return .failed(request.id, Failure(.ambiguous, "More than one recorded Mac is called \(quoted(target)).", fix: "Use a Mac ID from MacAgentHelper show macs --json.")) }
            selected = found.first?.id ?? target
        }
        var macs = snapshot.macs.filter { selected == nil || selected == $0.id }
        let localOnly = topic == "snapshot" && args["scope"] != "fleet" || ["vpn", "vpn-state"].contains(request.verb)
        if localOnly && target == nil {
            macs = macs.filter { $0.id == snapshot.me }
        }
        var result = RecordedRows(now: now)
        guard let first = macs.first else {
            return Answer(req: request.id, outcome: .partial, text: "Unknown. No such Mac in the recording.")
        }
        let summary = topic == "now"
        var data: JSONValue?
        var note: String?
        let id = topic == "macs" ? nil : args["id"]?.string
        let matches: (String) -> Bool = { id == nil || $0 == id }
        do {
            switch topic {
            case "snapshot":
                var copy = snapshot
                copy.macs = macs.map { mac in
                    var m = mac
                    if m.state == .live { m.state = .lastKnown }
                    m.accounts = recordedAccounts(m.accounts)
                    m.needs = m.needs.map(bare)
                    if let holds = m.awake?.holds { m.awake?.holds = holds.map { var h = $0; h.reason = ""; return h } }
                    return m
                }
                copy.accounts = recordedAccounts(accounts(selected))
                copy.needs = copy.needs.map(bare)
                copy.events = copy.events.filter(shown)
                if let selected {
                    copy.me = selected
                    copy.needs = copy.needs.filter { $0.mac == selected }
                    copy.events = copy.events.filter { $0.mac == selected }
                }
                data = args["scope"] == "fleet" ? Wire.value(copy) : Wire.value(copy.macs[0])
                for m in macs { result.mac(m) }
            case "now", "fleet", "macs", "drives", "usage", "holds", "network", "state", "storage", "sync", "backup", "vpn", "fit", "find":
                for m in macs {
                    if summary || topic == "macs" || topic == "fleet" { result.mac(m) }
                    if summary || ["drives", "fit", "find"].contains(topic) {
                        result.drives(m, topic: topic, args: args)
                    }
                    if summary || topic == "holds" { result.holds(m, id: id) }
                    if ["network", "state", "storage", "sync", "backup", "vpn"].contains(topic) {
                        result.status(m, topic: topic, id: id)
                    }
                }
                if summary || topic == "usage" || topic == "fleet" {
                    let all = recordedAccounts(accounts(selected)), low = id?.lowercased()
                    let named = all.filter { $0.id == id }, titled = all.filter { $0.displayName.lowercased() == low }
                    if named.isEmpty, titled.count > 1 { return .failed(request.id, Failure(.ambiguous, "More than one recorded account is called \(quoted(id ?? "")).", fix: "Use an account ID from MacAgentHelper show limits --json.")) }
                    for account in id == nil ? all : named.isEmpty ? titled : named {
                        let source = macs.first { mac in mac.accounts.contains { $0.id == account.id } }
                        result.usage(account, at: source?.takenAt ?? first.takenAt, on: account.signedInOn.map { id in snapshot.macs.first { $0.id == id }?.title ?? id })
                    }
                }
                if topic == "fit" { note = "Only recorded disk space is available. Current fit is unknown." }
                if topic == "find" { note = "Only recorded drives were searched." }
            case "needs":
                let needs = snapshot.needs.isEmpty ? macs.flatMap(\.needs) : snapshot.needs
                for item in needs where matches(item.id) && item.clearedAt == nil {
                    guard let m = macs.first(where: { $0.id == item.mac }) else { continue }
                    result.add("need", item.id, at: m.takenAt, "\(quoted(m.title)) · \(quoted(item.id)), words not recorded", ["mac": .string(m.id)])
                }
            case "history":
                let since = args["since"]?.string.flatMap { try? seconds($0) }
                note = "Only recent events are recorded, so this may not be all of them."
                for item in snapshot.events where shown(item) && matches(item.id) && (selected == nil || item.mac == selected) {
                    if let since, now.timeIntervalSince(item.at) > Double(since) { continue }
                    result.add("event", item.id, at: item.at, "\(quoted(item.kind)) \(quoted(item.text))",
                               ["mac": .string(item.mac), "text": .string(Text.safe(item.text))])
                }
            case "awake":
                let mine = selected == nil ? macs.filter { $0.id == snapshot.me } : macs
                for m in mine { result.awake(m) }; data = mine.first?.awake?.report.map { Wire.value($0.redacted) }
            default: break
            }
        }
        if result.lines.isEmpty {
            result.lines.append("Recorded \(result.age(first.takenAt) / 60) min ago · No matching reading in the snapshot.")
        }
        if summary { result.worstFirst() }
        result.limitText(to: summary ? 650 : topic == "find" ? 1600 : 1300)
        if let note { result.lines.append(note) }
        return Answer(req: request.id, outcome: .partial, text: result.lines.joined(separator: "\n"),
                      facts: result.facts, data: data)
    }

    static let topics: Set = ["now", "fleet", "snapshot", "macs", "drives", "usage", "holds", "network", "state", "storage", "sync", "backup", "vpn", "fit", "find", "needs", "history", "awake"]
    /// An older recording can still hold words and references the helper no longer writes there.
    private func bare(_ n: NeedItem) -> NeedItem { var n = n; n.text = ""; n.ref = nil; return n }
    private func shown(_ e: EventItem) -> Bool { !["need", "report", "refusal", "owner"].contains(e.kind) && !e.text.hasPrefix("Owner's words:") }
    /// One allowance per account, whichever Macs it is on: the newest reading, and every Mac.
    private func accounts(_ mac: String?) -> [AccountUsage] {
        let rows = snapshot.accounts.isEmpty ? snapshot.macs.flatMap(\.accounts) : snapshot.accounts
        var out: [AccountUsage] = []
        for a in rows {
            guard let i = out.firstIndex(where: { $0.id == a.id }) else { out.append(a); continue }
            let on = out[i].signedInOn + a.signedInOn.filter { !out[i].signedInOn.contains($0) }
            if a.limits.value != nil, (a.limits.at ?? .distantPast) > (out[i].limits.at ?? .distantPast) { out[i] = a }
            out[i].signedInOn = on
        }
        guard let mac else { return out }
        let own = Set(snapshot.macs.first { $0.id == mac }?.accounts.map(\.id) ?? [])
        return out.filter { $0.signedInOn.contains(mac) || own.contains($0.id) }
    }

    func recordedAccounts(_ accounts: [AccountUsage]) -> [AccountUsage] {
        accounts.map { account in
            var copy = account
            copy.email = nil
            copy.forecasts = []                 // worked out from a rate that has stopped being known
            if copy.displayName.contains("@") { copy.displayName = copy.displayName.split(separator: "@").first.map(String.init) ?? copy.provider.title }
            if copy.limits.state == .live { copy.limits.state = .lastKnown }
            return copy
        }
    }
}

func quoted(_ value: String) -> String {
    let text = Text.safe(value).replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
    return "\"\(text)\""
}
