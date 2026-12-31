import Foundation
import HelperCore

/// One row per thing, for `show <topic>`.
extension Say {
    /// `macs`: the names of the Macs, by id.
    static func account(_ a: AccountUsage, past: Date?, macs: [String: String] = [:]) -> String {
        func names(_ ids: [String]) -> String { ids.map { macs[$0] ?? $0 }.joined(separator: ", ") }
        var t = "\(a.provider.title) \(quote(a.displayName, max: 64)): \(limits(a, now: past ?? Date()))"
        if past == nil, !t.contains("paid credits.") { t += paid(a) }
        if past == nil, a.ordinaryUsageAllowed == nil, a.limits.state == .live { t += permission(a) }
        if past == nil { for x in a.forecasts { if let e = x.earliest, let w = a.limits.value?.first(where: { $0.id == x.windowID }) { t += " \(name(w.title, max: 40)) may run out " + (x.latest.map { e <= Date() ? "by \(clock($0))" : "\(clock(e)) to \(clock($0))" } ?? "from \(clock(e))") + "." } } }
        t += a.signedInOn.isEmpty ? " Not signed in anywhere now." : " On \(names(a.signedInOn))."
        if !Accounts.isBlank(a), let again = a.signInAgainOn, !again.isEmpty { t += " \(a.provider.title) needs signing in again on \(names(again))." }
        if past == nil {
            for c in a.cases ?? [] { t += unused(c, a) }
            var unclear: [String] = []          // the same reason for every limit is said once
            for p in a.paces ?? [] {
                guard let share = p.share, let w = a.limits.value?.first(where: { $0.id == p.windowID }) else { continue }
                if share.why == nil { t += " \(name(w.title, max: 40)) " + attribution(share) } else if case let s = " " + attribution(share), !unclear.contains(s) { unclear.append(s) }
            }
            t += unclear.joined()
        }
        return t
    }
    /// What will be lost at a reset if work goes on as it does now. A limit that is used up is a success, one that ends unused is the waste.
    private static func unused(_ c: UseCase, _ a: AccountUsage) -> String {
        guard c.code == .willExpire, let id = c.windowID, let lost = c.values["lost_pct"]?.double, let w = a.limits.value?.first(where: { $0.id == id }), let end = w.resetsAt else { return "" }
        return " \(name(w.title, max: 40)): about \(Int(lost.rounded()))% will go unused by \(clock(end))."
    }
    /// Which account to use first, so that least is lost. Those with nothing left are not named.
    static func order(_ cases: [UseCase], _ accounts: [AccountUsage]) -> [String] {
        cases.filter { $0.code == .accountOrder }.compactMap { c in
            guard case .array(let rows)? = c.values["accounts"] else { return nil }
            let left = rows.filter { $0["left_pct"]?.double.map { $0 > 0 } ?? true }.compactMap { r in accounts.first { $0.id == r["id"]?.string } }
            guard left.count > 1 else { return nil }
            return "\(left[0].provider.title): use \(quote(left[0].displayName, max: 64)) first, then \(left.dropFirst().prefix(5).map { quote($0.displayName, max: 64) }.joined(separator: ", ")), so that least goes unused. An estimate\(c.values["unsure"]?.bool == true ? ", and not all figures are known" : "")."
        }
    }
    static func attribution(_ share: LimitShare) -> String {
        if let why = share.why {
            let reason = switch why {
            case .oldReading: "no current reading"
            case .macAway: "a Mac hasn’t answered"
            case .countBehind: "the count is incomplete"
            case .unknownAccount: "some chats could belong to this account"
            case .changed: "plan, reset or time the limit filled unclear"
            case .notLearned: "no reliable fit from \(share.cleanWindows ?? 0) windows and \(share.cleanPairs ?? 0) shorter intervals"
            case .noPrice: "missing prices"
            case .withinDoubt: "within the estimate’s margin"
            case .unavailable: "comparison unavailable"
            }
            return "Other not known yet (\(reason))."
        }
        var line: String
        if let other = share.other { line = "Other ≈\(Int(other.middle.rounded())) points (\(Int(floor(other.low)))–\(Int(ceil(other.high))))." }
        else if let minimum = share.otherMinimum { line = "Other at least \(minimum) points." }
        else { return "The counted work explains the reading." }
        if let rise = share.quietRises?.last { line += " Rose while idle, \(clock(rise.from))–\(clock(rise.to))." }
        return line
    }
    static func driveLine(_ d: DriveInfo, on mac: String) -> String {
        var t = "\(drive(d)) on \(mac): \(free(d)) of \(Text.bytes(d.totalBytes)), "
        t += ((d.knownSpare ?? 0) < 0 ? "below its minimum of " : "minimum ") + Text.bytes(d.keepFreeBytes) + "."
        if d.readOnly != false { t += d.readOnly == true ? " Read-only." : " Write access unknown." }
        if let p = d.purpose { t += " For \(quote(p, max: 60))." }
        return t
    }
    /// A network drive can stay mounted long after it stopped answering, so the last check is said beside it.
    static func share(_ d: DriveInfo, on m: MacSnapshot) -> String {
        guard d.kind == .network else { return "" }
        guard let c = check(of: d, on: m), c.answer != .unknown else { return " Not known whether it answers." }
        return c.answer == .no ? " Mounted, but it did not answer \(age(c.at))." : " Answered \(age(c.at))."
    }
    static func network(_ n: NetworkInfo?) -> String {
        guard let n else { return "network not known." }
        let nas = n.unasReachable.map { $0 ? "answers" : "does not answer" } ?? "status unknown"
        let how = n.connection.flatMap { c in c.kind == .none || c.kind == .unknown ? nil : c.words + (c.since.map { " since \(clock($0))" } ?? "") } ?? name(n.interface, max: 20)
        return "\(n.online ? "online" : "offline") by \(how), system VPN \(n.vpnActive ? "on" : "off"), network drive \(nas)."
    }
    /// What the Mac is like for work, and why that matters only where it gets in the way.
    static func condition(_ c: MacCondition?, tools: [ToolVersion]? = nil) -> String {
        guard let c else { return "not known." }; var p: [String] = []
        for x in MacCondition.Part.allCases where x != .charging { if x == .lid, c.hasLid != true { continue }; p.append(MacCondition.words(x, c.word(x)) + (x == .power ? c.batteryPercent.map { ", battery \($0)%" } ?? "" : "") + (x == .displays || c.word(x) == nil ? "" : c.since?[x.rawValue].map { " since \(clock($0))" } ?? "")) }
        if let w = c.weakCharge { p.append("battery falling while plugged in, \(w.from)% to \(w.to)% since \(clock(w.since))") }
        p.append(c.restartedAt.map { "last restart \(clock($0))" } ?? "last restart not known")
        let made = (tools ?? []).filter { !$0.isUnknown && ($0.product == AgentTools.xcode && $0.selected != false || $0.product == AgentTools.simulator) }.prefix(6)
        if !made.isEmpty { p.append(made.map { "\(name($0.title, max: 30)) \(name($0.words, max: 40))" }.joined(separator: ", ")) }
        if let u = c.macUpdate { p.append("\(name(u, max: 40)) is ready to install") }
        let first = p.map { $0.hasPrefix("macOS") ? $0 : $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: ". ")
        return first + "." + c.concerns.sorted { $0.key < $1.key }.map { " " + $0.value }.joined()
    }
    static func phase(_ s: StoreStatus) -> String {
        let done = s.progress.map { " \(Int($0 * 100))%" } ?? ""
        switch s.phase { case .original: return "in its original place"; case .copying: return "copying" + done; case .verifying: return "checking" + done
        case .switched: return "moved" + (s.rootID.map { " to \($0)" } ?? ""); case .away: return "its drive is away"; case .needsAttention: return "needs attention" }
    }
    static func store(_ s: StoreStatus, prefix: String) -> String {
        let size = s.isUncounted ? "size unknown" : Text.bytes(s.bytes)
        return trim("\(prefix)\(s.spec.title), \(size): " + (s.phase == .original && !s.message.isEmpty ? "" : phase(s) + ". ") + short(s.message, 220))
    }
    private static func ended(_ what: String, _ at: Date?) -> String { at.map { "Last finished \(age($0)). " } ?? "No \(what) has finished yet. " }
    private static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }
    static func sync(_ y: SyncStatus, macs: [String: String] = [:]) -> [String] {
        [(y.running ? "Syncing now. " : "") + ended("sync", y.lastFinished) + short(y.message, 220)].map(trim) + y.perPeer.map { p in
            var t = "\(macs[p.id] ?? p.id): \(p.reachable ? "reachable" : "not reachable"), \(p.lastSynced == nil ? "not synced yet" : "last synced \(age(p.lastSynced))"), \(n(p.filesMoved, "file"))"
            if p.conflicts > 0 { t += ", \(n(p.conflicts, "conflict")) kept as two copies" }
            return t + "." + (p.error.map { " " + Text.safe($0, max: 120) } ?? "")
        }
    }
    /// While the first save runs, "Saving now." stands alone: "Nothing saved yet." beside rows of saved chats read as a contradiction (install run, 30 December 2026).
    static func backup(_ b: BackupStatus) -> [String] {
        [(b.running ? "Saving now. " : "") + (b.lastFinished.map { "Last saved \(age($0)). " } ?? (b.running ? "" : "Nothing saved yet. ")) + (b.message == BackupStatus.stoppedWords ? "Saving is off." : b.isPaused ? "Saving is paused." : b.lastFinished == nil && b.message == "Nothing saved yet." ? "" : short(b.message, 220))].map(trim) + b.sources.map { x in
            "\(Text.safe(x.title, max: 40)): \(x.saved) of \(x.found) saved, \(x.skipped) skipped." + (x.error.map { " " + Text.safe($0, max: 120) } ?? "")
        }
    }
}
