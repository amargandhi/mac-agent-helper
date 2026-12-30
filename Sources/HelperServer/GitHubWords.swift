import Foundation
import HelperCore

/// The words for what is known of GitHub. Names of repositories and accounts are only letters, digits, dots, dashes and underscores (`GitHubName`); a folder or branch is outside text and quoted.
extension Router {
    static func githubAnswer(_ macs: [GitHubMac], silent: [Silent], asked: (host: String?, name: String)?, alone: Bool, now: Date = Date()) -> Answer {
        let at = asked.map { ($0.host.map { $0 + "/" } ?? "") + $0.name }; var lines: [String] = []
        func title(_ id: String, _ t: String) -> String { Text.safe(t.isEmpty ? id : t, max: 30) }
        var lists: [GitHubRepo.Push: [GitHubMac]] = [:]
        if let at {
            for m in macs { lists[m.repos.first?.push ?? .unknown, default: []].append(m) }
            func names(_ p: GitHubRepo.Push) -> String? { lists[p].map { $0.map { title($0.id, $0.title) }.joined(separator: ", ") } }
            if !alone { lines.append(names(.yes).map { "Push to \(at) from: \($0)." } ?? names(.likely).map { "No sure way to push to \(at). Likely: \($0)." } ?? "No Mac is known to be able to push to \(at).")
                lines[0] += names(.unknown).map { " Not known: \($0)." } ?? "" }
            lines += macs.map { m in title(m.id, m.title) + old(m, now) + ": " + (m.repos.first.map { repoLine($0, m, now) } ?? noRepo(m, now)) }
        } else { lines += macs.flatMap { m in macLines(m, title(m.id, m.title) + old(m, now), now) } }
        lines += silent.map { x in x.isOlder ? "\(title(x.id, x.title)): its version cannot answer this. Update Mac Agent Helper there." : macs.contains { $0.id == x.id } ? "\(title(x.id, x.title)) did not answer. This is what it said last." : "\(title(x.id, x.title)) did not answer, so nothing is known of it." }
        // What the person has to do, once for each login.
        for m in macs { for l in m.logins where l.active { if let f = l.fix { lines.append("On \(title(m.id, m.title)), a person should run: \(f)") } } }
        if at == nil, !alone { lines.append("One repository: MacAgentHelper github OWNER/REPO") }
        var d: [String: JSONValue] = ["macs": Wire.value(macs), "silent": .array(silent.map { .object(["mac": .string($0.id), "why": .string($0.isOlder ? "older_version" : "no_reply")]) })]
        if let at { d["repo"] = .string(at); for p in [GitHubRepo.Push.yes, .likely, .no, .unknown] { d["push_" + p.rawValue] = .array((lists[p] ?? []).map { .string($0.id) }) } }
        let facts = macs.map { m -> Fact in
            var v: [String: JSONValue] = ["git": .string(m.git.rawValue), "gh": .string(m.gh.rawValue), "logins": .array(m.logins.filter(\.active).map { .object(["host": .string($0.host), "state": .string($0.state.rawValue), "fix": $0.fix.map { .string($0) } ?? .null]) })]
            if asked != nil { v["push"] = .string((m.repos.first?.push ?? .unknown).rawValue); v["why"] = (m.repos.first?.pushWhy).map { .string($0.rawValue) } ?? .null } else { let here = m.repos.filter { !$0.copies.isEmpty }; v["repos"] = .number(Double(here.count)); v["can_push"] = .number(Double(here.filter { $0.push == .yes }.count)) }
            return Fact(what: "github", id: m.id, state: m.saved == true ? .lastKnown : m.checkedAt.map { now.timeIntervalSince($0) < 26 * 3600 ? .live : .lastKnown } ?? .unknown, ageSeconds: Say.secs(m.checkedAt), src: "gh", why: m.why?.rawValue, values: v)
        }
        let isWhole = silent.isEmpty && macs.allSatisfy { $0.checkedAt != nil && $0.why == nil && $0.saved != true && !$0.repos.contains { $0.push == .unknown } } && (asked == nil || macs.allSatisfy { !$0.repos.isEmpty })
        return Answer(req: "", outcome: isWhole ? .complete : .partial, text: Say.fit(lines, tokens: 500, more: "Add --json for all of it."), facts: facts, data: .object(d))
    }
    private static func old(_ m: GitHubMac, _ now: Date) -> String { m.saved == true ? " (as it was\(m.readAt.map { " \(Say.clock($0, now: now))" } ?? ""))" : "" }

