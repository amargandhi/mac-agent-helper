import SwiftUI
import HelperCore

/// Made-up data for pictures and previews of the main window. Never used by the running app.
@MainActor enum DashPreview: String, CaseIterable { case overview, agents = "history", reviews, macs, accounts
    case accountsLeft = "accounts-left", nowLeft = "overview-left", overviewOne = "overview-one"
    case usage = "accounts-tokens", byApp = "accounts-tokens-app", blocked = "reviews-stopped", models = "reviews-changed", history = "history-copies", activity = "overview-activity"
    case macsLive = "macs-live", macLive = "macs-live-one", overviewLive = "overview-live"
    case mac = "macs-one", alone = "macs-alone", two = "macs-two", five = "macs-five", nineMacs = "macs-nine", nineOpen = "macs-nine-open", well = "macs-well", busyAll = "macs-full", heard = "macs-heard", memoryAll = "macs-all-memory"
    case trouble = "overview-trouble", review = "overview-review", agent = "overview-agent", week = "overview-week", chatDay = "overview-chats", works = "macs-works", github = "macs-github", githubStopped = "macs-github-stopped", memory = "macs-memory", mail = "macs-mail", accountHours = "accounts-24h", weeks = "accounts-weeks", partWeeks = "accounts-weeks-part", noPast = "accounts-weeks-none", one = "accounts-one", nine = "accounts-nine", full = "accounts-full", oneProject = "accounts-tokens-project", oneChat = "accounts-tokens-chat", byModel = "accounts-tokens-model", modelYear = "accounts-tokens-year", cost = "accounts-tokens-cost", costPart = "accounts-tokens-cost-part", days = "accounts-tokens-daily", allOfIt = "accounts-tokens-total", counting = "accounts-tokens-counting", uncounted = "accounts-tokens-first", hours = "accounts-tokens-day", fit = "macs-fit", noReply = "macs-no-reply", driveOpen = "macs-drive", versions = "macs-versions", run = "history-run", several = "history-several", limitStop = "history-limit", mixed = "history-mixed", partly = "history-partly", narrowed = "history-filtered", oneDay = "history-day", months = "history-90-days", noChats = "history-first", noMatch = "history-none", messages = "history-messages", saved = "history-saved", copiesOff = "history-off", copiesPaused = "history-paused", moved = "history-moved", renamed = "history-rename", crowd = "history-crowd", crowdOpen = "history-crowd-open", closed = "history-closed", manyProjects = "history-many", allProjects = "history-many-open", newProject = "history-new-project", chatRename = "history-rename-chat", hitOpen = "history-messages-open", fewStops = "reviews-stopped-few", noReviews = "reviews-first", keep = "reviews-keep", down, reading, empty
    case vpn, awake, speed, stats, connections      // the extras, with nothing set up yet
    case look = "reviews-look", lookTokens = "reviews-look-tokens", lookModel = "reviews-look-model", lookFew = "reviews-look-model-few", lookAgain = "reviews-look-again", lookCircles = "reviews-look-circles", lookSmooth = "reviews-look-circles-none", lookBefore = "reviews-look-before", lookFirst = "reviews-look-first", lookReading = "reviews-look-reading", lookEmpty = "reviews-look-empty", lookDown = "reviews-look-down", lookOlder = "reviews-look-older"
    case historySettings = "history-settings", macSettings = "macs-settings", providerSettings = "accounts-settings"

    /// The chat of `run` with its agents listed, with their flow beside the list, and with the flow over the whole page.
    case runSplit = "history-run-breakdown", runFlow = "history-run-flow", runWide = "history-run-flow-wide"
    case allowances = "accounts-allowances"
    /// All eight providers on Limits, then with Codex, Grok Build and GitHub Copilot hidden.
    case everyProvider = "accounts-every-provider", providersHidden = "accounts-providers-hidden"
    case elsewhere = "accounts-elsewhere", elsewhereOpen = "accounts-elsewhere-open", elsewhereUnknown = "accounts-elsewhere-unknown"

    var part: DashPart {
        switch self {
        case .vpn: .vpn; case .awake: .awake; case .speed: .speed; case .stats: .stats; case .connections: .connections
        case .historySettings: .historySettings; case .macSettings: .macSettings; case .providerSettings: .providerSettings
        case .agents, .moved, .renamed, .crowd, .crowdOpen, .closed, .manyProjects, .allProjects, .newProject, .chatRename, .hitOpen, .run, .runSplit, .runFlow, .runWide, .several, .limitStop, .mixed, .partly, .narrowed, .oneDay, .months, .noChats, .noMatch, .messages, .saved, .copiesOff: .chats; case .history, .copiesPaused: .saved
        case .look, .lookTokens, .lookModel, .lookFew, .lookAgain, .lookCircles, .lookSmooth, .lookBefore, .lookFirst, .lookReading, .lookEmpty, .lookDown, .lookOlder: .look
        case .reviews, .noReviews: .findings; case .blocked, .fewStops: .stopped; case .models, .keep: .changed; case .macsLive, .macLive, .macs, .mac, .alone, .two, .five, .nineMacs, .nineOpen, .well, .busyAll, .heard, .memoryAll, .fit, .noReply, .driveOpen, .versions, .works, .github, .githubStopped, .memory, .mail: .compare
        case .accounts, .allowances, .everyProvider, .providersHidden, .elsewhere, .elsewhereOpen, .elsewhereUnknown, .accountsLeft, .accountHours, .weeks, .partWeeks, .noPast, .one, .nine, .full: .limits; case .usage, .byApp, .counting, .uncounted, .hours, .oneProject, .oneChat, .byModel, .modelYear, .cost, .costPart, .days, .allOfIt: .tokens; case .activity: .activity
        case .overviewLive, .overview, .overviewOne, .nowLeft, .trouble, .review, .agent, .week, .chatDay, .down, .reading, .empty: .now
        }
    }

