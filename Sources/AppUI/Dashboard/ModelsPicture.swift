import Foundation
import HelperCore

/// The parts of `setup-scan`, `changes` and `switch` that the window draws. Anything else in the answers is left alone.
struct SetupReview: Sendable {
    struct Finding: Decodable, Sendable { var id: String, group: String, kind: String, path: String, line: Int?, what: String, why: String, keep: Bool?, source: String?, checked: Day?, also: [String]? }
    struct Scan: Decodable, Sendable { var files: Int, projects: [String], findings: [Finding], unread: [String] }
    struct Change: Decodable, Sendable { var at: Date, key: String, was: String?, now: String? }
    struct Use: Decodable, Sendable { var at: Date, tool: String, kind: String, value: String }
    struct Log: Decodable, Sendable { var mac: String, title: String, since: Date?, now: [String: String], changes: [Change], used: [Use] }
    struct Switch: Decodable, Sendable { var changes: [Log], notes: [StaleItem], tools: [StaleItem] }
    var scan: Scan?, logs: [Log]?, notes: [StaleItem]?, tools: [StaleItem]?
    var missing = false                  // a Mac did not answer, so its changes are its last known ones or not known
    var readAt = Date()
}

/// What to look at when a model changes. It proposes, and never edits.
struct ModelsPicture: Equatable {
    enum Group: String, CaseIterable, Identifiable { case breaks, conflict, stale, info, keep; var id: String { rawValue } }
    struct Finding: Equatable, Identifiable { var id: String, place: String, path: String, line: Int?, what: String, why: String, also: String?, maker: Maker? }
    struct Maker: Equatable { var url: URL, label: String }
    struct File: Equatable, Identifiable { var id: String, findings: [Finding] }
    struct Change: Equatable, Identifiable { var id: String, title: String, what: String, time: String, provider: Provider? }
    struct Day: Equatable, Identifiable { var id: Date, title: String, changes: [Change] }
    struct Setting: Equatable, Identifiable { var id: String, provider: Provider?, value: String }
    struct Mac: Equatable, Identifiable { var id: String, title: String, settings: [Setting], since: String? }
    struct Command: Equatable, Identifiable { var id: String, provider: Provider, text: String, why: String, maker: Maker? }
    var phase = OverviewPicture.Phase.reading
    var counts: [Group: Int] = [:], group = Group.breaks
    /// Every group with its files, in the order the helper ranked them.
    var all: [Group: [File]] = [:]
    var files: [File] { all[group] ?? [] }
    func findings(_ g: Group) -> [Finding] { (all[g] ?? []).flatMap(\.findings) }
    /// Neither what is only good to know nor a rule that stays.
    var toCheck: Int { [.breaks, .conflict, .stale].reduce(0) { $0 + (counts[$1] ?? 0) } }
    var readNote = "", unread: String?, isScanning = false, problem: String?
    var days: [Day]?, macs: [Mac] = [], missing = false
    var notes: [Command] = [], tools: [Command] = []

    init() {}
    init(_ r: SetupReview?, _ f: DashFacts?, group g: Group?, isScanning: Bool, problem: String?, isDown: Bool, shown: ProvidersShown = .init(), now: Date) {
        self.isScanning = isScanning; self.problem = problem
        guard let r else { phase = isDown ? .down : .reading; return }
        phase = .ready
        if let s = r.scan {
            let all = Dictionary(grouping: s.findings) { Self.group($0) }; counts = all.mapValues(\.count); for x in Group.allCases where counts[x] == nil { counts[x] = 0 }
            group = g ?? Group.allCases.first { counts[$0, default: 0] > 0 } ?? .breaks
            // One heading for each file, in the order the helper ranked them.
            for g in Group.allCases {
                var order: [String] = [], by: [String: [Finding]] = [:]
                for (i, x) in (all[g] ?? []).enumerated() { if by[x.path] == nil { order.append(x.path) }; by[x.path, default: []].append(Self.finding(x, i, g)) }
                self.all[g] = order.map { .init(id: $0, findings: by[$0]!) }
            }
            readNote = DashWords.readFiles(s.files, s.projects.count, PanelWords.when(r.readAt, now: now)); unread = s.unread.isEmpty ? nil : DashWords.couldNotRead(s.unread.count)
        }
        if let logs = r.logs {
            missing = r.missing; days = Self.days(logs, f, now: now)
            macs = logs.map { l in .init(id: l.mac, title: f?.panel.short(l.mac) ?? Text.safe(l.title, max: 30), settings: Self.settings(l.now, shown), since: l.since.map { DashWords.recordFrom(PanelWords.when($0, now: now)) }) }
        }
        notes = (r.notes ?? []).map { .init(id: $0.id, provider: $0.provider, text: "", why: Text.safe($0.why, max: 200), maker: Self.maker($0.source, $0.checked)) }
        // The new model's name comes from this Mac's own settings, so the line is ready to paste.
        tools = (r.tools ?? []).compactMap { t in t.match.first.map { m in let to = t.provider == .codex ? r.logs?.first?.now["codex.model"].map { " " + Text.safe($0, max: 40) } ?? "" : ""; return .init(id: t.id, provider: t.provider, text: Text.safe(m, max: 120) + to, why: Text.safe(t.why, max: 200), maker: Self.maker(t.source, t.checked)) } }
    }