    static func because(_ w: GitHubWhy?) -> String {
        switch w {
        case .noGH: "gh is not installed there"
        case .oldGH: "gh there is too old"
        case .noLogin: "gh is not signed in there"
        case .loginStopped: "GitHub refuses its sign-in"
        case .loginExpired: "its sign-in has run out"
        case .offline: "GitHub did not answer"
        case .rateLimited: "GitHub’s limit for questions is used up"
        case .sso: "the organisation asks for its own sign-in (SSO)"
        case .noScope: "its sign-in may not write code"
        case .scopeUnknown: "GitHub does not say what that sign-in allows"
        case .archived: "the repository is archived"
        case .readOnly: "the account may only read"
        case .noAccess: "the account cannot see it, or it does not exist"
        case .otherLogin: "git uses another sign-in (not tested)"
        case .noCopy: "that Mac has no copy"
        case .notAsked: "GitHub was not asked"
        case .noGit: "git is not installed there"
        case .unknown, nil: "the reason is not known"
        }
    }
    static func repoLine(_ r: GitHubRepo, _ m: GitHubMac, _ now: Date) -> String {
        let who = r.account.flatMap { $0.isEmpty ? nil : $0 } ?? "the account", seen = (r.pushWhy == .loginStopped ? m.logins.first { $0.host == r.host && $0.active }?.at : r.at).map { " (\(Say.clock($0, now: now)))" } ?? ""
        var s = switch r.push {
        case .yes: "yes, as \(who)\(seen)."
        case .likely: "likely. \(who) can push\(seen), but \(because(r.pushWhy))."
        case .no: "no, \(because(r.pushWhy))\(r.pushWhy == .noLogin ? "" : seen)."
        case .unknown: "not known, \(because(r.pushWhy))."
        }
        if r.push == .unknown || r.push == .no, let w = r.way, w != .gh, r.pushWhy != .archived { s += w == .ssh ? " git uses an SSH key (not tested)." : " git uses another sign-in (not tested)." }
        if let n = r.nameNow { s += " On GitHub it is now \(n)." }
        let shown = r.copies.prefix(3).map(copyWords), more = r.copies.count - shown.count + (r.moreCopies ?? 0)
        if !shown.isEmpty { s += " " + shown.joined(separator: "; ") + (more > 0 ? "; +\(more) more copies" : "") + "." }
        if let n = r.commits, n > 0, r.copies.count > 1 || (r.elsewhere ?? 0) > 0 { s += " In all \(Say.n(n, "commit")) not pushed\((r.elsewhere ?? 0) > 0 ? ", \(r.elsewhere!) on \(r.elsewhere == 1 ? "another branch" : "other branches")" : "")." }
        return s
    }
    static func copyWords(_ c: GitHubRepo.Copy) -> String {
        if c.uncommitted == nil, c.unpushed == nil, c.branch == nil { return Say.quote(c.folder, max: 40) + " could not be read" }
        var p = [c.branch.map { "on \(Say.quote($0, max: 50))" } ?? "on no branch"]
        if let n = c.uncommitted { if n > 0 { p.append("\(Say.n(n, "file")) not committed") } } else { p.append("changes not read") }
        if let n = c.unpushed { if n > 0 { p.append("\(Say.n(n, "commit")) not pushed") } } else { p.append("commits not read") }
        if let n = c.notCompared { p.append("\(Say.n(n, "file")) not compared") }
        if c.uncommitted == 0, c.unpushed == 0, c.notCompared == nil { p.append("nothing open") }; return Say.quote(c.folder, max: 40) + " " + p.joined(separator: ", ")
    }
    private static func noRepo(_ m: GitHubMac, _ now: Date) -> String {
        if m.gh != .ready { return "not known, \(because(m.gh == .old ? .oldGH : m.gh == .unknown ? .notAsked : .noGH))." }; if let l = m.logins.first(where: { $0.active && $0.state != .works }) { return "\(l.state == .stopped ? "no" : "not known"), \(because(l.why))." }
        return m.logins.isEmpty && m.why == .noLogin ? "no, \(because(.noLogin))." : "not known, \(because(m.why ?? .notAsked))."
    }
    private static func macLines(_ m: GitHubMac, _ name: String, _ now: Date) -> [String] {
        var parts: [String] = []
        switch m.gh {
        case .absent: parts.append("gh is not installed")
        case .script: parts.append("gh is a script here, so it was not started")
        case .old: parts.append("gh is too old")
        case .unknown: parts.append(m.triedAt == nil ? "GitHub was not asked yet" : "gh gave no answer")
        case .ready:
            if m.logins.isEmpty { parts.append(m.why == .noLogin ? "gh is not signed in" : because(m.why)) }
            for l in m.logins {
                let who = "\(l.name.isEmpty ? "sign-in" : l.name) on \(l.host)", t = l.at.map { " (\(Say.clock($0, now: now)))" } ?? ""
                let state = switch l.state { case .works: "\(who) works\(t)"; case .stopped: "\(who) no longer works. \(because(.loginStopped))\(t)"; case .expired: "\(who) has run out\(t)"; case .unknown: "\(who) not known, \(because(l.why))" }
                parts.append(state + (l.active || m.logins.filter { $0.host == l.host }.count < 2 ? "" : ", not the one in use"))
            }
        }
        if m.git != .ready { parts.append(m.git == .absent ? "git is not installed" : "git could not be used") }
        var out = ["\(name): " + parts.joined(separator: "; ") + "."]
        let here = m.repos.filter { !$0.copies.isEmpty }
        if !here.isEmpty {
            func n(_ p: GitHubRepo.Push) -> Int { here.filter { $0.push == p }.count }
            out.append("  \(here.count == 1 ? "1 repository" : "\(here.count) repositories"): " + [(n(.yes), "can push to \(n(.yes))"), (n(.likely), "\(n(.likely)) likely"), (n(.no), "cannot push to \(n(.no))"), (n(.unknown), "\(n(.unknown)) not known")].filter { $0.0 > 0 }.map(\.1).joined(separator: ", ") + ".")
            let loose = here.filter(\.isLoose); if !loose.isEmpty { out.append("  Work not pushed in \(loose.count == 1 ? "1 repository" : "\(loose.count) repositories"): " + loose.prefix(3).map { r in "\(r.name) (\(Say.n(r.copies.reduce(0) { $0 + ($1.uncommitted ?? 0) }, "file")), \(Say.n(r.commits ?? 0, "commit"))\(r.copies.contains { $0.uncommitted == nil || $0.unpushed == nil } ? ", some not read" : ""))" }.joined(separator: ", ") + (loose.count > 3 ? ", +\(loose.count - 3) more" : "") + ".") }
        }
        if let n = m.noAddress { out.append("  \(n == 1 ? "1 repository has no GitHub address and is" : "\(n) repositories have no GitHub address and are") only on that Mac.") }
        if let l = m.notLooked { out.append("  Not checked: \(Say.n(l, "folder")) (on other drives, protected by macOS or not readable).") }
        return out
    }