    /// How many of the 30 days have been counted.
    private var read: Int { self == .counting || self == .costPart ? 11 : self == .uncounted ? 0 : 30 }
    var store: DashStore { store() }
    /// `at`: a fixed time, for a test whose answer depends on where midnight falls.
    func store(at fixed: Date? = nil) -> DashStore {
        let fixed = fixed ?? (part == .tokens ? ChartSamples.now : nil)
        let now = fixed ?? Date(), bare = self == .empty, m = AppModel(previewFleet: Self.fleet(now, trouble: self == .trouble || self == .down || self == .review, bare: bare), series: PreviewData.series())
        m.usage = bare ? nil : Self.report(.init(.days30, by: .account), now, read: read)
        if self == .down || self == .lookDown { m.connection = .down("Can’t reach the helper."); m.readAt = now.addingTimeInterval(-41 * 60) }
        if self == .reading { m.fleet = nil }
        if self == .accountsLeft || self == .nowLeft { m.panel.limits = .left }
        switch self { case .one: m.fleet!.accounts = [m.fleet!.accounts.first { $0.id == "claude/a" }!]; case .nine: m.fleet!.accounts = PagesPreview.nine(now); case .full: m.fleet!.accounts = PagesPreview.full(now); default: break }
        // A drive under its minimum, and a Mac on the road that is only heard of through iCloud.
        m.fleet = m.fleet.map { PagesPreview.macs($0, for: self, now) }
        if self == .allowances {
            func meter(_ key: String, _ value: Double, _ hours: Double) -> LimitWindow {
                .init(id: key, title: key, usedPercent: value, resetsAt: now.addingTimeInterval(hours * 3600), durationSeconds: nil)
            }
            m.fleet!.macs[0].allowances = [
                .init(product: "grok", source: "cli", plan: "Super", checkedAt: now, windows: [meter("weekly", 64, 39)]),
                .init(product: "muse", source: "t3", checkedAt: now, windows: [meter("session", 27, 2), meter("weekly", 49, 70)]),
                .init(product: "copilot", source: "t3", plan: "Pro", checkedAt: now, windows: [meter("monthly", 12, 120)]),
                .init(product: "opencode", source: "app")
            ]
        }
        if self == .everyProvider || self == .providersHidden {
            m.fleet!.accounts += PreviewData.newerProviders(on: m.fleet!.me)
            if self == .providersHidden { m.previewHides([.codex, .grok, .copilot]) }
        }
        if self == .overviewOne, var fleet = m.fleet {
            let me = fleet.me
            fleet.macs = fleet.macs.filter { $0.id == me }
            fleet.accounts = fleet.accounts.filter { $0.signedInOn.contains(me) }
            for i in fleet.accounts.indices { fleet.accounts[i].signedInOn = [me] }
            m.fleet = fleet
        }
        let live = self == .macsLive || self == .macLive || self == .overviewLive
        if live, var fleet = m.fleet {
            if self == .macLive { fleet.macs = Array(fleet.macs.prefix(1)) }
            else if let i = fleet.macs.firstIndex(where: { $0.id == "air" }) {
                fleet.macs[i].state = .lastKnown
                fleet.macs[i].takenAt = now.addingTimeInterval(-1200)
                fleet.macs[i].life = MacLife(state: .asleep, at: now.addingTimeInterval(-1200))
            }
            m.fleet = fleet
            m.liveWindows = LivePictures.windows(fleet, now)
        }
        if self == .week || self == .mail || self == .heard, let i = m.fleet?.macs.firstIndex(where: { $0.id == "pro" }), let d = m.fleet!.macs[i].drives.firstIndex(where: { $0.kind == .internal }) {
            m.fleet!.macs[i].drives[d].freeBytes = 9_400_000_000
            if let a = m.fleet!.macs.firstIndex(where: { $0.id == "air" }) { m.fleet!.macs[a].mail = Self.note(now) }
        }
        if part.page.settings != nil, let i = m.fleet?.macs.firstIndex(where: { $0.id == m.fleet!.me }) {
            m.fleet!.macs[i].proxy = ProxyStatus(state: .notConfigured, provider: nil, domains: [], exitIP: nil, checkedAt: nil, blockIfDown: true, covers: [], message: ""); var a = AwakeStatus(mode: .auto, modeUntil: nil, holds: [], otherHolders: [], awake: false, note: nil)
            a.report = AwakeReport(at: now, state: part == .awake ? .active : .idle, word: "Automatic", until: nil, mac: part == .awake, display: false, mode: .auto, pause: nil, rulesPaused: false, reasons: [], others: [], rules: [], settings: AwakeSettings(), preset: nil, hasBattery: true); m.fleet!.macs[i].awake = a
        }
        let elsewhere = self == .elsewhere || self == .elsewhereOpen || self == .elsewhereUnknown
        if elsewhere, var fleet = m.fleet {
            fleet.accounts = [Self.elsewhereAccount(now, unknown: self == .elsewhereUnknown)]
            fleet.macs = fleet.macs.filter { ["pro", "mini"].contains($0.id) }
            for i in fleet.macs.indices {
                fleet.macs[i].title = fleet.macs[i].id == "pro" ? "Pro" : "mini"
                fleet.macs[i].accounts = fleet.accounts
            }
            m.fleet = fleet
        }
        let s = DashStore(model: m, part: part); if part == .vpn { s.settings = SettingsStore(model: m, preview: .first) }; if let fixed { s.clock = { fixed } }; guard !bare, self != .reading else { return s }
        s.reads.fill(now, read: read); s.reads.keep(github: (m.fleet?.macs ?? []).enumerated().map { PagesPreview.gitHub($1.id, $0, now) }); if self == .fit { s.reads.keep(fit: .init(gigabytes: 60, answers: ["pro": "no", "mini": "yes", "air": "unknown"], reasons: ["pro": ["14.6 GB above your floor, and this needs 60 GB"], "air": ["no reply since yesterday"]])) }
        if elsewhere {
            // The plotted step and the dated rise in Details are the same readings.
            let hours: [(Double, Double)] = [(-96,0),(-88,3),(-78,4),(-71,11),(-64,13),(-51,14),(-45,21),(-35,25),(-23,28),(-18,34),(-12,35),(-8,37),(-7.75,46),(-5,46),(-2,51),(0,52)]
            let line = hours.map { SeriesPoint(at: now.addingTimeInterval($0.0 * 3600), value: $0.1) }
            s.reads.keep(line, for: AccountsPicture.series("codex/a", "week"), from: now.addingTimeInterval(-96 * 3600), to: now)
            if self == .elsewhereOpen { s.openLimitShare = .init(account: "codex/a", window: "week") }
        }
        let sample = self == .noChats ? [] : ChatPreview.facts(now, count: self == .months ? 420 : 160, days: self == .months ? 88 : 28, crowd: self == .crowd || self == .crowdOpen, isFew: self == .fewStops, isBusy: self == .blocked), week = ChatQuery(), first = "pro/5b1c7a90-1f7e-4c38-9a40-7d2f0a5c1e01"
        let all = self == .overviewOne ? sample.filter { $0.mac == m.fleet?.me } : sample
        if self == .noChats { s.reads.keep(copies: Self.copies(now, on: false)) }
        ChatPreview.fill(s.chats.reads, week, all, now)
        if part == .stopped { let q = ReviewWhy.query(.week, mac: "pro"); var a = q; a.only[.stop] = nil; let b = ReviewWhy.previous(a, now); for x in [q, b, a] { s.chats.reads.keep(ChatPreview.summary(all, x, now), for: x, now: now) }; for stop in [RunStop.limit, .error] { ChatPreview.fill(s.chats.reads, ReviewWhy.query(.week, mac: "pro", stop), all, now) } }
        ChatPreview.fill(projects: s.chats.reads, all, now, many: self == .manyProjects || self == .allProjects)
        s.reviews.keep(facts: all, titles: ChatPreview.titles(all))
        s.reviews.keep(self == .noReviews ? [] : ChatPreview.reviews(now))
        if part == .look { LookPreview.fill(s, self, all, now) }
        s.draw(force: true)
        func show(_ change: (inout ChatQuery) -> Void) { var q = week; change(&q); ChatPreview.fill(s.chats.reads, q, all, now); s.narrow(change) }
        switch self {
        case .macsLive, .macLive:
            s.clock = { now }
            s.pick(measure: .cpu)
            m.rememberBusy(0, for: s.macs.look?.id ?? "")
        case .overviewLive: s.clock = { now }
        case .agent: s.pick(agent: "pro/c"); case .accountHours: s.show(account: "claude/b", meter: "5h"); case .weeks: s.show(account: "claude/a", meter: "week"); case .partWeeks: s.show(account: "codex/a", meter: "week"); case .noPast: s.reads.keep(periods: []); s.show(account: "claude/b", meter: "week"); case .noReply: s.open(mac: "air")
        case .usage: break
        case .modelYear:
            s.pick(year: nil)
            s.pick(group: .model)
            s.usageWay = .layers
            s.reads.keep(Self.report(s.query, now), for: s.query)
            s.draw(force: true)
        case .counting, .uncounted: s.pick(range: .days30); case .hours: s.only(s.usage.bars[s.usage.bars.count - 1]); case .byApp: s.pick(group: .app); case .byModel: s.pick(group: .model); s.usageWay = .layers; case .cost, .costPart: s.measure = .cost; s.pick(range: .days30); case .allOfIt: s.usageWay = .total; case .days: s.usageWay = .days; s.pick(range: .days30)
        case .oneProject, .oneChat:
            func into(_ i: Int) { s.only(s.usage.rows![i]); s.reads.keep(Self.report(s.query, now), for: s.query); s.draw() }
            into(0); if self == .oneChat { into(1) }
        case .versions: s.open(mac: "pro"); s.showsDifferences = true; case .driveOpen: s.open(mac: "pro"); s.pick(drive: "pro|d0")
        case .run: s.chats.showPreview(open: first); s.chats.choose([first])
        case .runSplit, .runFlow, .runWide: s.chats.choices = self == .runSplit ? ChatChoices.open("breakdown") : self == .runFlow ? ChatChoices.open("flow") : ChatChoices.open(); s.chats.showPreview(open: first); s.chats.choose([first]); if self == .runWide { s.chats.widen(true) }
        case .several: s.chats.choose(Set(s.chats.rows.prefix(5).dropFirst().map(\.id))); case .limitStop: s.chats.choose(["pro/6c0a11d2-8e55-4f0b-b0de-1f8c2f8e2b77"]); case .mixed: s.chats.choose(["pro/9f3d2c11-02aa-4a5e-8a51-0b6f2dcb9a10"]); case .partly: s.chats.choose(["pro/r8"])
        case .narrowed: show { $0.span = .month; $0.only = [.stop: "limit", .account: "claude/b"] }; case .months: show { $0.span = .quarter }
        case .oneDay: show { $0.span = .month; let d = Calendar.current.startOfDay(for: now.addingTimeInterval(-86400 * 6)); $0.day = d..<d.addingTimeInterval(86400) }; case .noMatch: show { $0.only = [.app: "Antigravity", .stop: "limit"] }
        case .closed: s.chats.rows.dropFirst(3).first.map { s.chats.pointed.on($0.id) }      // no sidebar, and the pointer on a row
        case .crowdOpen: if let f = s.chats.rows.first(where: { !$0.fold.isEmpty }) { s.chats.unfold(f.id, true) }
        case .chatRename: s.chats.choose([first]); case .newProject: s.chats.newWith = []
        case .messages: s.showPreview(messages: "signing certificate"); case .hitOpen: s.showPreview(messages: "signing certificate"); s.open(hit: s.history.hits?.first) case .saved: s.showPreview(messages: "signing", saved: true)
        case .copiesOff: s.reads.keep(copies: Self.copies(now, on: false)); s.draw(); case .copiesPaused: s.reads.keep(copies: Self.copies(now, paused: true)); s.draw()
        case .review:
            // One notification for three requests: the last still waits, one was cleared since and one put off.
            var n = m.fleet!.needs[0]; n.source = "S"; let at = m.fleet!.macs.firstIndex { $0.id == n.mac }!; m.fleet!.macs[at].desk = NeedDesk(source: "S", state: .live, at: now); var all = (1...4).map { i in var x = n; x.id = "q\(i)"; x.text = ["Which build should I test?", "Can I delete the old renders?", "Which font should the title use?", "Should the export be 4K or HD?"][i - 1]; x.createdAt = now.addingTimeInterval(Double(i) * 60 - 900); return x }
            var later = n; later.id = "q5"; later.text = "Can I restart the Mac mini?"; later.snoozedUntil = now.addingTimeInterval(3000); all.append(later); all[3].by = "codex"; all[3].agentRun = "e"; m.fleet!.needs = all; s.draw(force: true)
            m.notices.review = NoticeReview([all[3].key, "x/gone", later.key], in: m.fleet, isLive: true, now: now); if let r = m.notices.review { s.show(r) }
        case .moved: let ids = Set(s.chats.rows.prefix(9).suffix(5).map(\.id)); s.chats.choose(ids); s.chats.showPreview(moved: ids, to: "Agent Helper")
        case .keep: s.pick(review: .keep)
        case .week: s.workSpan = .week; case .chatDay: s.workSpan = .week; s.workMeasure = .chats
        case .mac: s.open(mac: "pro"); case .nineOpen: s.open(mac: s.model.fleet?.macs.last?.id); case .memoryAll: s.pick(measure: .pressure); s.macCursor.pinned = 0.62
        case .github: s.open(mac: "pro"); s.openParts = ["github"]; case .githubStopped: s.open(mac: "mini"); s.openParts = ["github"]
        case .works: s.open(mac: "pro"); s.openParts = ["works", "network", "using", "about"]; case .memory: s.open(mac: "pro"); s.pick(measure: .pressure); s.macCursor.pinned = 0.62; case .mail: s.open(mac: "air")
        default: break
        }
        // Seed the same filtered year that the live Tokens tab requests, after the preview has selected its scope.
        if part == .tokens && self != .uncounted && self != .counting {
            m.years.keep(ActivitySheet.sample(now: now), for: s.activityAsk)
            s.seedActivity()
        }
        return s
    }

