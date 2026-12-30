import Foundation
import HelperCore

/// More made-up data, for the Macs and Accounts pages. Never used by the running app.
@MainActor enum PagesPreview {
    /// The NAS on a second Mac, and what is installed on two of the three.
    static func add(_ f: FleetSnapshot) -> FleetSnapshot {
        var f = f; guard f.macs.count > 2 else { return f }
        if let nas = f.macs[0].drives.first(where: { $0.kind == .network }), !f.macs[1].drives.contains(where: { $0.id == nas.id }) { f.macs[1].drives.append(nas) }
        func app(_ id: String, _ t: String, _ v: String, open: Bool = false) -> ToolVersion { .init(id: id, title: t, version: v, kind: .app, running: open) }
        func command(_ id: String, _ t: String, _ v: String) -> ToolVersion { .init(id: id, title: t, version: v, kind: .command) }
        let xcode = ToolVersion(id: AgentTools.xcode, title: "Xcode", version: "27.2", build: "27C47", kind: .developer, selected: true), swift = ToolVersion(id: AgentTools.swift, title: "Swift", version: "6.4", kind: .developer)
        f.macs[0].tools = [app("com.t3tools.t3code", "T3 Code", "0.9.4", open: true), app("com.anthropic.claudefordesktop", "Claude app", "1.1.7714", open: true), app("com.openai.codex", "Codex app", "26.1215.2"), command("claude", "Claude Code", "2.1.358"), command("codex", "Codex command", "0.171.0"), command("gh", "GitHub command", "2.94.0"),
                           xcode, .init(id: AgentTools.xcode + "#26.4", title: "Xcode", version: "26.4", build: "17E188", kind: .developer, selected: false), swift]
        f.macs[1].tools = [app("com.anthropic.claudefordesktop", "Claude app", "1.1.7714"), app("com.openai.codex", "Codex app", "26.1203.0"), command("claude", "Claude Code", "2.1.351"), command("codex", "Codex command", "0.171.0"), command("gh", "GitHub command", ""), xcode, swift]
        return BrandPreview.mix(f)
    }
    /// As many Macs as a page must be able to show: one, two, five, nine with long names, all well, all in full use.
    static func macs(_ f: FleetSnapshot, for p: DashPreview, _ now: Date) -> FleetSnapshot {
        var f = f; guard f.macs.count == 3, p.part == .compare else { return f }
        // No name of a real project, and a Mac that is said to have room has it.
        let names = ["Agent Helper": "Weather", "Film Cutter": "Recipes"], other = { (s: String?) in s.map { names[$0] ?? $0 } }
        for i in f.macs.indices {
            for k in f.macs[i].agents.indices { f.macs[i].agents[k].project = other(f.macs[i].agents[k].project) }
            for k in (f.macs[i].host?.readings?.leftBehind ?? []).indices { f.macs[i].host!.readings!.leftBehind![k].project = other(f.macs[i].host!.readings!.leftBehind![k].project) }
        }
        if let d = f.macs[1].drives.firstIndex(where: { $0.kind == .internal }) { f.macs[1].drives[d].freeBytes = 212_000_000_000; f.macs[1].drives[d].totalBytes = 494_000_000_000 }
        func more(_ id: String, _ title: String, _ model: String, _ code: String, like: Int, cpu: Double, free: Double, gb: Double, _ a: Room.Answer, agents: Int, live: Bool = true) -> MacSnapshot {
            var m = f.macs[like]; m.id = id; m.title = title; m.model = model; m.modelCode = code; m.needs = []; m.way = nil; m.here = nil; m.mail = nil; m.state = live ? .live : .lastKnown; m.takenAt = live ? now : now.addingTimeInterval(-26 * 3600)
            if m.host == nil { m.host = f.macs[1].host }; m.host?.cpuPercent = cpu; m.host?.readings?.memoryFreePercent = free; m.host?.readings?.gpuPercent = cpu / 2; m.host?.readings?.room = Room(answer: a, reasons: [], since: now); m.host?.readings?.leftBehind = []
            m.agents = Array((f.macs[1].agents + f.macs[0].agents).prefix(agents)); if let d = m.drives.firstIndex(where: { $0.kind == .internal }) { m.drives[d].freeBytes = Int64(gb * 1e9); m.drives[d].totalBytes = Int64((gb > 480 ? 1995 : 994) * 1e9) }
            if m.network == nil { m.network = f.macs[1].network }; return m
        }
        let air = more("air", "Air", "MacBook Air", "Mac16,12", like: 1, cpu: 6, free: 71, gb: 112, .yes, agents: 1)
        switch p {
        case .alone: f.macs = [f.macs[0]]
        case .two: f.macs = Array(f.macs.prefix(2))
        case .well: f.macs[2] = air
        case .busyAll: f.macs[2] = air; for i in 0..<3 { f.macs[i].host?.cpuPercent = [97, 88, 91][i]; f.macs[i].host?.readings?.memoryFreePercent = [4, 9, 6][i]; f.macs[i].host?.readings?.room = Room(answer: .no, reasons: [.init(what: "memory", text: "macOS says memory is critically short", said: Said("room.memory.critical"), severe: true)], since: now) }
        case .five, .nineMacs, .nineOpen:
            let long = p != .five
            f.macs += [more("studio", long ? "Edit Suite Mac Studio on the First Floor" : "Studio", "Mac Studio", "Mac15,14", like: 1, cpu: 71, free: 22, gb: 640, .tight, agents: 4), more("render", long ? "Render Mac mini" : "Render", "Mac mini", "Mac16,10", like: 1, cpu: 94, free: 5, gb: 88, .no, agents: 3)]
            if long { f.macs += [more("spare", "Spare MacBook Pro", "MacBook Pro", "MacBookPro18,4", like: 0, cpu: 3, free: 80, gb: 310, .yes, agents: 0), more("desk", "Reception iMac", "iMac", "Mac15,5", like: 1, cpu: 18, free: 47, gb: 205, .yes, agents: 1), more("test", "Test Bench", "Mac mini", "Mac16,10", like: 1, cpu: 52, free: 30, gb: 41, .tight, agents: 2), more("travel", "Travel MacBook Air", "MacBook Air", "Mac16,12", like: 1, cpu: 0, free: 0, gb: 0, .unknown, agents: 0, live: false)] }
        default: break
        }
        return f
    }
    /// One Mac with work that was not pushed, one whose sign-in GitHub refuses, one without `gh`; the others can push.
    static func gitHub(_ id: String, _ i: Int, _ now: Date) -> GitHubMac {
        func ago(_ h: Double) -> Date { now.addingTimeInterval(-h * 3600) }
        var m = GitHubMac(id: id, title: id); m.git = .ready; m.gh = i % 5 == 2 ? .absent : .ready; m.readAt = ago(0.1); m.triedAt = ago(0.1); m.checkedAt = i % 5 == 2 ? nil : ago(0.1)
        if m.gh == .ready { m.logins = [.init(host: "github.com", name: "sam-taylor", active: true, state: i % 5 == 1 ? .stopped : .works, at: ago(0.1), mayPush: true)] }
        func repo(_ name: String, _ copies: [GitHubRepo.Copy], _ unpushed: Int, elsewhere: Int = 0, _ access: GitHubRepo.Access = .push, _ way: GitHubRepo.Way = .gh) -> GitHubRepo {
            var r = GitHubRepo(host: "github.com", name: name); r.account = "sam-taylor"; r.access = m.gh == .ready ? access : .unknown; r.archived = false; r.at = ago(0.1); r.way = way; r.copies = copies; r.unpushed = unpushed; r.elsewhere = elsewhere; r.judge(m); return r
        }
        let quiet = i % 5 > 2, way: GitHubRepo.Way = i % 5 == 3 ? .keychain : .gh       // the fourth signs in to git without gh, as many Macs do
        m.repos = [repo("sam-taylor/weather", [.init(folder: "weather", branch: "rain-radar", uncommitted: quiet ? 0 : 3, unpushed: quiet ? 0 : 4)], quiet ? 0 : 6, elsewhere: quiet ? 0 : 2, .push, way), repo("sam-taylor/website", [.init(folder: "website", branch: "main", uncommitted: 0, unpushed: 0)], 0, .push, way)]
        if i == 0 { m.repos += [repo("sam-taylor/recipes", (1...4).map { .init(folder: "recipes-\($0)", branch: "task-\($0)", uncommitted: $0 == 1 ? 12 : 0, unpushed: 3) }, 9), repo("friends/shared-notes", [.init(folder: "shared-notes", branch: "main", uncommitted: 0, unpushed: 0)], 0, .read), repo("friends/map-tiles", [.init(folder: "map-tiles", branch: "main", uncommitted: 0, unpushed: 0)], 0, .push, .ssh)]; m.repos[2].moreCopies = 5; m.noAddress = 1; m.notLooked = 6 }
        return m
    }
    /// One account that runs out, one with a lot left, and one with weeks that were missed or read in part.
    static func periods(_ accounts: [AccountUsage], _ now: Date) -> [LimitPeriod] {
        func line(_ account: String, _ window: String, _ all: [Double?], part: Set<Int> = []) -> [LimitPeriod] {
            guard let w = accounts.first(where: { $0.id == account })?.limits.value?.first(where: { $0.id == window }), let next = w.resetsAt, let d = w.durationSeconds else { return [] }
            return all.enumerated().compactMap { i, v in
                guard let v else { return nil }
                let end = next.addingTimeInterval(-d * Double(all.count - i)); var p = LimitPeriod(account: account, window: window, from: end.addingTimeInterval(-d), resetsAt: end, complete: !part.contains(i))
                p.most = v; p.last = v; p.lastAt = end.addingTimeInterval(-600); if v >= 100 { p.first100 = end.addingTimeInterval(-d * 0.19); p.hoursFull = d * 0.19 / 3600 }; return p
            }
        }
        return line("claude/a", "week", [71, 100, 88, 100, 100, 64, 93, 100, 79]) + line("claude/a", "5h", (0..<28).map { i in i % 9 == 4 ? 100 : [38, 62, 81, 22, 74, 55, 12][i % 7] }, part: [3, 17])
            + line("claude/b", "week", [34, 41, 28, 52, 47, 39]) + line("codex/b", "week", [88, 95, 100, 91]) + line("codex/a", "week", [58, nil, nil, 67, 21, 100, 73], part: [4])
    }

