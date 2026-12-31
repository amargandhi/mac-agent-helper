import Foundation
import HelperCore

extension AppModel {
    enum PreviewState: String, CaseIterable { case calm, needsYou = "needs-you", down, firstRun = "first-run", ready, moving }

    /// Made-up data for previews and screenshots only. Never used by the running app.
    public static func preview() -> AppModel { preview(.calm) }
    static func preview(_ state: PreviewState) -> AppModel {
        let m = AppModel(previewFleet: PreviewData.fleet(needs: state == .needsYou, bare: state == .firstRun), series: state == .firstRun ? [:] : PreviewData.series())
        if state == .down { m.connection = .down("The helper is not running."); m.readAt = Date().addingTimeInterval(-41 * 60) }
        if state == .ready || state == .moving, var s = m.me?.storage {   // a place is chosen, nothing moved yet, or the first move is running
            let roots = s.roots; s = PreviewData.firstStorage; s.roots = roots
            if state == .moving { s.stores[0].phase = .copying; s.stores[0].progress = 0.42; s.stores[0].message = "2,021 of 4,812 files copied."; s.stores[1].phase = .away; s.stores[1].rootID = "unas"; s.stores[1].health = .warning; s.stores[1].message = "UNAS is not connected. New work is saved on this Mac and will be merged when it is back." }
            m.fleet?.macs[0].storage = s
        }
        return m
    }
}