    private static func elsewhereAccount(_ now: Date, unknown: Bool) -> AccountUsage {
        let start = now.addingTimeInterval(-96 * 3600), reset = start.addingTimeInterval(604800)
        let week = LimitWindow(id: "week", title: "Week", usedPercent: 52, resetsAt: reset, durationSeconds: 604800)
        var account = AccountUsage(id: "codex/a", provider: .codex, plan: "plus", displayName: "Codex", signedInOn: ["pro","mini"],
                                   limits: .init([week], state: .live, at: now, source: "preview"))
        var pace = LimitPace(windowID: week.id, code: .idle, at: now)
        pace.usedNow = 52; pace.left = 48; pace.readAt = now; pace.resetsAt = reset
        if unknown { pace.share = .init(why: .countBehind) }
        else {
            let samples = (0..<6).map { i in
                let end = start.addingTimeInterval(-604800 * Double(i))
                return WindowSample(resetsAt: end, hitAt: end.addingTimeInterval(-60), low: 100, high: 100, offer: 1, account: account.id)
            }
            var share = WindowMath.share(account: account.id, from: start, readAt: now, used: 52, samples: samples, work: [
                .init(mac: "pro", project: "Website", model: "Codex", weight: 31),
                .init(mac: "mini", project: "Studio", model: "Codex", weight: 12)])
            share.include([.init(from: now.addingTimeInterval(-28800), to: now.addingTimeInterval(-27900), points: 9)])
            pace.share = share
        }
        account.paces = [pace]
        return account
    }