    /// Nine accounts of three providers, each at another place in its week.
    static func nine(_ now: Date) -> [AccountUsage] {
        typealias P = PreviewData
        return [P.account("claude/a", .claude, "Studio", on: ["pro", "mini"], [P.window("5h", 58, gone: 40), P.window("week", 71, gone: 62)], rates: ["5h": 13, "week": 0.55]),
                P.account("claude/b", .claude, "sam.taylor@example.com", on: ["pro"], [P.window("5h", 12, gone: 30), P.window("week", 34, gone: 78)], rates: ["5h": 4, "week": 0.27]),
                P.account("claude/c", .claude, "sam.home@example.com", on: ["mini"], [P.window("5h", 88, gone: 55), P.window("week", 92, gone: 58)], rates: ["5h": 30, "week": 0.95]),
                P.account("claude/d", .claude, "Client work", on: ["air"], [P.window("5h", 4, gone: 10), P.window("week", 9, gone: 24)], rates: ["5h": 6, "week": 0.24]),
                P.account("claude/e", .claude, "Night builds", on: ["mini"], [P.window("5h", 100, gone: 70), P.window("week", 100, gone: 81)]),
                P.account("codex/a", .codex, "sam@example.com", on: ["pro", "mini", "air"], [P.window("week", 51, gone: 47)], rates: ["week": 0.62]),
                P.account("codex/b", .codex, "Research", on: ["mini"], [P.window("week", 22, gone: 16)], rates: ["week": 0.85]),
                P.account("codex/c", .codex, "Spare", on: [], state: .lastKnown, [P.window("week", 18, gone: 40)]),
                P.account("antigravity/a", .antigravity, "Antigravity", on: ["pro"], state: .unknown, nil)]
    }
    static func full(_ now: Date) -> [AccountUsage] { [PreviewData.account("claude/a", .claude, "Studio", on: ["pro"], [PreviewData.window("5h", 100, gone: 70), PreviewData.window("week", 100, gone: 81)]), PreviewData.account("codex/a", .codex, "Codex", on: ["pro", "mini"], [PreviewData.window("week", 100, gone: 72)])] }
}