    static func group(_ f: SetupReview.Finding) -> Group { f.keep == true ? .keep : Group(rawValue: f.group) ?? .info }
    /// A safety rule is shown as a rule to keep: no reason to change it, and no maker's page that might read like one.
    private static func finding(_ f: SetupReview.Finding, _ i: Int, _ g: Group) -> Finding {
        .init(id: "\(g.rawValue)\(i)", place: f.line.map(DashWords.line) ?? DashWords.wholeFile, path: f.path, line: f.line, what: Text.safe(f.what, max: 240), why: g == .keep ? "" : Text.safe(f.why, max: 300), also: f.also.flatMap { $0.isEmpty ? nil : DashWords.alsoIn($0.map { Text.safe($0, max: 80) }) }, maker: g == .keep || f.kind == "rule" ? nil : f.source.flatMap { maker($0, f.checked) })
    }
    static func maker(_ s: String, _ day: HelperCore.Day?) -> Maker? {
        guard let u = URL(string: s), u.scheme == "https", let h = u.host() else { return nil }
        return .init(url: u, label: DashWords.makersPage(h.hasPrefix("www.") ? String(h.dropFirst(4)) : h, day.map { $0.start.formatted(Date.FormatStyle(locale: Figures.locale, timeZone: .gmt).day().month(.abbreviated).year()) }))
    }
    private static func settings(_ now: [String: String], _ shown: ProvidersShown) -> [Setting] {
        shown.all.compactMap { p in
            let k = p.rawValue, v = PanelWords.join([now["\(k).version"], now["\(k).model"].map(model), now["\(k).effort"].map(DashWords.effortOf)].map { $0.map { Text.safe($0, max: 40) } }); return v.isEmpty ? nil : .init(id: k, provider: p, value: v)
        }
    }
    private static func days(_ logs: [SetupReview.Log], _ f: DashFacts?, now: Date) -> [Day] {
        struct Item { var at: Date, key: String, title: String, what: String, mac: String }
        var all: [Item] = []
        for l in logs {
            let mac = f?.panel.short(l.mac) ?? Text.safe(l.title, max: 30)
            // Two versions of one tool can write the same list in turn, which is one thing to say, not twenty.
            for (k, c) in Dictionary(grouping: l.changes, by: \.key) {
                let c = c.sorted { $0.at > $1.at }
                if c.count > 3 { all.append(.init(at: c[0].at, key: k, title: title(k), what: DashWords.changedTimes(c.count), mac: mac)) } else { all += c.map { .init(at: $0.at, key: k, title: title(k), what: what($0), mac: mac) } }
            }
            all += l.used.map { .init(at: $0.at, key: "\($0.tool).use", title: DashWords.firstUse($0.kind == "version" ? "\(DashFacts.tool($0.tool)) \(Text.safe($0.value, max: 40))" : model($0.value)), what: "", mac: mac) }
        }
        return Dictionary(grouping: all) { Calendar.current.startOfDay(for: $0.at) }.sorted { $0.key > $1.key }.map { d, items in
            // The same change on several Macs that day is one line.
            let one = Dictionary(grouping: items) { [$0.key, $0.title, $0.what] }.values.map { g in (g.max { $0.at < $1.at }!, Array(Set(g.map(\.mac))).sorted()) }.sorted { ($0.0.at, $0.0.key) > ($1.0.at, $1.0.key) }
            return .init(id: d, title: Figures.weekday(d), changes: one.enumerated().map { i, x in .init(id: "\(d.timeIntervalSince1970)\(i)", title: x.0.title, what: x.0.what, time: PanelWords.join([PanelWords.list(x.1), PanelWords.clock(x.0.at)]), provider: Provider(rawValue: x.0.key.split(separator: ".").first.map(String.init) ?? "")) })
        }
    }
    /// A model is called here what it is called in History.
    static func model(_ id: String) -> String { ChatLine.short(Text.safe(id, max: 40)) }
    /// "claude.effort.opus" is the effort Claude Code uses for that model.
    static func title(_ key: String) -> String {
        let p = key.split(separator: ".", maxSplits: 2).map(String.init), t = p.first == "claude" ? "Claude Code" : p.first.map(DashFacts.tool) ?? "", rest = p.count > 2 ? model(p[2]) : nil
        switch p.count > 1 ? p[1] : "" { case "version": return t; case "model": return say("ModelsPicture.model.defaultModel", t); case "effort": return rest.map { say("ModelsPicture.effort.model", t, $0) } ?? say("ModelsPicture.effort", t); default: return rest.map { say("ModelsPicture.list.model", t, $0) } ?? say("ModelsPicture.list", t) }
    }
    /// Codex keeps five things about a model in one value: default effort, context, a mark of its instructions, their length and the efforts it takes.
    static func what(_ c: SetupReview.Change) -> String {
        guard c.key.hasPrefix("codex.list."), let was = c.was, let now = c.now else {
            if c.key.hasPrefix("codex.list.") { return c.was == nil ? DashWords.wasAdded : DashWords.wasRemoved }
            let isModel = c.key.hasSuffix(".model"), name = { (s: String) in isModel ? model(s) : Text.safe(s, max: 40) }
            return DashWords.changedTo(c.was.map(name), c.now.map(name), installed: c.key.hasSuffix(".version"))
        }
        let a = was.components(separatedBy: "|"), b = now.components(separatedBy: "|"); guard a.count == 5, b.count == 5 else { return DashWords.wasChanged }
        func w(_ s: String) -> String { s.isEmpty ? DashWords.notRecorded : Text.safe(s, max: 40) }
        func size(_ s: String) -> String { Int(s).map(Figures.tokens) ?? w(s) }
        var o: [String] = []
        if a[0] != b[0] { o.append(say("ModelsPicture.defaultEffortTo", w(a[0]), w(b[0]))) }; if a[1] != b[1] { o.append(say("ModelsPicture.contextToTokens", size(a[1]), size(b[1]))) }
        if a[2] != b[2] { o.append(DashWords.newInstructions) }; if a[4] != b[4] { o.append(say("ModelsPicture.effortsNow", w(b[4]))) }
        return o.isEmpty ? DashWords.wasChanged : PanelWords.join(o)
    }
}