    static func fleet(_ now: Date, trouble: Bool, bare: Bool = false) -> FleetSnapshot {
        func ago(_ h: Double) -> Date { now.addingTimeInterval(-h * 3600) }
        var f = PreviewData.fleet(needs: trouble)
        func run(_ id: String, _ tool: String, _ product: String, _ host: String, _ project: String, _ hours: Double, cpu: Double, gb: Double, mostly: String? = nil, waiting: Bool? = nil, quiet: Double? = nil) -> AgentRun {
            var r = AgentRun(id: id, pid: 4242, tool: tool, host: host, project: project, startedAt: ago(hours), cpuPercent: cpu, busy: true); r.product = product; r.load = AgentLoad(memoryBytes: Int64(gb * 1e9), gpuPercent: 0, processes: 6, mostly: mostly, waiting: waiting, quietSeconds: quiet); return r
        }
        func readings(_ a: Room.Answer, _ why: [Room.Reason], cores: Double, free: Double, swap: Double, gpu: Double, heat: String) -> MacReadings {
            var r = MacReadings(at: now, room: Room(answer: a, reasons: why, since: ago(0.3))); r.performanceCorePercent = cores; r.memoryFreePercent = free; r.swapBytesPerSecond = swap * 1e6; r.gpuPercent = gpu; r.heat = heat; r.lowPower = false; return r
        }
        func check(_ t: String, _ id: String, _ title: String, _ a: CanCheck.Answer, _ why: String, _ next: String? = nil) -> CanCheck { .init(t, id, title, a, why, next: next, at: ago(0.1), from: "helper") }
        func stop(_ id: String, _ mac: String, _ text: String, _ fix: String?, _ n: Int, _ runs: Int, _ by: [String], _ project: String, _ h: Double) -> BlockedGroup { var g = BlockedGroup(id: id, mac: mac, text: text, command: nil, fix: fix, fixBy: fix == nil ? nil : by[0], fixAt: fix == nil ? nil : ago(h + (runs > 1 ? 20 : -1)), count: n, runs: runs, cameBack: runs > 1, by: by, projects: [project], firstAt: ago(100), lastAt: ago(h)); g.at = (0..<n).map { ago(h + 97 - 97 * Double($0) / Double(max(1, n - 1)) + ($0 % 3 == 1 ? 6 : 0)) }.sorted(); g.chats = Array(["r1", "5b1c7a90-1f7e-4c38-9a40-7d2f0a5c1e01", "6c0a11d2-8e55-4f0b-b0de-1f8c2f8e2b77", "r8"].prefix(mac == "pro" ? runs : 0)); return g }
        f.macs[0].agents = [run("a", "claude", "Claude Code", "T3 Code", "Agent Helper", 1.2, cpu: 312, gb: 6.4, mostly: "swift-frontend"), run("b", "codex", "Codex CLI", "T3 Code", "Film Cutter", 0.4, cpu: 41, gb: 1.2, waiting: trouble ? true : nil), run("c", "claude", "Claude Code", "Terminal", "Website", 2.6, cpu: 0, gb: 0.7, quiet: 1320)]
        f.macs[0].host!.readings = readings(.tight, [.init(what: "swap", text: "swapping 45 MB a second", said: Said("room.swap", .bytes(45_000_000))), .init(what: "processor", text: "about 1.8 jobs for every core", said: Said("room.queue", .decimal(1.8)))], cores: 92, free: 11, swap: 45, gpu: 23, heat: "hot")
        f.macs[0].host!.readings!.others = [.init(name: "Xcode", cpuPercent: 38, memoryBytes: 5_200_000_000, gpuPercent: 4), .init(name: "Google Chrome", cpuPercent: 17, memoryBytes: 3_900_000_000, gpuPercent: 11)]
        f.macs[0].host!.readings!.leftBehind = [.init(pid: 8123, name: "node", kind: "server", tool: "claude", project: "Website", startedAt: ago(30), agentEndedAt: ago(27), memoryBytes: 1_800_000_000, cpuPercent: 0.2, ports: [3000]), .init(pid: 9410, name: "Simulator (iPhone 18)", kind: "simulator", tool: "codex", project: "Film Cutter", startedAt: ago(7), agentEndedAt: ago(5.5), memoryBytes: 2_600_000_000, cpuPercent: 1, ports: [])]
        f.macs[0].host!.readings!.simulators = 1; f.macs[0].host!.readings!.diskFullAt = ago(-5.2)
        f.macs[0].can = [check("tools", "git", "Git", .yes, "2.52"), check("xcode", "sdk", "Build for iOS", .yes, "Xcode 27.2, iOS 27 SDK"), check("xcode", "signing", "Sign an app", .unknown, "The keychain is locked in a session over SSH.", "Unlock this Mac once after it restarts."), check("drives", "unas", "Write to Archive", .no, "The share is mounted read only.", "Open Finder, eject Archive and connect again as an owner."), check("space", "disk", "Room for a build", .yes, "20 GB free"), check("macs", "mini", "Reach mini", .yes, "Replied in 40 ms")]
        f.macs[0].blocked = [stop("k1", "pro", "xcodebuild: no signing certificate “Mac Development” found in the keychain", "Run the build with CODE_SIGNING_ALLOWED=NO, then sign once at the end.", 9, 4, ["claude", "codex"], "Film Cutter", 3), stop("k2", "pro", "Operation not permitted when writing to /Volumes/Archive", nil, 4, 2, ["codex"], "Renders", 8)]
        f.macs[1].agents = [run("d", "claude", "Claude Code", "SSH", "Renders", 5.2, cpu: 180, gb: 2.1, mostly: "ffmpeg"), run("e", "codex", "Codex CLI", "SSH", "Renders", 0.1, cpu: 6, gb: 0.4)]
        f.macs[1].host!.readings = readings(.yes, [], cores: 24, free: 58, swap: 0, gpu: 41, heat: "normal"); f.macs[1].can = Array(f.macs[0].can!.prefix(2)); f.macs[1].blocked = [stop("k3", "mini", "No space left on device while copying a render", "Set TMPDIR to the SSD.", 2, 1, ["claude"], "Renders", 20)]
        if var y = f.macs[1].sync { for i in y.perPeer.indices where y.perPeer[i].id == "mini" { y.perPeer[i].id = "pro" }; f.macs[1].sync = y }
        if bare { f.macs = [f.macs[0]]; f.macs[0].agents = []; f.macs[0].host!.readings = nil; f.macs[0].can = nil; f.macs[0].blocked = []; f.macs[0].sync = nil; f.macs[0].backup = nil; f.macs[0].storage = nil; f.macs[0].awake = nil; f.accounts = []; f.needs = [] }
        return PagesPreview.add(f)
    }