    /// For `can`. No account and no repository is named: this goes into facts.json too.
    static func canGitHub(_ m: GitHubMac, now: Date = Date()) -> [CanCheck] {
        func made(_ id: String, _ a: CanCheck.Answer, _ why: String, _ next: String? = nil, _ at: Date? = nil) -> CanCheck { CanCheck("github", id, "GitHub sign-in" + (id == "github.com" || id == "login" ? "" : " on \(id)"), a, why, next: next, at: at ?? m.triedAt ?? now, from: "helper") }
        guard m.triedAt != nil else { return [.missing("github", nil, "GitHub was not asked yet.", next: "MacAgentHelper github", at: now, from: "helper")] }
        let uses = m.repos.contains { !$0.copies.isEmpty }
        guard m.gh == .ready else { return [uses ? made("login", .unknown, m.gh == .absent ? "gh is not installed, so it is not known which repositories this Mac can push to." : "gh could not be used, so it is not known which repositories this Mac can push to.") : .none("github", "GitHub sign-in", "No GitHub repository is known here.", from: "helper")] }
        let active = m.logins.filter(\.active)
        if active.isEmpty { return [m.why == .noLogin ? uses ? made("login", .no, "gh is not signed in.", "On this Mac, a person should run: gh auth login") : .none("github", "GitHub sign-in", "gh is not signed in, and no GitHub repository is known here.", from: "helper") : made("login", .unknown, "GitHub did not answer.", "MacAgentHelper github")] }
        return active.map { l in
            let t = l.at.map { " Asked \(Say.clock($0, now: now))." } ?? ""
            return switch l.state {
            case .works: made(l.host, .yes, "It works." + t, nil, l.at)
            case .stopped: made(l.host, .no, "GitHub refuses it." + t, "On this Mac, a person should run: \(l.fix ?? "gh auth login")", l.at)
            case .expired: made(l.host, .unknown, "It has run out, and gh renews it when it is next used." + t, l.fix, l.at)
            case .unknown: made(l.host, .unknown, because(l.why).prefix(1).uppercased() + because(l.why).dropFirst() + ".", "MacAgentHelper github", l.at)
            }
        }
    }

    /// Beside the room on each Mac: whether it can push to the repository. From what is known, nobody is asked again.
    func fitGitHub(_ text: String, one: Bool, _ rows: inout [(Int, String, Fact, Int)]) async throws -> [String] {
        guard let r = try Self.githubAsked(["repo": .string(text)]).repo else { return [] }; let c = await ctx.config.value; var lines: [String] = []
        for i in rows.indices {
            let id = rows[i].2.id, m = id == c.macID ? await github.known(id, c.macTitle) : await c.peers.first { $0.id == id }.asyncMap { await self.lastGitHub($0) }
            let x = m?.repos.first { GitHubDesk.isSame($0, r) }
            rows[i].2.values["push"] = .string((x?.push ?? .unknown).rawValue); rows[i].2.values["push_why"] = (x == nil ? GitHubWhy.notAsked : x?.pushWhy).map { .string($0.rawValue) } ?? .null
            lines.append("Push to \(r.name) from \(Text.safe(m?.title ?? id, max: 30)): " + (x.map { Self.repoLine($0, m!, Date()) } ?? "not known. Ask with MacAgentHelper github \(r.name)"))
        }
        return lines
    }
}
private extension Optional { func asyncMap<T>(_ f: (Wrapped) async -> T?) async -> T? { if let self { await f(self) } else { nil } } }
