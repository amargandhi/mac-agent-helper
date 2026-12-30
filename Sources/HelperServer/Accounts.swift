import Foundation
import HelperCore

/// One row per account, however many Macs use it.
enum Accounts {
    static func isBlank(_ a: AccountUsage) -> Bool { a.id.contains("/unnamed-") }

    static func merge(_ lists: [(mac: String, live: Bool, accounts: [AccountUsage])], names: [String: String]) -> [AccountUsage] {
        var rows: [AccountUsage] = [], blanks: [(mac: String, account: AccountUsage)] = []
        // Accounts the provider gave its own id for come first, so one it gave none for never takes their place.
        for known in [true, false] { for (mac, live, list) in lists { for var a in list where (a.native != nil) == known {
            a.paces = nil; a.cases = nil; a.idsOn = [mac: [a.id]]
            // A limit that has been reset since is no longer what was read, however short ago.
            if a.limits.state == .live, !live || a.limits.value?.contains(where: { $0.resetPassed() }) == true { a.limits.state = .lastKnown; a.forecasts = [] }
            if isBlank(a) { blanks.append((mac, a)); continue }
            guard let i = rows.firstIndex(where: { same($0, a) }) else {
                // Two Macs can give two accounts the same id when they share an email and a workspace name.
                // An old Codex or an old helper gives no id of its own. That could be either workspace, so it stays a line by itself.
                if rows.contains(where: { $0.id == a.id }) { a.id = a.native.map { "\(a.provider.rawValue)/\($0)" } ?? alone(a.id, a.provider) }
                rows.append(a); continue
            }
            rows[i] = join(rows[i], a)
        } } }
        // One Mac may not have said which workspace. Its email settles it, but only when neither has an id and that leaves a single choice.
        for i in rows.indices.reversed() where rows[i].native == nil && rows[i].email != nil && blankText(rows[i].organisation) {
            let near = rows.indices.filter { $0 != i && rows[$0].provider == rows[i].provider && mail(rows[$0]) == mail(rows[i]) }
            if near.count == 1, rows[near[0]].native == nil { rows[near[0]] = join(rows[near[0]], rows[i], keepID: true); rows.remove(at: i) }
        }
        // Codex gives its own id only with an answer about limits, so a Mac that has not had one yet, or has an older Codex, shows the same account without it.
        // It is that account when its email and workspace are the same, and the limits it read do not say otherwise.
        for i in rows.indices.reversed() where rows[i].native == nil && mail(rows[i]) != nil && !isBlank(rows[i]) {
            let near = rows.indices.filter { $0 != i && rows[$0].native != nil && rows[$0].provider == rows[i].provider && mail(rows[$0]) == mail(rows[i]) && sameWorkspace(rows[$0], rows[i]) }
            let fits = near.filter { let e = evidence(rows[$0], rows[i]); return e == true || e == nil && near.count == 1 }
            if fits.count == 1 { rows[fits[0]] = join(rows[fits[0]], rows[i], keepID: true); rows.remove(at: i) }
        }
        // Two ids of one address whose week ends at the same minute and is as full are one allowance: the id was made another way on one of them.
        for i in rows.indices.reversed() where rows[i].native != nil && mail(rows[i]) != nil {
            let near = rows.indices.filter { $0 < i && rows[$0].provider == rows[i].provider && mail(rows[$0]) == mail(rows[i]) && sameWorkspace(rows[$0], rows[i]) && isOneWeek(rows[$0], rows[i]) }
            if near.count == 1 { rows[near[0]] = join(rows[near[0]], rows[i], keepID: true); rows.remove(at: i) }
        }
        // An older Antigravity gives figures without a name. A week that is reset at the same second as an account's is that account's: a week starts with the first request after the last one.
        blanks.removeAll { mac, b in
            guard b.provider == .antigravity, let ends = week(b) else { return false }
            let fits = rows.indices.filter { rows[$0].provider == .antigravity && week(rows[$0]).map { abs($0.timeIntervalSince(ends)) <= 2 } == true }; guard fits.count == 1 else { return false }
            var mine = b; mine.signedInOn = [mac]; rows[fits[0]] = join(rows[fits[0]], mine); return true
        }
        // A sign-in that stopped working is a note on the tool's accounts, not another account.
        for p in Provider.allCases {
            let mine = blanks.filter { $0.account.provider == p }, known = rows.indices.filter { rows[$0].provider == p }
            guard !mine.isEmpty else { continue }
            // Figures without an owner stay in that Mac's own details. Two Macs may share them or not, so no one line can speak for both.
            if known.isEmpty { let told = mine.filter { $0.account.limits.value != nil }, ends = told.compactMap { week($0.account) }
                var a = (told.first ?? mine[0]).account
                // Unless every Mac that gave figures speaks of the same week.
                if ends.count == told.count, let first = ends.first, ends.allSatisfy({ abs($0.timeIntervalSince(first)) <= 2 }) { a = told.map(\.account).max { ($0.limits.state == .live ? 1 : 0, $0.limits.at ?? .distantPast) < ($1.limits.state == .live ? 1 : 0, $1.limits.at ?? .distantPast) }!; a.signedInOn = told.map(\.mac).sorted() }
                else if a.limits.value != nil { a.limits = .unknown("Antigravity does not say whose limits these are. They are under each Mac.", source: a.limits.source); a.forecasts = [] }; if p != .antigravity { a.signInAgainOn = mine.map(\.mac) }; rows.append(a) }
            else if p != .antigravity, let first = known.first { rows[first].signInAgainOn = Array(Set(mine.map(\.mac))).sorted() }
        }
        // An estimate ends with the reading it was made from, with that limit's reset, and once its time has passed.
        let now = Date()
        for i in rows.indices { let r = rows[i]; rows[i].forecasts.removeAll { x in r.limits.state != .live || r.limits.value?.first { $0.id == x.windowID }?.isCurrent(at: now) != true || (x.latest ?? x.earliest).map { $0 <= now } == true } }
        let owned: [String?] = names.isEmpty ? Array(repeating: nil, count: rows.count) : nameIDs(rows).unique.map { keys in keys.lazy.compactMap { names[$0] }.first }
        for i in rows.indices { if let n = owned[i] { rows[i].displayName = n } }
        // Two different accounts can share a workspace name. Say which is which.
        let alike = Dictionary(grouping: rows.indices) { "\(rows[$0].provider.rawValue)/\(rows[$0].displayName.lowercased())" }.values.filter { $0.count > 1 }
        // Never by the Mac: one account can be on several, and they are shown beside it.
        for group in alike { for (n, i) in group.enumerated() where owned[i] == nil {
            let isMail = rows[i].displayName.contains("@"), who = isMail ? rows[i].organisation ?? rows[i].plan : mail(rows[i])
            if let who, group.filter({ (isMail ? rows[$0].organisation ?? rows[$0].plan : mail(rows[$0])) == who }).count == 1 { rows[i].displayName += " (\(Text.safe(who, max: 40)))" } else if n > 0 { rows[i].displayName += " \(n + 1)" }
        } }
        for i in rows.indices { let id = rows[i].id, on = rows[i].idsOn?.filter { $0.value != [id] }; rows[i].idsOn = on?.isEmpty == false ? on : nil }
        return rows
    }