enum PreviewData {
    static let now = Date()
    static func ago(_ h: Double) -> Date { now.addingTimeInterval(-h * 3600) }
    static func window(_ id: String, _ used: Double?, gone: Double) -> LimitWindow {
        let d: Double = id == "5h" ? 18000 : 604800
        return LimitWindow(id: id, title: id == "5h" ? "5 hours" : "Week", usedPercent: used, resetsAt: now.addingTimeInterval(d * (1 - gone / 100)), durationSeconds: d)
    }
    /// What a helper would say of made-up limits: percent an hour for each, with the range it gives beside it.
    static func paces(_ w: [LimitWindow]?, _ rates: [String: Double]) -> [LimitPace]? {
        w?.compactMap { w in
            guard let rate = rates[w.id], let used = w.usedPercent, let reset = w.resetsAt, reset > now else { return nil }
            let h = reset.timeIntervalSince(now) / 3600, left = 100 - used, gone = { (r: Double) in max(0, left - r * h) }
            var p = LimitPace(windowID: w.id, code: left <= 0 ? .usedUp : rate == 0 ? .idle : gone(rate) < 1 ? .willUse : .willNotUse, at: now)
            p.usedNow = used; p.left = left; p.resetsAt = reset; p.needed = left / h; p.basis = w.id == "5h" ? .live : .usual
            p.pace = rate; p.paceLow = rate * 0.8; p.paceHigh = rate * 1.2; p.leftAtReset = gone(rate); p.leftLow = gone(rate * 1.2); p.leftHigh = gone(rate * 0.8)
            if rate > 0, left / rate < h { p.allUsedAt = now.addingTimeInterval(left / rate * 3600) }
            return p
        }
    }
    static func account(_ id: String, _ p: Provider, _ name: String, on: [String], state: Freshness = .live, _ w: [LimitWindow]?, rates: [String: Double] = [:]) -> AccountUsage {
        var a = AccountUsage(id: id, provider: p, email: "\(id.split(separator: "/").last ?? "a")@example.com", organisation: "Example Studio", plan: "Max", displayName: name, signedInOn: on,
                     limits: Reading(w, state: state, at: w == nil ? nil : state == .live ? ago(0.05) : ago(4), source: "preview", why: state == .live ? nil : "Signed out"))
        a.paces = state == .live ? paces(w, rates) : nil; return a
    }
    static var accounts: [AccountUsage] {
        let old = LimitWindow(id: "5h", title: "5 hours", usedPercent: 44, resetsAt: ago(1), durationSeconds: 18000)
        return [
            account("claude/a", .claude, "Team A", on: ["pro"], [window("5h", 58, gone: 40), window("week", 38, gone: 33)], rates: ["5h": 31, "week": 0.68]),
            account("claude/b", .claude, "Team B", on: ["mini"], [window("5h", 22, gone: 23), window("week", 62, gone: 53)], rates: ["5h": 9, "week": 0.7]),
            account("claude/c", .claude, "Team C", on: [], state: .lastKnown, [old, window("week", 71, gone: 76)]),
            account("claude/d", .claude, "Team D", on: [], state: .lastKnown, [window("5h", nil, gone: 50), window("week", 18, gone: 40)]),
            account("codex/a", .codex, "Codex", on: ["pro", "mini"], [window("week", 51, gone: 10)], rates: ["week": 0.9]),
            account("antigravity/a", .antigravity, "Antigravity", on: ["pro"], state: .unknown, nil),
        ]
    }
    /// The five newer providers as they come before their tools name an account: one set of figures for each Mac, named after the tool, as Antigravity's were at first.
    /// Some say their limits, some do not yet.
    static func newerProviders(on mac: String = "pro") -> [AccountUsage] {
        func one(_ p: Provider, _ w: [LimitWindow]?, rates: [String: Double] = [:]) -> AccountUsage {
            var a = account("\(p.rawValue)/unnamed-\(mac)", p, p.title, on: [mac], state: w == nil ? .unknown : .live, w, rates: rates); a.email = nil; a.organisation = nil; a.plan = nil; return a
        }
        return [one(.grok, [window("week", 64, gone: 45)], rates: ["week": 0.5]), one(.gemini, nil), one(.opencode, nil),
                one(.copilot, [LimitWindow(id: "monthly", title: "Month", usedPercent: 12, resetsAt: now.addingTimeInterval(20 * 86400), durationSeconds: 30 * 86400)]),
                one(.muse, [window("5h", 27, gone: 60), window("week", 49, gone: 30)], rates: ["5h": 8, "week": 0.6])]
    }
    static func drive(_ id: String, _ name: String, _ label: String?, _ k: DriveInfo.Kind, _ total: Double, _ free: Double, keep: Double = 15, _ medium: DriveInfo.Medium? = nil) -> DriveInfo {
        var d = DriveInfo(id: id, name: name, label: label, purpose: nil, labelBy: label == nil ? nil : "owner", kind: k, mountPath: k == .internal ? "/" : "/Volumes/\(name)", totalBytes: Int64(total * 1e9), freeBytes: Int64(free * 1e9), keepFreeBytes: Int64(keep * 1e9))
        d.medium = medium; return d
    }
    static func storage(home: String) -> StorageStatus {
        let unas = StorageRoot(id: "unas", title: "UNAS", kind: .network, driveID: "net:unas/drive", path: "/Volumes/Archive/AgentHelper")
        func store(_ id: String, _ p: Provider, _ t: String, _ gb: Double, _ n: Int, moved: Bool) -> StoreStatus {
            StoreStatus(spec: StoreSpec(id: id, tool: p, title: t, path: "\(home)/\(id)"), phase: moved ? .switched : .original, rootID: moved ? "unas" : nil, resolvedPath: moved ? "\(unas.path)/\(id)" : "\(home)/\(id)", bytes: Int64(gb * 1e9), files: n, keptOriginal: moved ? "\(home)/\(id).original" : nil, progress: nil, health: .ok, message: moved ? "Checked: \(n) files match" : "In its original place")
        }
        return StorageStatus(roots: [unas], stores: [store("claude-projects", .claude, "Claude chats", 6.2, 4812, moved: true), store("codex-sessions", .codex, "Codex chats", 11.4, 2190, moved: true), store("codex-archive", .codex, "Codex archive", 3.1, 640, moved: false), store("antigravity-conversations", .antigravity, "Antigravity chats", 0.8, 122, moved: false)])
    }
    /// Before anything is set up: every store in its original place and no places chosen.
    static var firstStorage: StorageStatus {
        var s = storage(home: "/Users/me"); s.roots = []
        for i in s.stores.indices { s.stores[i].phase = .original; s.stores[i].rootID = nil; s.stores[i].keptOriginal = nil; s.stores[i].resolvedPath = s.stores[i].spec.path; s.stores[i].message = "On this Mac, in its original place." }
        return s
    }
    static func answer(_ verb: String, _ args: [String: JSONValue]) -> Answer? {
        guard verb == "storage-plan", let id = args["store"]?.string, let s = firstStorage.stores.first(where: { $0.id == id }) else { return nil }
        return Answer(req: "preview", data: Wire.value(StorePlan(store: id, from: "original place", to: "UNAS", bytes: s.bytes, files: s.files, freeAtTarget: Int64(11.2e12), openFiles: 2, blockers: [], warnings: ["2 files are open now. Late writes are caught and merged, so agents can keep working."])))
    }
    static func fleet(needs: Bool, bare: Bool = false) -> FleetSnapshot {
        let host = HostStats(cpuPercent: 34, load1: 4.1, cores: 12, memoryUsedPercent: 61, memoryPressure: "normal", onBattery: false, batteryPercent: 100, ownerIdleSeconds: 12)
        if bare { return FleetSnapshot(me: "pro", macs: [MacSnapshot(id: "pro", title: "Pro", host: host, drives: [drive("d0", "Macintosh HD", nil, .internal, 994, 20), drive("net:unas/drive", "Archive", "UNAS", .network, 24000, 11200, keep: 100)], storage: firstStorage)].map(exact), accounts: [], needs: [], events: []) }
        let run = { (id: String, tool: String, h: String, p: String, hrs: Double, busy: Bool) in AgentRun(id: id, pid: 4242, tool: tool, host: h, project: p, startedAt: ago(hrs), cpuPercent: busy ? 22 : 0, busy: busy) }
        let need = NeedItem(id: "n_8", mac: "mini", text: "Which build should I test on the Air: the current release or the latest local build?", by: "claude", ref: nil, createdAt: ago(0.2))
        let vpn = { (on: Bool) in ProxyStatus(state: on ? .on : .off, provider: "Surfshark (WireGuard)", domains: ["anthropic.com", "claude.ai", "openai.com"], exitIP: on ? "203.0.113.24" : nil, checkedAt: ago(0.05), blockIfDown: true, covers: ["Claude Code", "Codex"], message: on ? "On" : "Off") }
        let sync = SyncStatus(running: false, lastStarted: ago(0.08), lastFinished: ago(0.07), lastForced: ago(5), perPeer: [.init(id: "mini", reachable: true, route: "mini.local", lastSynced: ago(0.07), filesMoved: 14, bytesMoved: 9_400_000, conflicts: 0, error: nil), .init(id: "air", reachable: false, route: nil, lastSynced: ago(14), filesMoved: 0, bytesMoved: 0, conflicts: 0, error: "No reply on any route")], message: "Up to date")
        let backup = { (ok: Bool) in BackupStatus(running: false, destination: "UNAS", lastFinished: ago(4.2), sources: [BackupSource(id: "claude", title: "Claude chats", found: 4812, saved: 4812, skipped: 0, oldestUnprotected: nil, verifiedTo: ago(4.2), error: nil), BackupSource(id: "t3", title: "T3 Code", found: 210, saved: ok ? 210 : 0, skipped: 0, oldestUnprotected: ok ? nil : ago(50), verifiedTo: ago(4.2), error: ok ? nil : "Access not allowed")], health: ok ? .ok : .problem, message: ok ? "All verified" : "T3 Code cannot be read") }
        var pro = MacSnapshot(id: "pro", title: "Pro", model: "MacBook Pro", osVersion: "macOS 27.2", host: host, agents: [run("a1", "claude", "T3 Code", "Agent Helper", 1.2, true), run("a2", "codex", "Terminal", "Film Cutter", 3.1, true), run("a3", "claude", "Terminal", "Website", 9, false)],
                              drives: [drive("d0", "Macintosh HD", nil, .internal, 994, 20), drive("d1", "Shuttle", "Work SSD", .external, 2000, 424, .ssd), drive("net:unas/drive", "Archive", "UNAS", .network, 24000, 11200, keep: 100)], network: NetworkInfo(online: true, interface: "Wi-Fi", vpnActive: false, unasReachable: true),
                              awake: AwakeStatus(mode: .auto, modeUntil: nil, holds: [Hold(id: "h_52", reason: "iOS build", by: "claude", proof: "process", pid: 4242, startedAt: ago(0.75), until: ago(-1.25))], otherHolders: ["Music", "Chrome"], awake: true, note: nil), storage: storage(home: "/Users/me"), backup: backup(!needs), proxy: vpn(true), sync: sync)
        var mini = MacSnapshot(id: "mini", title: "mini", model: "Mac mini", osVersion: "macOS 27.2", host: HostStats(cpuPercent: 12, load1: 1.4, cores: 10, memoryUsedPercent: 44, memoryPressure: "normal", onBattery: false, batteryPercent: nil, ownerIdleSeconds: 40000), agents: [run("b1", "claude", "SSH", "Renders", 6, true)], drives: [drive("m0", "Macintosh HD", nil, .internal, 494, 24), drive("m1", "Archive", nil, .external, 4000, 1530, .hdd)], network: NetworkInfo(online: true, interface: "Ethernet", vpnActive: false, unasReachable: true),
                               awake: AwakeStatus(mode: .on, modeUntil: nil, holds: [], otherHolders: [], awake: true, note: nil), storage: storage(home: "/Users/mini"), backup: backup(true), proxy: vpn(false), sync: sync, needs: needs ? [need] : [])
        let air = MacSnapshot(id: "air", title: "Air", model: "MacBook Air", osVersion: "macOS 27.2", takenAt: ago(14), state: .lastKnown, why: "No reply on any route", host: nil, drives: [drive("a0", "Macintosh HD", nil, .internal, 494, 17)], proxy: vpn(false))
        let events = [EventItem(id: "e1", at: ago(0.2), mac: "mini", kind: "need", text: "Question for you"), EventItem(id: "e2", at: ago(0.75), mac: "pro", kind: "hold", text: "iOS build started. Kept awake"), EventItem(id: "e3", at: ago(4.2), mac: "pro", kind: "backup", text: "Chats backed up and read back"), EventItem(id: "e4", at: ago(14), mac: "air", kind: "mac", text: "Stopped replying")]
        // How each is connected, the last tests, and what each is like for work.
        var state = MacCondition(); state.screenLocked = false; state.onMains = true; state.batteryPercent = 80; state.restartedAt = ago(52); state.macUpdate = "macOS 27.3.1"; pro.condition = state
        pro.tailnet = Tailnet(.signedOut, kind: .app, app: "/Applications/Tailscale.app", copies: 1); mini.tailnet = Tailnet(.on, kind: .app, copies: 1); mini.way = MacWay(.tailscale, since: ago(1)); pro.here = HereUntil(until: Date().addingTimeInterval(4 * 3600), by: "owner")
        pro.network?.connection = Connection(.wifi, linkMbps: 1201, signal: .strong, since: ago(3)); mini.network?.connection = Connection(.ethernet, linkMbps: 1000, since: ago(70))
        pro.speeds = [SpeedResult(id: "t1", kind: .mac, at: ago(1), from: "pro", to: "mini", toTitle: "mini", figures: .init(down: 88e6, up: 81e6, roundTripMs: 4.2, usedBytes: 676_000_000), here: pro.network?.connection, there: mini.network?.connection), SpeedResult(id: "t2", kind: .internet, at: ago(5), from: "pro", figures: .init(down: 67.6e6, up: 22.4e6, roundTripMs: 18, usedBytes: 874_960_880), here: pro.network?.connection)]
        return FleetSnapshot(me: "pro", macs: [pro, mini, air].map(exact), accounts: accounts, needs: needs ? [need] : [], events: events)
    }
    static func pastSpeeds(_ mac: String) -> [SpeedResult] {
        guard mac == "pro" else { return [] }; let c = Connection(.wifi, linkMbps: 1201, signal: .strong)
        func some(_ k: SpeedResult.Kind, _ to: String?, _ v: [(Double, Double)]) -> [SpeedResult] { v.enumerated().map { i, x in SpeedResult(id: "past\(k.rawValue)\(i)", kind: k, at: ago(Double(v.count - i) * 26 - 21), from: "pro", to: to, toTitle: to, figures: .init(down: x.0 * 1e6, up: x.1 * 1e6, roundTripMs: 18, usedBytes: 874_960_880), here: c) } }
        return some(.internet, nil, [(64, 21), (66, 22), (31, 14), (65, 22), (67, 21), (67.6, 22.4)]) + some(.mac, "mini", [(61, 58), (84, 80), (88, 81)])
    }
    static func speedRoutes(_ mac: String) -> [MacRoutes] {
        guard mac == "pro" else { return [] }
        func test(_ k: Connection.Kind, _ down: Double, _ up: Double, _ ms: Double, _ h: Double, _ limit: String?) -> SpeedResult { SpeedResult(id: "route\(k.rawValue)", kind: .mac, at: ago(h), from: "pro", to: "mini", toTitle: "mini", figures: .init(down: down, up: up, roundTripMs: ms, usedBytes: 7_900_000_000, limit: limit), here: Connection(k), there: Connection(k)) }
        return [MacRoutes(to: "mini", title: "mini", routes: [.init(.thunderbolt, inUse: true, last: test(.thunderbolt, 1070e6, 1010e6, 0.6, 1, "ssh")), .init(.ethernet, last: test(.ethernet, 116e6, 114e6, 0.8, 27, "link")), .init(.wifi)])]
    }
    /// The three made-up Macs, each an exact model that Apple has a picture of.
    static func exact(_ m: MacSnapshot) -> MacSnapshot { var m = m; m.modelCode = ["pro": "MacBookPro18,4", "mini": "Mac16,10", "air": "Mac16,12"][m.id]; return m }
    static func series() -> [String: Series] {
        func make(_ id: String, _ unit: String, _ f: (Double) -> Double?) -> (String, Series) {
            let pts = stride(from: 168.0, through: 0, by: -0.25).map { SeriesPoint(at: ago($0), value: f($0)) }
            return (id, Series(id: id, title: id, unit: unit, points: pts))
        }
        let cycle = { (h: Double, phase: Double, top: Double) in pow((5 - (h + phase).truncatingRemainder(dividingBy: 5)) / 5, 0.54) * top }
        return Dictionary(uniqueKeysWithValues: [
            make("usage/claude/a/5h", "%") { $0 > 9 && $0 < 15 ? nil : cycle($0, 3, 95) }, make("usage/claude/b/5h", "%") { $0 > 13 ? nil : cycle($0, 3.85, 48.7) },
            make("usage/claude/a/week", "%") { max(0, 38 - $0 * 0.66) }, make("usage/claude/b/week", "%") { max(2, 62 - $0 * 0.7) }, make("usage/codex/a/week", "%") { $0 > 17 ? max(20, 88 - ($0 - 17) * 0.5) : 51 - $0 * 3 },
            make("state/pro", "") { $0 > 18 || $0 < 3.2 || ($0 > 4.2 && $0 < 7.2) ? 2 : 1 }, make("state/mini", "") { $0 < 0.3 ? 3 : $0 < 20 ? 2 : 1 }, make("state/air", "") { $0 < 14 ? 0 : $0 < 22 ? 2 : 1 },
            make("agents/pro", "agents") { $0 > 18 ? 1 : $0 < 3.2 ? 2 : 0 }, make("agents/mini", "agents") { $0 < 13 ? 1 : $0 < 20 ? 3 : 0 }, make("agents/air", "agents") { $0 < 14 ? nil : 1 },
            make("cpu/pro", "%") { 30 + 14 * sin($0) }, make("cpu/mini", "%") { 14 + 8 * cos($0) }, make("awake/pro", "") { $0 < 9 ? 1 : 0 },
            make("disk/pro/d0", "GB") { 5 + $0 * 0.12 }, make("disk/mini/m0", "GB") { 9 + $0 * 0.08 }, make("disk/air/a0", "GB") { $0 < 14 ? nil : 2 },
            make("tokens/claude", "tokens") { 9000 + 5000 * sin($0 / 3) }, make("tokens/codex", "tokens") { 6000 + 4000 * cos($0 / 4) },
        ])
    }
}