    static func note(_ now: Date) -> MailSeen { var n = MailNote(at: now.addingTimeInterval(-1500)); n.room = .yes; n.working = 1; n.net = .hotspot; n.battery = 64; return MailSeen(note: n, arrived: now.addingTimeInterval(-1440)) }
    /// How a day goes, hour by hour: quiet nights, busy days, three providers that do not move together. Each hour's share of what its day used, so far as it has come.
    private static func hours(_ day: Date, _ now: Date) -> [(at: Date, upTo: [Double])] {
        let c = Calendar.current, count = max(1, min(24, Int((now.timeIntervalSince(day) / 3600).rounded(.up)))); var sums = [0.0, 0, 0], out: [(at: Date, upTo: [Double])] = []
        for i in 0..<count {
            let at = day.addingTimeInterval(Double(i) * 3600), h = Double(i), d = Double(c.component(.weekday, from: at)), part = min(1, now.timeIntervalSince(at) / 3600), busy = h < 7 || h > 23 ? 0 : part * (0.35 + 0.65 * pow(sin((h - 6) / 18 * .pi), 2))
            for (k, v) in [busy * (0.7 + 0.3 * sin(h * 1.7 + d)), busy * max(0, 0.6 + 0.5 * cos(h * 0.8 + d * 2)), h > 13 && h < 18 ? busy : 0].enumerated() { sums[k] += v }
            out.append((at, sums))
        }
        // A day too young for any of it has it all in its last hour.
        return out.enumerated().map { i, o in (o.at, (0..<3).map { sums[$0] > 0 ? o.upTo[$0] / sums[$0] : i == count - 1 ? 1 : 0 }) }
    }
    static func report(_ q: UsageQuery, _ now: Date, read: Int = 30) -> UsageReport {
        // One source for every page: a day of the week, and the hours of that day, add up to the same.
        let c = Calendar.current, period = try? UsagePeriod(q, now: now)
        let origin = c.startOfDay(for: now)
        let now = period?.to ?? now, today = c.startOfDay(for: now.addingTimeInterval(-0.001))
        let offset = c.dateComponents([.day], from: origin, to: today).day ?? 0
        let start = period?.from ?? c.date(byAdding: .day, value: -29, to: today)!
        let n = max(1, 1 + (c.dateComponents([.day], from: c.startOfDay(for: start), to: today).day ?? 0))
        let isDay = n == 1, hourly = period?.hourly ?? (isDay || q.by == .hour)
        var all = UsageFigures()
        /// Whole numbers that add up however the time is cut: what there is up to `t`, less what there was up to `t0`.
        func figures(_ t: Double, _ rate: Double, after t0: Double = 0) -> UsageFigures {
            func n(_ s: Double) -> Int { Int(t * s) - Int(t0 * s) }; let d = t - t0
            return UsageFigures(tokens: UsageTokens(newInput: n(0.03), cacheRead: n(0.89), cacheWrite5m: n(0.06), output: n(0.02), thinking: n(0.008)), cost: UsageCost(usd: d * rate, priced: Int(d), savedByCache: d * rate * 3.1), requests: Int(d / 90000))
        }
        let bars = (30 - n..<30).flatMap { slot -> [UsageBar] in
            let day = c.date(byAdding: .day, value: slot - 29, to: today)!
            let i = slot + offset, part = q.chat != nil ? 0.05 : q.project != nil ? 0.4 : 1.0, v = part * (read < 30 && i < 30 - read ? 0 : i % 7 == 5 ? 0.04 : 0.3 + 0.7 * abs(sin(Double(i) * 0.9)))
            // One chat has one provider, and a provider picked is the only one there.
            let modelProvider: Provider? = q.model.map { $0.hasPrefix("gpt") ? .codex : $0.hasPrefix("gemini") ? .antigravity : .claude }
            let only = q.provider ?? modelProvider ?? (q.chat != nil ? .claude : nil)
            let used = zip([Provider.claude, .codex, .antigravity], [3.9e7 * v, 2.1e7 * abs(cos(Double(i) * 0.7)) * v, i % 4 == 0 && (read == 30 || i >= 30 - read) ? 3e6 * part : 0]).map { (only == nil || only == $0) && q.providers?.contains($0) != false ? $1 : 0 }, rates = [7.4e-7, 5.2e-7, 3e-7]; var was = [0.0, 0, 0]
            return (hourly ? hours(day, min(now, c.date(byAdding: .day, value: 1, to: day)!)) : [(day, [1, 1, 1])]).map { at, upTo in
                let made = (0..<3).map { k in figures(used[k] * upTo[k], rates[k], after: used[k] * was[k]) }; was = upTo
                var sum = made[0]; sum += made[1]; sum += made[2]; all += sum
                return UsageBar(from: at, to: at.addingTimeInterval(hourly ? 3600 : 86400), figures: sum, parts: zip([Provider.claude, .codex, .antigravity], made).map { .init(provider: $0, figures: $1) }, counted: i > 30 - read || read == 30)
            }
        }
        all.chats = q.chat != nil ? 1 : min(n, read) * (q.project != nil ? 5 : 14); let total = Double(all.tokens.total)
        // Each row has its own busy and quiet days, and its figures are what its line adds up to.
        func parts(_ all: [(id: String, title: String, detail: String?, provider: Provider?, share: Double)]) -> (rows: [UsageRow], lines: [UsageLine]) {
            let w = bars.indices.map { i in all.indices.map { k in all[k].share * (0.15 + 1.7 * pow(abs(sin(Double(i) * (0.55 + 0.21 * Double(k)) + Double(k) * 1.9)), 2)) } }
            var rows: [UsageRow] = [], lines: [UsageLine] = []
            for (k, x) in all.enumerated() {
                var l = UsageLine(id: x.id, bars: bars.count), f = UsageFigures()
                for i in bars.indices {
                    let dear = { (n: Int) in n == 1 ? 0.7 : 1.1 }, whole = w[i].indices.reduce(0) { $0 + w[i][$1] * dear($1) }, t = max(1, Double(bars[i].figures.tokens.total))      // the costs of the rows add up to the whole as well
                    let g = figures(t * w[i][k] / w[i].reduce(0, +), (bars[i].figures.cost.usd ?? 0) / t * dear(k) * w[i].reduce(0, +) / whole); f += g; l.add(g, at: i)
                }
                rows.append(.init(id: x.id, title: x.title, detail: x.detail, provider: x.provider, figures: f, share: Double(f.tokens.total) / max(1, total))); if k < UsageLine.most { lines.append(l) }
            }
            return (rows, lines)
        }
        let who: [(id: String, title: String, detail: String?, provider: Provider?, share: Double)] = switch q.by {
        case .model: q.chat != nil ? [("claude-opus-5-5", "claude-opus-5-5", nil, .claude, 0.8), ("claude-haiku-5", "claude-haiku-5", nil, .claude, 0.2)] : [("claude-opus-5-5", "claude-opus-5-5", nil, .claude, 0.48), ("gpt-6.3-astra", "gpt-6.3-astra", nil, .codex, 0.31), ("claude-sonnet-5", "claude-sonnet-5", nil, .claude, 0.17), ("gemini-3.5-pro", "gemini-3.5-pro", nil, .antigravity, 0.04)]
        case .app: [("T3 Code", "T3 Code", nil, nil, 0.61), ("Terminal", "Terminal", nil, nil, 0.22), ("Claude app", "Claude app", nil, nil, 0.12), ("", "App not known", nil, nil, 0.05)]
        case .project: [("project/pr_1", "Film Cutter", nil, nil, 0.4), ("project/pr_2", "Website", nil, nil, 0.25), ("project/pr_3", "Agent Helper", nil, nil, 0.16), ("Renders", "Renders", nil, nil, 0.1), ("Trailer", "Trailer", nil, nil, 0.06), ("", "No project", nil, nil, 0.03)]
        case .chat: [("c1", "Fix the colour match on imported clips", "Film Cutter", .codex, 0.34), ("c2", "Export presets for vertical video", "Film Cutter", .claude, 0.24), ("c3", "Undo a cut without losing the marker", "Film Cutter", .claude, 0.18), ("c4", "Test the new timeline with nine clips", "Film Cutter", .claude, 0.14), ("c5", "Loudness check before export", "Film Cutter", .codex, 0.1)]
        case .mac: [("pro", "Pro", "MacBook Pro", nil, 0.71), ("mini", "mini", "Mac mini", nil, 0.29)]
        case .provider: [("claude", "Claude", nil, .claude, 0.62), ("codex", "Codex", nil, .codex, 0.33), ("antigravity", "Antigravity", nil, .antigravity, 0.05)]
        default: [("claude/a", "Studio", "Max", .claude, 0.41), ("codex/a", "sam.taylor@example.com", "Plus", .codex, 0.31), ("claude/b", "sam@example.com", "Max", .claude, 0.2), ("", "Account not known", nil, .claude, 0.08)]
        }
        let shown = who.filter { row in
            if q.by == .model, let model = q.model, row.id != model { return false }
            guard let provider = row.provider else { return true }
            return (q.provider == nil || q.provider == provider) && q.providers?.contains(provider) != false
        }
        var made = parts(shown); let from = bars[0].from
        // Efforts under a model: whole numbers of the row's own use, the rest in the last one.
        let modes: [String: [(effort: String?, fast: Bool?, share: Double)]] = q.by == .model ? ["claude-opus-5-5": [("xhigh", nil, 0.58), ("high", nil, 0.27), ("high", true, 0.15)], "gpt-6.3-astra": [("high", nil, 0.72), ("medium", nil, 0.28)]] : [:]
        for i in made.rows.indices {
            guard let split = modes[made.rows[i].id] else { continue }
            let f = made.rows[i].figures, usd = f.cost.usd ?? 0
            made.rows[i].variants = split.map { m in .init(effort: m.effort, fast: m.fast, ids: [made.rows[i].id], figures: figures(Double(f.tokens.total) * m.share, usd / Double(max(1, f.tokens.total)))) }
        }
        var before: UsagePrevious?
        if read >= 30 {
// Up to the same time of the day before, as the helper counts it.
            let end = isDay ? now.timeIntervalSince(from) : Double(n) * 86400, many = bars.count, busy = (0..<many).map { 0.3 + 1.4 * pow(sin(Double($0) * 0.8 + 1), 2) }, whole = busy.reduce(0, +); var sofar = 0.0
            var l = UsageLine(id: "", bars: many), f = UsageFigures(); for i in 0..<many { let next = i == many - 1 ? whole : sofar + busy[i], g = figures(total * 0.84 * next / whole, 6.6e-7, after: total * 0.84 * sofar / whole); sofar = next; f += g; l.add(g, at: i) }
            let back = from.addingTimeInterval(-Double(n) * 86400); before = UsagePrevious(from: back, to: back.addingTimeInterval(end), figures: f); before!.line = l
        }
        var r = UsageReport(query: q, from: from, to: now, zone: TimeZone.current.identifier, hourly: hourly, total: all, previous: before, bars: bars, rows: made.rows,
                           coverage: UsageCoverage(read == 0 ? [.init(id: "pro", title: "Pro", state: .live, filesLeft: 6120), .init(id: "mini", title: "mini"), .init(id: "air", title: "Air")] : [.init(id: "pro", title: "Pro", complete: read == 30, from: read == 30 ? nil : now.addingTimeInterval(-Double(read) * 86400), to: now, state: .live, filesLeft: read == 30 ? 0 : 4180), .init(id: "mini", title: "mini", complete: true, to: now, state: .live), read == 30 ? .init(id: "air", title: "Air", complete: true, to: now.addingTimeInterval(-14 * 3600), state: .lastKnown) : .init(id: "air", title: "Air")]))
        r.lines = made.lines; return r
    }
}