    /// What the token counter must know to give each Mac's figures to the account on this list.
    static func aliases(_ list: [AccountUsage]) -> [UsageAlias]? {
        let all = list.flatMap { a in (a.idsOn ?? [:]).flatMap { mac, ids in ids.filter { $0 != a.id }.map { UsageAlias(mac: mac, id: $0, account: a.id) } } }.sorted { ($0.mac, $0.id) < ($1.mac, $1.id) }
        // Another account that goes by one of those ids is named too, so work that no Mac can be named for is given to neither.
        let twice = Set(all.map(\.id)), others = list.filter { twice.contains($0.id) }.map { UsageAlias(mac: "-", id: $0.id, account: $0.id) }
        return all.isEmpty ? nil : all + others
    }
    /// What this Mac calls the account.
    static func id(of a: AccountUsage, on mac: String) -> String { a.idsOn?[mac].flatMap { $0.contains(a.id) ? a.id : $0.first } ?? a.id }
    /// The same readings when the last check gave no answer, or was too long ago: no longer live, and nothing is worked out from them.
    static func dated(_ list: [AccountUsage], why: String?) -> [AccountUsage] {
        list.map { a in var a = a; a.paces = nil; a.cases = nil; guard a.limits.state == .live else { return a }; a.limits.state = .lastKnown; a.limits.why = a.limits.why ?? why; a.forecasts = []; return a }
    }
    /// Every id an account goes by on any Mac, its own first, and the one its line had while it stood by itself.
    static func ids(_ a: AccountUsage) -> [String] {
        var out: [String] = []; let all = [a.id] + (a.idsOn ?? [:]).values.joined().sorted(); for i in all + all.map({ alone($0, a.provider) }) where !out.contains(i) { out.append(i) }; return out
    }
    /// A local id (and its old standalone form) may belong to two different rows.
    /// Only the provider's own id can then carry a name between Macs.
    static func nameIDs(_ rows: [AccountUsage]) -> (unique: [[String]], shared: Set<String>) {
        var seen: Set<String> = [], shared: Set<String> = []
        let groups = rows.map { a in
            var keys = ids(a)
            if let native = a.native {
                let key = "\(a.provider.rawValue)/\(native)"
                if !keys.contains(key) { keys.append(key) }
            }
            for key in keys where !seen.insert(key).inserted { shared.insert(key) }
            return keys
        }
        return (shared.isEmpty ? groups : groups.map { $0.filter { !shared.contains($0) } }, shared)
    }
    private static func alone(_ id: String, _ p: Provider) -> String { "\(p.rawValue)/\(Text.shortHash(id + "|no id"))" }
    private static func sameWorkspace(_ a: AccountUsage, _ b: AccountUsage) -> Bool { blankText(a.organisation) || blankText(b.organisation) || a.organisation?.lowercased() == b.organisation?.lowercased() }
    /// What the limits say of two readings being of one allowance. A limit starts at its first use, so two accounts do not reset at one moment. nil: nothing to go by.
    private static func evidence(_ a: AccountUsage, _ b: AccountUsage) -> Bool? {
        var same: Bool?
        for x in a.limits.value ?? [] { guard let y = b.limits.value?.first(where: { $0.id == x.id }), x.usedPercent != 0, y.usedPercent != 0 else { continue }     // one that is not used yet always ends a whole period from now
            if let r = x.resetsAt, let s = y.resetsAt, r > Date(), s > Date() { if abs(r.timeIntervalSince(s)) > 600 { return false }; same = true; continue }
            guard x.resetsAt == nil, y.resetsAt == nil, let p = x.usedPercent, let q = y.usedPercent, let t = x.readAt ?? a.limits.at, let u = y.readAt ?? b.limits.at, abs(t.timeIntervalSince(u)) < 3600 else { continue }
            if abs(p - q) > 5 { return false }
        }
        return same
    }
    private static func isOneWeek(_ a: AccountUsage, _ b: AccountUsage) -> Bool {
        func week(_ a: AccountUsage) -> LimitWindow? { a.limits.value?.first { $0.id == "week" && $0.extra != true && ($0.usedPercent ?? 0) > 0 && ($0.resetsAt ?? .distantPast) > Date() } }
        guard evidence(a, b) == true, let x = week(a), let y = week(b), let t = x.readAt ?? a.limits.at, let u = y.readAt ?? b.limits.at, abs(t.timeIntervalSince(u)) < 7200 else { return false }
        return abs(x.resetsAt!.timeIntervalSince(y.resetsAt!)) <= 120 && abs(x.usedPercent! - y.usedPercent!) <= 5
    }
    private static func week(_ a: AccountUsage) -> Date? { a.limits.value?.first { $0.id == "week" }?.resetsAt }
    private static func mail(_ a: AccountUsage) -> String? { a.email?.trimmingCharacters(in: .whitespaces).lowercased() }
    private static func blankText(_ s: String?) -> Bool { s?.trimmingCharacters(in: .whitespaces).isEmpty ?? true }
    /// The provider's own id decides when either has one. One email can hold a personal and a team workspace with limits of their own.
    /// Without one, the id is a hash of email and workspace, so it is the same on every Mac. Capitals in the email do not make a second account.
    private static func same(_ a: AccountUsage, _ b: AccountUsage) -> Bool {
        if a.native != nil || b.native != nil { return a.native == b.native }
        if a.id == b.id || a.idsOn?.values.contains(where: { $0.contains(b.id) }) == true { return true }
        guard a.provider == b.provider, let m = mail(a), m == mail(b), !blankText(a.organisation) else { return false }
        return a.organisation?.lowercased() == b.organisation?.lowercased()
    }
    /// The newest current reading wins, then the newest old one. It is one allowance seen from two Macs, so the figures are never added up.
    /// What the provider said about going on has a time of its own: the newest answer counts, whichever Mac has the newest figures.
    private static func join(_ old: AccountUsage, _ new: AccountUsage, keepID: Bool = false) -> AccountUsage {
        func rank(_ a: AccountUsage) -> (Int, Date) { (a.limits.value == nil ? 0 : a.limits.state == .live ? 2 : 1, a.limits.at ?? .distantPast) }
        let newer = rank(new) > rank(old), other = newer ? old : new
        var m = newer ? new : old
        // A limit the last answer left out may have been read later on the other Mac.
        if let at = m.limits.at, let theirs = other.limits.value, let read = other.limits.at, var w = m.limits.value {
            for i in w.indices { if let mine = w[i].readAt, let x = theirs.first(where: { $0.id == w[i].id }), x.usedPercent != nil, (x.readAt ?? read) > mine { w[i] = x; w[i].readAt = min(x.readAt ?? read, at) } }
            // One it does not have at all has not gone away either. The same rule as for two answers on one Mac.
            for x in theirs where !w.contains(where: { $0.id == x.id }) && x.usedPercent != nil && !x.resetPassed() {
                let t = min(x.readAt ?? read, at); guard Date().timeIntervalSince(t) < 86400 else { continue }; var x = x; x.readAt = t; w.append(x)
            }
            m.limits.value = w
        }
        // An older version gives no time for it: then it is from the figures' own time.
        func said(_ x: AccountUsage) -> Date { x.permissionAt ?? (x.ordinaryUsageAllowed == nil ? nil : x.limits.at) ?? .distantPast }
        let a = said(old), b = said(new)
        m.permissionAt = max(a, b) == .distantPast ? nil : max(a, b); m.native = old.native ?? new.native
        m.ordinaryUsageAllowed = a == b ? (old.ordinaryUsageAllowed == new.ordinaryUsageAllowed ? old.ordinaryUsageAllowed : [old, new].contains { $0.ordinaryUsageAllowed == false } ? false : nil) : a > b ? old.ordinaryUsageAllowed : new.ordinaryUsageAllowed
        m.idsOn = (old.idsOn ?? [:]).merging(new.idsOn ?? [:]) { Array(Set($0 + $1)).sorted() }
        m.id = old.id; m.displayName = old.displayName; m.shade = AccountShade.first(old.shade, new.shade)
        m.signedInOn = Array(Set(old.signedInOn + new.signedInOn)).sorted()
        m.email = old.email ?? new.email; m.organisation = old.organisation ?? new.organisation; m.plan = m.plan ?? old.plan ?? new.plan; if m.provider != .codex { m.paidAfterLimit = m.paidAfterLimit ?? old.paidAfterLimit ?? new.paidAfterLimit }
        return m
    }
}