extension DashReads {
    /// Fills everything a page can ask for, so a picture needs no helper.
    func fill(_ now: Date, read: Int = 30) {
        let zone = TimeZone.current.identifier, today = Calendar.current.startOfDay(for: now), last = Calendar.current.date(byAdding: .day, value: 1, to: today)!
        for g in DashStore.groups { for r in [UsageRange.days7, .days30] { var q = UsageQuery(r, by: g, compare: true, zone: zone); q.lines = true; keep(DashPreview.report(q, now, read: read), for: q) }; var q = UsageQuery(.custom, from: today, to: last, by: g, compare: true, zone: zone); q.lines = true; keep(DashPreview.report(q, now, read: read), for: q) }
        for x in WorkPicture.Span.allCases { keep(DashPreview.report(x.query, now), for: x.query) }
        keep(stops: DashPreview.stops(now), on: nil, .week); keep(events: DashPreview.events(now), .day)
        keep(hits: [.init(id: "h1", kind: "chat", title: "Fix the colour match on imported clips", snippet: "The build stops at signing. There is no signing certificate in the keychain of a session over SSH, so I left that step out.", at: now.addingTimeInterval(-3 * 3600), mac: "pro", run: "r1"), .init(id: "h2", kind: "chat", title: "Set up the mini for builds", snippet: "Unlock the keychain once after a restart, then the signing certificate can be read.", at: now.addingTimeInterval(-60 * 3600), mac: "pro", run: "r8")])
        func line(_ hours: Double, _ step: Double, _ f: (Double) -> Double?) -> [SeriesPoint] { stride(from: hours, through: 0, by: -step).map { SeriesPoint(at: now.addingTimeInterval(-$0 * 3600), value: f($0)) } }
        func put(_ name: String, _ hours: Double, _ step: Double, _ f: (Double) -> Double?) { keep(line(hours, step, f), for: name, from: now.addingTimeInterval(-hours * 3600), to: now) }
        func busy(_ h: Double) -> Double { h < 1.6 ? 1 : h > 9 && h < 13.5 ? 0.8 : h > 17 ? 0.35 : 0.12 }
        func noise(_ h: Double, _ k: Double) -> Double { 0.5 + 0.28 * sin(h * k) + 0.22 * sin(h * k * 2.7 + 1) }
        let gap: (Double) -> Bool = { $0 > 14.5 && $0 < 16.2 }
        for (mac, k) in [("pro", 1.0), ("mini", 0.45)] + (model.fleet?.macs ?? []).enumerated().filter { $0.element.state == .live && !["pro", "mini"].contains($0.element.id) }.map { ($1.id, [0.3, 0.7, 0.55, 0.85][$0 % 4]) } {
            put("cpu/\(mac)", 24, 0.05) { gap($0) ? nil : min(100, k * (busy($0) * 60 + 30 * noise($0, 7))) }
            put("pcores/\(mac)", 24, 0.05) { gap($0) ? nil : min(100, k * (busy($0) * 72 + 34 * noise($0, 7))) }
            put("pressure/\(mac)", 24, 0.05) { gap($0) ? nil : min(97, 38 * k + busy($0) * 46 * k + 9 * noise($0, 3)) }
            put("swap/\(mac)", 24, 0.05) { gap($0) ? nil : k < 1 ? 0 : max(0, busy($0) * 70 * noise($0, 9) - 14) }
            put("gpu/\(mac)", 24, 0.05) { gap($0) ? nil : 48 * noise($0, 4) * (k + 0.3) }
            put("heat/\(mac)", 24, 0.05) { gap($0) ? nil : k == 1 && busy($0) > 0.7 && noise($0, 3) > 0.55 ? 2 : 0 }
            put("agents/\(mac)", 168, 0.05) { h in gap(h) ? nil : h < 0.6 ? 2 : (5 * noise(h, k) * (k + 0.2) * (h > 5 && h < 13 ? 0.3 : 1)).rounded() }
            put("room/\(mac)", 168, 0.05) { h in
                if gap(h) { return nil }
                if h > 24 { return noise(h, 0.7) > 0.88 ? 2 : noise(h, 0.7) > 0.7 ? 1 : 0 }
                return k < 1 ? 0 : busy(h) >= 1 ? 1 : busy(h) > 0.7 ? (noise(h, 2) > 0.7 ? 2 : 1) : 0
            }
        }
        if track("cpu/air") == nil { for n in ["cpu", "room", "heat"] { keep([], for: "\(n)/air", from: now.addingTimeInterval(-86400), to: now) } }
        for m in model.fleet?.macs ?? [] { for d in m.drives { let end = Double(d.spareBytes) / 1e9; put("disk/\(m.id)/\(d.id)", 168, 0.05) { h in gap(h) ? nil : ((end + (end < 40 ? 9 : 60) * (1 - cos(h / 9)) + (h > 60 ? 6 : 0) - (h > 26 && h < 31 && end < 40 ? 27 : 0)) * 10).rounded() / 10 } } }
        for a in model.fleet?.accounts ?? [] { for w in a.limits.value ?? [] { let end = w.usedPercent ?? 0, back = min(w.durationSeconds ?? 168 * 3600, 168 * 3600) / 3600; put("usage/\(a.id)/\(w.id)", 168, back < 10 ? 0.1 : 0.5) { h in if gap(h) { return nil }; if w.id == "5h" && a.id == "claude/a" && (35...39).contains(h) { return 100 }; // From nothing at its start to what it says now, faster on some days than on others.
            let gone = max(0.1, back - (w.resetsAt ?? now).timeIntervalSince(now) / 3600), here = h < gone, x = here ? 1 - h / gone : 1 - ((h - gone) / back).truncatingRemainder(dividingBy: 1); return max(0, (here ? end : 62) * (x + 0.075 * sin(x * 12.566))) } } }
        keep(periods: PagesPreview.periods(model.fleet?.accounts ?? [], now)); keep(DashPreview.review(now)); keep(copies: DashPreview.copies(now)); keep(saved: DashPreview.found(now))
    }
}
extension DashPreview {
    static func copies(_ now: Date, on: Bool = true, paused: Bool = false) -> HistoryReport {
        func ago(_ h: Double) -> Date { now.addingTimeInterval(-h * 3600) }
        var s = CopiesStatus(); s.kinds = [CopyKind(provider: .claude, kind: .chats, can: true, kept: true, found: 42, note: nil), CopyKind(provider: .claude, kind: .subagents, can: true, kept: true, found: 310, note: nil), CopyKind(provider: .codex, kind: .chats, can: true, kept: true, found: 58, note: nil), CopyKind(provider: .claude, kind: .plans, can: true, kept: true, found: 12, note: nil), CopyKind(provider: .claude, kind: .memories, can: true, kept: true, found: 9, note: nil), CopyKind(provider: .codex, kind: .skills, can: true, kept: false, found: 6, note: nil)]
        if on {
            s.place = CopyPlace(id: "unas", title: "UNAS", kind: "network", path: "/Volumes/Archive/history/pro", connected: true, freeBytes: 11_200_000_000_000, keepFreeBytes: 100_000_000_000); s.lastChecked = ago(paused ? 5 : 1.2)
            s.counts.items = 410; s.counts.versions = 612; s.counts.bytes = 6_400_000_000; s.counts.gone = 5; s.leftOut = [CopyLeft("private", 2)]
            s.job = CopyJob(id: "j_1", state: "checked", why: "schedule", startedAt: ago(paused ? 5.1 : 1.3), finishedAt: ago(paused ? 5 : 1.2), checked: 14, skipped: 2)
            if paused { s.counts.uncopied = 9; s.gap = .init(from: ago(5), to: nil, why: "Saving is paused.") }
        }
        return HistoryReport(mac: "pro", on: on, state: !on ? "off" : paused ? "paused" : "checked", message: !on ? "Nothing is saved until you choose what to keep." : paused ? "9 chats changed since they were last saved." : "Every chosen chat is saved.", status: s, fields: [], next: on && !paused ? now.addingTimeInterval(2.8 * 3600) : nil, waitingFor: nil, endSignals: [:], earlier: nil, changes: [], paused: paused)
    }
    static func found(_ now: Date) -> HistoryFound {
        func ago(_ h: Double) -> Date { now.addingTimeInterval(-h * 3600) }
        func line(_ id: String, _ h: Double) -> CopyVersionLine { .init(id: id, checkedAt: ago(h), lastAt: ago(h), bytes: 90_000, waiting: false, here: true) }
        return HistoryFound(items: [
            FoundCopy(id: "v_1", chat: "r1", provider: "codex", kind: "chats", title: "Fix the colour match on imported clips", project: "Film Cutter", mac: "pro", startedAt: ago(7), lastAt: ago(5), snippet: "The build needs a signing certificate that this Mac does not have.", here: true, place: "UNAS", versions: [line("v_1", 5), line("v_0", 6)]),
            FoundCopy(id: "v_2", chat: "r3", provider: "claude", kind: "chats", title: "Set up the mini for builds", project: "Agent Helper", mac: "mini", startedAt: ago(420), lastAt: ago(410), snippet: "Unlock the keychain once after a restart, then signing works over SSH.", here: true, place: "UNAS", versions: [line("v_2", 410)])])
    }
    static func stops(_ now: Date) -> [BlockedGroup] { fleet(now, trouble: false).macs.flatMap { $0.blocked ?? [] }.filter { $0.mac == "pro" } }
    static func events(_ now: Date) -> [EventItem] {
        let all: [(Double, String, String, String, Said?)] = [
            (0.2, "pro", "sync", "Sync ended. Nothing changed.", Said("event.sync.done")), (0.6, "mini", "agent", "Claude Code started.", Said("event.agent.started", .text("Claude Code"), .text("Renders"))),
            (1.1, "pro", "hold", "Codex is holding Pro.", Said("event.hold.until", .text("Codex"), .time(now.addingTimeInterval(5400)))), (2.4, "pro", "limit", "Claude Week is 80% used.", Said("event.limit.week", .text("claude/a"), .percent(80))),
            (3.1, "pro", "drive", "Drive \"Work SSD\" connected.", Said("event.drive.on", .text("Work SSD"))), (5, "pro", "tools", "An app or a command changed version.", Said("event.tools.version")),
            (7.8, "mini", "backup", "4 new versions saved and checked.", Said("event.saved.all")), (9.2, "pro", "agent", "Codex stopped.", Said("event.agent.stopped", .text("Codex"), .text("Website"))),
            // From a Mac with an older helper: words alone, and an address in them.
            (12.5, "pro", "limit", "Codex “sam.taylor@example.com” started a new week.", nil), (20.2, "air", "mac", "Air has stopped replying.", Said("event.mac.gone")), (21, "pro", "setting", "The owner changed sync.every_min.", Said("event.setting.changed", .text("owner"))),
        ]
        return all.enumerated().map { i, e in EventItem(id: "e\(i)", at: now.addingTimeInterval(-e.0 * 3600), mac: e.1, kind: e.2, text: e.3, said: e.4) }
    }
    static func review(_ now: Date) -> SetupReview {
        func ago(_ h: Double) -> Date { now.addingTimeInterval(-h * 3600) }
        var n = 0
        func find(_ g: String, _ kind: String, _ path: String, _ line: Int?, _ what: String, _ why: String, keep: Bool? = nil, source: String? = nil, also: [String]? = nil) -> SetupReview.Finding { n += 1; return .init(id: "f\(n)", group: g, kind: kind, path: path, line: line, what: what, why: why, keep: keep, source: source, checked: source == nil ? nil : Day("2026-12-20"), also: also) }
        let claude = "https://docs.claude.com/en/docs/about-claude/model-deprecations", findings = [
            find("breaks", "model", "~/.claude/settings.json", 4, "claude-opus-4-1", "This model was retired, so a session that asks for it stops with an error.", source: claude),
            find("breaks", "setting", "~/.codex/config.toml", 12, "model_verbosity = \"high\"", "Codex no longer reads this setting.", source: "https://developers.openai.com/codex/config"),
            find("conflict", "roles", "~/Developer/AgentHelper/AGENTS.md", 18, "Use Opus for review", "Another file gives review to a different model: ~/.claude/CLAUDE.md, line 22."),
            find("stale", "advice", "~/Developer/FilmCutter/AGENTS.md", 31, "Think step by step before every edit", "Newer models plan on their own. The maker suggests trying without it.", source: "https://docs.claude.com/en/docs/build-with-claude/prompt-engineering", also: ["~/Developer/Website/AGENTS.md"]),
            find("stale", "path", "~/Developer/FilmCutter/AGENTS.md", 47, "docs/old-plan.md", "There is no file here."),
            find("stale", "command", "~/.claude/commands/review.md", 3, "/compact now", "This command was renamed.", source: claude),
            find("info", "size", "~/Developer/AgentHelper/AGENTS.md", nil, "about 6.1K tokens", "Loaded in every session in this project."),
            find("info", "rule", "~/.claude/CLAUDE.md", 9, "Never publish a release without asking me", "", keep: true), find("info", "rule", "~/.claude/CLAUDE.md", 11, "Never read out or send keys, tokens or logins", "", keep: true), find("info", "rule", "~/Developer/AgentHelper/AGENTS.md", 26, "Never delete an owner’s file. Set it aside", "", keep: true),
        ]
        let now1: [String: String] = ["claude.version": "2.1.358", "claude.model": "claude-opus-5-5", "claude.effort": "high", "codex.version": "0.171.0", "codex.model": "gpt-6.3-astra", "codex.effort": "medium"]
        let logs: [SetupReview.Log] = [
            .init(mac: "pro", title: "Pro", since: ago(300), now: now1, changes: [.init(at: ago(5), key: "claude.version", was: "2.1.351", now: "2.1.358"), .init(at: ago(29), key: "codex.list.gpt-6.3-astra", was: "medium|272000|a1|18200|low,medium,high", now: "low|400000|b2|15100|low,medium,high"), .init(at: ago(52), key: "claude.model", was: "claude-opus-5", now: "claude-opus-5-5")], used: [.init(at: ago(51), tool: "claude", kind: "model", value: "claude-opus-5-5")]),
            .init(mac: "mini", title: "mini", since: ago(280), now: now1, changes: [.init(at: ago(4.8), key: "claude.version", was: "2.1.351", now: "2.1.358")], used: []),
        ]
        return SetupReview(scan: .init(files: 64, projects: (0..<11).map { "p\($0)" }, findings: findings, unread: []), logs: logs,
                           notes: [StaleItem("n1", .note, .claude, ["claude-opus-5-5"], "What changes in how Opus 5.5 follows instructions", source: "https://docs.claude.com/en/docs/about-claude/models/whats-new"), StaleItem("n2", .note, .codex, ["gpt-6.3-astra"], "Moving prompts to GPT-6.3 Astra", source: "https://developers.openai.com/cookbook/gpt-6-3-astra")],
                           tools: [StaleItem("t1", .tool, .claude, ["/doctor prompt-audit"], "Checks instructions, skills and agents, and shows its changes before making any.", source: "https://code.claude.com/docs/en/commands"), StaleItem("t2", .tool, .codex, ["$openai-docs migrate this project to"], "OpenAI’s own skill for moving prompts to a named model.", source: "https://developers.openai.com/codex/skills")], missing: true, readAt: ago(0.1))
    }
}
extension AppRoots {
    /// The states of Watch, and one of them made anew, for the run that presses and reads every control.
    public static var watchNames: [String] { WatchPreview.allCases.map(\.rawValue) }
    public static func watch(_ name: String) -> AnyView? { WatchPreview(rawValue: name)?.view() }
}

extension DashStore {
    /// Derive preview squares from the very same sample bars as the chart.
    func seedActivity() {
        guard model.isPreview, let ask = linkedActivityAsk, let r = reads.usage(query) else { return }
        let c = Calendar.current, start = c.startOfDay(for: r.from)
        let groups = Dictionary(grouping: r.bars) { c.dateComponents([.day], from: start, to: c.startOfDay(for: $0.from)).day ?? 0 }
        let days: [UsageYear.Day] = groups.compactMap { index, bars in
            let tokens = bars.reduce(0) { $0 + $1.figures.tokens.total }
            guard tokens > 0 else { return nil }
            let usd = bars.compactMap { $0.figures.cost.usd }.reduce(0, +)
            return .init(n: index, tokens: tokens, chats: max(1, (r.total.chats ?? 0) / max(1, groups.count)), usd: usd,
                         isFloor: bars.contains { !$0.counted || $0.figures.cost.isFloor } ? true : nil)
        }
        let y = UsageYear(from: r.from, to: r.to, zone: r.zone, first: r.from, days: days, models: [],
                          distinctChats: r.total.chats ?? 0, now: clock()) { groups[$0]?.allSatisfy(\.counted) == true }
        model.years.keep(y, for: ask)
    }
}
