import CryptoKit
import Foundation
import HelperCore

/// Codex's own list of models: ids, efforts, context size, and a mark of the built-in instructions. Never their words, and nothing else in the file.
enum CodexList {
    static let largest = 8_000_000
    struct Model: Codable, Sendable, Equatable { var hash: String, chars: Int, efforts: [String], context: Int?, effort: String? }
    private struct File: Decodable { var models: [Item] }
    private struct Item: Decodable {
        struct Level: Decodable { var effort: String }
        var slug: String, default_reasoning_level: String?, supported_reasoning_levels: [Level]?, context_window: Int?, model_messages: JSONValue?, base_instructions: String?
    }
    /// A mark of some text. It tells capitals apart and cannot be turned back into the words.
    static func digest(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() }
    /// Marks made before this one was in use start without it, and are not compared with it.
    static let mark = "v2-"
    private static let order = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]
    /// `partial`: something in the list was not a plain model or effort name, and was left out.
    static func read(_ d: [UInt8]) throws -> (models: [String: Model], partial: Bool) {
        let f = try JSONDecoder().decode(File.self, from: Data(d)), good = f.models.filter { SetupScan.isWord($0.slug) }; var partial = good.count != f.models.count
        let all = good.map { m in
            var words: [String] = [m.base_instructions].compactMap { $0 }
            func walk(_ v: JSONValue, _ at: String) { switch v { case .string(let s): words.append(at + "=" + s); case .object(let o): for k in o.keys.sorted() { walk(o[k]!, at + "/" + k) }; case .array(let a): for (i, x) in a.enumerated() { walk(x, "\(at)/\(i)") }; default: break } }
            if let v = m.model_messages { walk(v, "") }
            let text = words.joined(separator: "\n"), given = (m.supported_reasoning_levels ?? []).map(\.effort), efforts = Set(given.filter(SetupScan.isEffort)), first = m.default_reasoning_level.flatMap { SetupScan.isEffort($0) ? $0 : nil }
            if !given.allSatisfy(SetupScan.isEffort) || first != m.default_reasoning_level { partial = true }
            // In one order, so the maker listing the same efforts another way is not a change.
            func place(_ e: String) -> Int { order.firstIndex(of: e) ?? order.count }
            return (m.slug, Model(hash: mark + digest(text), chars: text.count, efforts: efforts.sorted { (place($0), $0) < (place($1), $1) }, context: m.context_window, effort: first))
        }
        return (Dictionary(all, uniquingKeysWith: { a, _ in a }), partial)
    }
}

/// One thing that changed in the tools on a Mac. `at` is when it was noticed, between two looks.
struct ToolChange: Codable, Sendable, Equatable { var at: Date, key: String, was: String?, now: String? }
/// What a Mac says about its tools. `since` is when its record began: before that nothing is known.
struct ToolLog: Codable, Sendable {
    /// `at` is the first reply, when the counter has it. Otherwise it is the end of the first chat it was seen in and `start` is when that chat began: which moment in between is not known.
    /// `reported`: the reply named the model itself. False: it was asked for or carried on from before. Nil: not known.
    struct Use: Codable, Sendable { var at: Date, tool: String, kind: String, value: String; var start: Date?; var reported: Bool? }
    /// One file or program that is watched: when it was last read, and why not since.
    struct Source: Codable, Sendable { var name: String, readAt: Date?, triedAt: Date?, why: String? }
    var mac: String, title: String, since: Date?, now: [String: String], changes: [ToolChange], used: [Use]
    var usedSince: Date?
    var sources: [Source]?
    var from: Date?                       // the start of the time asked about
    var readAt: Date?                     // when this Mac gave it
    var saved: Bool?                      // true: that Mac did not answer now, and this is what it said at `readAt`
    var more: Int?                        // changes and uses left out of a long list

    private static let tools: Set = ["claude", "codex", "antigravity"]
    /// Only what this record is meant to hold, whoever wrote it: an older version, or another Mac.
    func checked() -> ToolLog {
        func value(_ k: String, _ v: String?) -> String? {
            guard let v else { return nil }
            if k.hasPrefix("codex.list.") {
                let p = v.components(separatedBy: "|"); guard p.count == 5 else { return nil }
                let e = p[4].split(separator: ",").map(String.init).filter(SetupScan.isEffort)
                return [SetupScan.isEffort(p[0]) ? p[0] : "", Int(p[1]).map(String.init) ?? "", SetupScan.isWord(p[2]) ? p[2] : "", Int(p[3]).map(String.init) ?? "", e.joined(separator: ",")].joined(separator: "|")
            }
            if k.hasPrefix("tool.") { return v.components(separatedBy: ", ").allSatisfy { $0.wholeMatch(of: #/[0-9A-Za-z._+-]{1,40}(?: \([0-9A-Za-z._+-]{1,40}\))?/#) != nil } && v.utf8.count <= 200 && !SecretText.found(in: v) ? v : nil }
            if k.contains(".effort") { return SetupScan.isEffort(v) ? v : nil }
            return SetupScan.isWord(v) || k == "antigravity.model" && ToolWatch.isLabel(v) ? v : nil
        }
        func key(_ k: String) -> Bool { if k.hasPrefix("tool.") { return AgentTools.title(String(k.dropFirst(5))) != nil }; return SetupScan.isWord(k.hasPrefix("codex.list.") ? String(k.dropFirst(11)) : k) && Self.tools.contains(String(k.prefix { $0 != "." })) && k.utf8.count <= 100 }
        var o = self; o.now = now.reduce(into: [:]) { d, e in if key(e.key), let v = value(e.key, e.value) { d[e.key] = v } }
        o.changes = changes.compactMap { c in guard key(c.key) else { return nil }; let was = value(c.key, c.was), now = value(c.key, c.now); return was == nil && now == nil ? nil : ToolChange(at: c.at, key: c.key, was: was, now: now) }
        o.used = used.filter { Self.tools.contains($0.tool) && ["version", "model"].contains($0.kind) && SetupScan.isWord($0.value) }
        o.sources = sources?.filter { ToolWatch.names.contains($0.name) }.map { var s = $0; s.why = s.why.map { Text.safe($0, max: 80) }; return s }; return o
    }
}

/// One at a time, in turn, so two looks can never compare themselves with the same old state.
private actor Turn {
    private var last: Task<Void, Never>?
    func take<T: Sendable>(_ op: @escaping @Sendable () async throws -> T) async throws -> T {
        let before = last, t = Task(executorPreference: Lanes.work) { await before?.value; return try await op() }
        last = Task { _ = try? await t.value }; return try await t.value
    }
}

/// Notices when a tool, its settings or its model list changes. Files are compared by date, size and identity, and read only when those differ.
struct ToolWatch: Sendable {
    let places: SetupPlaces, db: Database
    private static let busy = InFlight(), turn = Turn()
    static let names: Set = ["claude", "codex", "antigravity", "claude settings", "codex settings", "codex list", "antigravity settings", "apps"]
    struct Reading: Codable { var ok: Date?, tried: Date?, why: String?, since: Date? }
    struct State: Codable { var since: Date?, seals: [String: String] = [:], now: [String: String] = [:], reads: [String: Reading]?; var gone: [String]? }
    private struct Unread: Error { var why: String }
    private struct Source { var name: String, file: String?, read: () throws -> (values: [String: String], partial: Bool) }

    /// Antigravity saves a model by its title, which has spaces.
    static func isLabel(_ s: String) -> Bool { s.range(of: #"^(?:Gemini|Claude|GPT)[ -][A-Za-z0-9 .()-]{1,40}$"#, options: .regularExpression) != nil && !SecretText.found(in: s) }
    private func sources() -> [Source] {
        let h = places.home, claude = h + "/.claude/settings.json", codex = h + "/.codex/config.toml", list = h + "/.codex/models_cache.json", gravity = h + "/.gemini/antigravity-cli/settings.json", app = places.apps + "/Antigravity.app/Contents/Info.plist"
        let eyes = SetupReader(places), safe = SafePath(home: h)
        func tool(_ n: String) -> String? { places.bins.lazy.compactMap { try? safe.resolve($0 + "/" + n) }.first }
        func bytes(_ p: String, _ kind: String, _ most: Int = SetupReader.maxFile) throws -> [UInt8] { if case .data(let d, _, _) = eyes.bytes(p, kinds: [kind], largest: most) { return d }; throw Unread(why: "could not be opened") }
        func parsed<T>(_ f: () throws -> T) throws -> T { do { return try f() } catch let u as Unread { throw u } catch { throw Unread(why: "could not be understood") } }
        func program(_ n: String) -> Source {
            let p = tool(n); return Source(name: n, file: p) { guard let p, let v = Self.version(p) else { throw Unread(why: "did not show its version") }; return ([n + ".version": v], false) }
        }
        return [
            program("claude"), program("codex"),
            Source(name: "antigravity", file: app) { try parsed {
                guard let o = try PropertyListSerialization.propertyList(from: Data(contentsOf: URL(fileURLWithPath: app)), format: nil) as? [String: Any], let v = o["CFBundleShortVersionString"] as? String, SetupScan.isWord(v) else { throw Unread(why: "did not show its version") }; return (["antigravity.version": v], false) } },
            Source(name: "claude settings", file: claude) { try parsed {
                let all = try Picker.json(bytes(claude, "json"), ["model": .text, "effortLevel": .text, "modelSettings": .inside(["*": .inside(["effortLevel": .text])])])
                var v: [String: String] = [:], partial = false
                for x in all {
                    let effort = x.path.last == "effortLevel"; guard effort ? SetupScan.isEffort(x.value) : SetupScan.isWord(x.value), x.path.count == 1 || SetupScan.isWord(x.path[1]) else { partial = true; continue }
                    v[x.path.count == 3 ? "claude.effort." + x.path[1] : effort ? "claude.effort" : "claude.model"] = x.value
                }
                return (v, partial) } },
            Source(name: "codex settings", file: codex) { try parsed {
                var v: [String: String] = [:], partial = false
                for x in try Picker.toml(bytes(codex, "toml"), ["model", "model_reasoning_effort"], tables: \.isEmpty) {
                    let effort = x.path[0] != "model"; guard effort ? SetupScan.isEffort(x.value) : SetupScan.isWord(x.value) else { partial = true; continue }; v[effort ? "codex.effort" : "codex.model"] = x.value
                }
                return (v, partial) } },
            Source(name: "codex list", file: list) { try parsed {
                let l = try CodexList.read(bytes(list, "json", CodexList.largest))
                return (l.models.reduce(into: [:]) { o, m in o["codex.list." + m.key] = [m.value.effort ?? "", m.value.context.map(String.init) ?? "", m.value.hash, String(m.value.chars), m.value.efforts.joined(separator: ",")].joined(separator: "|") }, l.partial) } },
            Source(name: "antigravity settings", file: gravity) { try parsed {
                guard let v = try Picker.json(bytes(gravity, "json"), ["model": .text]).last?.value else { return ([:], false) }
                return SetupScan.isWord(v) || Self.isLabel(v) ? (["antigravity.model": v], false) : ([:], true) } },
        ]
    }
    private static let owns: [String: @Sendable (String) -> Bool] = [
        "claude": { $0 == "claude.version" }, "codex": { $0 == "codex.version" }, "antigravity": { $0 == "antigravity.version" }, "claude settings": { $0 == "claude.model" || $0.hasPrefix("claude.effort") },
        "codex settings": { $0 == "codex.model" || $0 == "codex.effort" }, "codex list": { $0.hasPrefix("codex.list.") }, "antigravity settings": { $0 == "antigravity.model" }]
    /// Read from where the program is, without starting it: from a folder named after the version, or its package file.
    static func version(_ program: String) -> String? {
        if let v = ["claude", "codex"].lazy.compactMap({ ToolPath.version(of: program, command: $0) }).first { return v }
        var d = program
        while d.count > 1 {
            let n = (d as NSString).lastPathComponent; if n.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil { return n }
            if let s = Disk.info(d + "/package.json"), s.st_mode & S_IFMT == S_IFREG, s.st_size < 1_000_000, let j = try? Data(contentsOf: URL(fileURLWithPath: d + "/package.json")), let v = try? Picker.json([UInt8](j), ["version": .text]).last?.value, SetupScan.isWord(v) { return v }
            d = (d as NSString).deletingLastPathComponent
        }
        return nil
    }
    /// The same model entry before and after, when only the way it is marked or ordered is new.
    private static func isSame(_ key: String, _ a: String?, _ b: String?) -> Bool {
        if a == b { return true }; guard key.hasPrefix("codex.list."), let a, let b else { return false }
        var x = a.components(separatedBy: "|"), y = b.components(separatedBy: "|"); guard x.count == 5, y.count == 5 else { return false }
        x[4] = x[4].split(separator: ",").sorted().joined(separator: ","); y[4] = y[4].split(separator: ",").sorted().joined(separator: ",")
        if !x[2].hasPrefix(CodexList.mark) { x[2] = ""; y[2] = ""; x[3] = ""; y[3] = "" }; return x == y
    }

    // MARK: Apps, commands and developer tools
    /// Claude Code, Codex and Antigravity are followed above already.
    private static let unread = "?"       // it is here and its version was never read, so learning it later is no change. Never shown: see `checked`
    static let followed: Set = ["claude", "codex", "com.google.antigravity"]
    static func values(_ tools: [ToolVersion]) -> [String: String?] {
        Dictionary(grouping: tools.filter { !followed.contains($0.product) && AgentTools.title($0.product) != nil }, by: \.product).reduce(into: [:]) { o, e in
            // One whose version could not be read says nothing: the last known one stays.
            o["tool." + e.key] = .some(e.value.contains(where: \.isUnknown) ? nil : e.value.map(\.words).joined(separator: ", "))
        }
    }
    /// One dated row for each tool that is new, has another version or has gone. The first list only says how things are.
    @discardableResult func note(_ tools: [ToolVersion], now: Date = Date()) async throws -> Bool { try await Self.turn.take { try await self.noted(tools, now) } }
    private func noted(_ tools: [ToolVersion], _ now: Date) async throws -> Bool {
        let old = try await state(); var s = old ?? State(), reads = s.reads ?? [:], changes: [ToolChange] = []
        let new = Self.values(tools), first = reads["apps"] == nil, before = s.now.filter { $0.key.hasPrefix("tool.") }, absent = before.keys.filter { new[$0] == nil }.sorted()
        for (k, v) in new.sorted(by: { $0.key < $1.key }) {
            guard let v else { if before[k] == nil { s.now[k] = Self.unread }; continue }; guard v != before[k] else { continue }
            if !first, before[k] != Self.unread { changes.append(ToolChange(at: now, key: k, was: before[k], now: v)) }; s.now[k] = v
        }
        // An app that is being replaced is away for a moment. Only one that is missing twice in a row has gone.
        for k in absent where s.gone?.contains(k) == true { if before[k] != Self.unread { changes.append(ToolChange(at: now, key: k, was: before[k], now: nil)) }; s.now[k] = nil }
        let gone = absent.filter { s.now[$0] != nil }, moved = (s.gone ?? []) != gone; s.gone = gone.isEmpty ? nil : gone
        guard first || moved || !changes.isEmpty || reads["apps"]?.ok.map({ now.timeIntervalSince($0) > 1800 }) ?? true else { return false }
        reads["apps"] = Reading(ok: now, tried: now, since: first ? now : reads["apps"]?.since); s.reads = reads; if s.since == nil { s.since = now }
        let list = changes, saved = String(decoding: try Wire.encoder().encode(s), as: UTF8.self); try await prepare()
        try await db.transaction { d in
            for c in list { try d.run("INSERT INTO setup_change VALUES(?,?,?,?)", [.real(c.at.timeIntervalSince1970), .text(c.key), c.was.map { .text($0) } ?? .null, c.now.map { .text($0) } ?? .null]) }
            try d.set("setup.tools", saved)
        }
        return !list.isEmpty
    }

    private func state() async throws -> State? { try await db.get("setup.tools").flatMap { try? Wire.decoder().decode(State.self, from: Data($0.utf8)) } }
    /// The first change after a request says what was there until then. A missing "was" means it was installed later.
    static func appVersion(_ app: String, at: Date, _ db: isolated Database) throws -> String? {
        guard let brand = Brand.app(app) else { return nil }
        let bundle = (AgentTools.apps + AgentTools.developer).first { Brand.app($0.id) == brand }
        guard let id = bundle?.id ?? AgentTools.commands.first(where: { Brand.app($0.title) == brand })?.id else { return nil }
        let source = followed.contains(id) ? (id == "com.google.antigravity" ? "antigravity" : id) : "apps"
        let key = source == "apps" ? "tool." + id : source + ".version"
        guard let saved = try db.get("setup.tools"), let state = try? Wire.decoder().decode(State.self, from: Data(saved.utf8)),
              let since = state.since, at >= since, at >= (state.reads?[source]?.since ?? since) else { return nil }
        let next = try db.run("SELECT was FROM setup_change WHERE key=? AND at>? ORDER BY at,rowid LIMIT 1", [.text(key), .real(at.timeIntervalSince1970)]).first
        guard let value = next == nil ? state.now[key] : next?["was"]?.string, !value.contains(","), value != unread else { return nil }
        let version = value.components(separatedBy: " (").first ?? ""
        return SetupScan.isWord(version) && version.contains(where: \.isNumber) ? version : nil
    }
    /// Versions noted at the last look, for a scan that must not open anything else.
    func installed() async -> [ToolProduct: String] { let now = (try? await state())?.now ?? [:]; return [.claudeCode: now["claude.version"], .codex: now["codex.version"], .antigravity: now["antigravity.version"]].compactMapValues { $0 } }
    /// True when something was different. The first look only notes how things are.
    @discardableResult func look(now: Date = Date()) async throws -> Bool { try await Self.turn.take { try await self.compare(now) } }
    private func compare(_ now: Date) async throws -> Bool {
        let old = try await state(); var s = old ?? State(), reads = s.reads ?? [:], changes: [ToolChange] = [], keep = old == nil
        for x in sources() {
            var r = reads[x.name] ?? Reading(); let failed = r.why != nil
            func done(_ why: String?) {
                r.tried = now; r.why = why; if why == nil { if r.ok == nil { r.since = now }; r.ok = now }
                // Written when something is different, and otherwise twice an hour, so a quiet Mac stays quiet.
                if failed != (why != nil) || reads[x.name]?.ok.map({ now.timeIntervalSince($0) > 1800 }) ?? (why == nil) { keep = true }; reads[x.name] = r
            }
            var at = stat(); let gone = x.file.map { stat($0, &at) != 0 } ?? true, denied = gone && x.file != nil && errno != ENOENT && errno != ENOTDIR
            if denied { done("could not be opened"); continue }
            let seal = x.file.map { gone ? "\($0) none" : "\($0) \(at.st_size) \(at.st_mtimespec.tv_sec).\(at.st_mtimespec.tv_nsec) \(at.st_ctimespec.tv_sec).\(at.st_ctimespec.tv_nsec) \(at.st_ino)" } ?? "none"
            if old != nil, !failed, s.seals[x.name] == seal { done(nil); continue }
            // A file being written now is read at the next look, and its last good values stay, with their time. One that has gone takes its values with it.
            let v: [String: String]
            if gone { v = [:]; done(nil) } else { do { let got = try x.read(); v = got.values; done(got.partial ? "holds a value that was left out" : nil); if got.partial { r.ok = now; reads[x.name] = r } } catch { done((error as? Unread)?.why ?? "could not be read"); continue } }
            let first = s.seals[x.name] == nil; if s.seals[x.name] != seal { keep = true }; s.seals[x.name] = seal
            let mine = Self.owns[x.name]!, before = s.now.filter { mine($0.key) }
            for k in Set(before.keys).union(v.keys).sorted() where before[k] != v[k] { if !first, !Self.isSame(k, before[k], v[k]) { changes.append(ToolChange(at: now, key: k, was: before[k], now: v[k])) }; s.now[k] = v[k]; keep = true }
        }
        guard keep || !changes.isEmpty else { return false }
        if s.since == nil { s.since = now }; s.reads = reads
        let saved = String(decoding: try Wire.encoder().encode(s), as: UTF8.self), list = changes
        try await prepare()
        try await db.transaction { d in
            for c in list { try d.run("INSERT INTO setup_change VALUES(?,?,?,?)", [.real(c.at.timeIntervalSince1970), .text(c.key), c.was.map { .text($0) } ?? .null, c.now.map { .text($0) } ?? .null]) }
            try d.set("setup.tools", saved)
        }
        return !changes.isEmpty
    }
    private func prepare() async throws {
        try await db.run("CREATE TABLE IF NOT EXISTS setup_change(at REAL NOT NULL, key TEXT NOT NULL, was TEXT, now TEXT)")
        try await db.run("CREATE TABLE IF NOT EXISTS setup_use(tool TEXT NOT NULL, kind TEXT NOT NULL, value TEXT NOT NULL, first REAL NOT NULL, PRIMARY KEY(tool,kind,value))")
        let had = try await db.run("PRAGMA table_info(setup_use)").compactMap { $0["name"]?.string }
        for (c, kind) in [("start", "REAL"), ("reported", "INTEGER")] where !had.contains(c) { try await db.run("ALTER TABLE setup_use ADD COLUMN \(c) \(kind)") }
    }

    /// When a version or model was first seen in use, from the chats that are counted already. Settings alone do not say that.
    /// A chat keeps one model and one version, so one that was only used in the middle of a chat is not seen here.
    /// `uses`: the counter's own first reply of each model. It knows the reply and who named the model, where a list of runs knows only when a chat ended.
    func noteUse(_ h: RunPaging, uses: ModelUses? = nil, now: Date = Date()) async throws {
        try await prepare()
        // Twice an hour at most, and one at a time: the first look back over 30 days can be long.
        let last = try await db.get("setup.used").flatMap(Double.init); if let last, now.timeIntervalSince1970 - last < 1800 { return }
        let job = "use \(ObjectIdentifier(db).hashValue)"; guard Self.busy.begin(job) else { return }; defer { Self.busy.end(job) }
        // On a new Mac the newest chats are read first, and then one of last week would stand as the first use of its model. So the first look waits for them, an hour at most: some file may never be read.
        if last == nil, let left = try? await db.run("SELECT 1 FROM usage_file WHERE size<0 LIMIT 1"), !left.isEmpty {
            let began = try await db.get("setup.used.waits").flatMap(Double.init); if began == nil { try await db.set("setup.used.waits", String(now.timeIntervalSince1970)) }
            if now.timeIntervalSince1970 - (began ?? now.timeIntervalSince1970) < 3600 { return }
        }
        // Once a day the whole period again, and as soon as the counter has a model from an earlier hour than it had, or a new one from before the last look: chats from another folder or a late import can be older than the last look.
        let seen = try await db.get("setup.used.counted").map(Self.hours), counted = await countedFrom()
        let older = seen.flatMap { s in counted.map { $0.contains { k, hour in hour < s[k] ?? Int64((last ?? 0) - 3600) } } } ?? false
        let whole = try await db.get("setup.used.whole").flatMap(Double.init), daily = last == nil || whole.map { now.timeIntervalSince1970 - $0 > 86400 } ?? true, all = daily || older
        let from = all ? now.addingTimeInterval(-30 * 86400) : Date(timeIntervalSince1970: last! - 3600)
        var after: String?, first: [String: ToolLog.Use] = [:]
        repeat {
            let p = try await h.runPage(from: from, after: after, limit: 500)
            for r in p.runs { guard let at = r.endedAt ?? r.startedAt else { continue }
                for (kind, v) in [("version", r.toolVersion), ("model", r.model)] { if let v, SetupScan.isWord(v), first["\(r.tool) \(kind) \(v)"].map({ at < $0.at }) ?? true { first["\(r.tool) \(kind) \(v)"] = .init(at: at, tool: r.tool, kind: kind, value: v, start: r.startedAt) } } }
            after = p.next
        } while after != nil
        // The counter's whole record is long, so it is gone through once a day, and before that only when a model has come since the last time, or a request of it from an earlier hour.
        let isDue = all || seen.flatMap { s in counted.map { $0.contains { k, _ in s[k] == nil } } } ?? true
        let models = isDue ? try await uses?.firstUses() ?? [] : []
        if !isDue { first = first.filter { $0.value.kind != "model" } }      // the counter has spoken for these
        if !models.isEmpty {
            first = first.filter { $0.value.kind != "model" }
            for u in models where SetupScan.isWord(u.model) { let k = "\(u.tool.rawValue) model \(u.model)"; if first[k].map({ u.at < $0.at }) ?? true { first[k] = .init(at: u.at, tool: u.tool.rawValue, kind: "model", value: u.model, reported: u.reported) } }
        }
        let found = Array(first.values); if found.isEmpty, last == nil { return }      // the chats may not be read yet
        try await db.transaction { d in
            if !models.isEmpty { try d.run("DELETE FROM setup_use WHERE kind='model'") }      // what the runs said before gives way to the counter
            for f in found { try d.run("INSERT INTO setup_use(tool,kind,value,first,start,reported) VALUES(?,?,?,?,?,?) ON CONFLICT(tool,kind,value) DO UPDATE SET start=CASE WHEN excluded.first<=first THEN excluded.start ELSE start END, reported=CASE WHEN excluded.first<=first THEN excluded.reported ELSE reported END, first=min(first,excluded.first)", [.text(f.tool), .text(f.kind), .text(f.value), .real(f.at.timeIntervalSince1970), f.start.map { .real($0.timeIntervalSince1970) } ?? .null, f.reported.map { .int($0 ? 1 : 0) } ?? .null]) }
            if !models.isEmpty, let counted { try d.set("setup.used.counted", counted.map { "\($0)=\($1)" }.sorted().joined(separator: " ")) }
            try d.set("setup.used", String(now.timeIntervalSince1970)); if daily { try d.set("setup.used.whole", String(now.timeIntervalSince1970)) }
        }
    }

    /// The first hour the counter has of each tool, model and Mac, by its own numbers. An old chat that is read late shows here as soon as it is counted, whatever its date.
    /// From the hours that are added up, and from the requests of those that are not yet. nil: that could not be read, which is not the same as none.
    private func countedFrom() async -> [String: Int64]? {
        let rows = try? await db.run("""
            SELECT provider,model,mac,min(hour) first FROM (
              SELECT provider,model,mac,hour FROM usage_hour WHERE model<>0 AND hour NOT IN (SELECT hour FROM usage_dirty)
              UNION ALL SELECT r.provider,r.model,r.mac,d.hour FROM usage_dirty d CROSS JOIN usage_request r INDEXED BY usage_request_at ON r.at>=d.hour AND r.at<d.hour+3600 WHERE r.model<>0) GROUP BY 1,2,3
            """)
        return rows.map { Dictionary($0.map { r in (["provider", "model", "mac"].map { String(r[$0]?.int ?? 0) }.joined(separator: "/"), Int64(r["first"]?.int ?? 0)) }, uniquingKeysWith: min) }
    }
    private static func hours(_ s: String) -> [String: Int64] {
        Dictionary(s.split(separator: " ").compactMap { w in let p = w.split(separator: "="); return p.count == 2 ? Int64(p[1]).map { (String(p[0]), $0) } : nil }, uniquingKeysWith: min)
    }

    static let mostChanges = 500, mostUses = 60
    func log(mac: String, title: String, from: Date) async throws -> ToolLog {
        try await prepare(); let s = try await state(), start = Database.Value.real(from.timeIntervalSince1970)
        func count(_ q: String) async throws -> Int { Int(try await db.run(q, [start]).first?["n"]?.double ?? 0) }
        let rows = try await db.run("SELECT * FROM setup_change WHERE at>=? ORDER BY at DESC,key LIMIT \(Self.mostChanges)", [start])
        let changes = rows.compactMap { r in r["at"]?.double.flatMap { at in r["key"]?.string.map { ToolChange(at: Date(timeIntervalSince1970: at), key: $0, was: r["was"]?.string, now: r["now"]?.string) } } }
        let used = try await db.run("SELECT * FROM setup_use WHERE first>=? ORDER BY first DESC,tool,kind,value LIMIT \(Self.mostUses)", [start])
        let begin = try await db.run("SELECT min(first) AS f FROM setup_use").first?["f"]?.double
        let more = max(0, try await count("SELECT count(*) AS n FROM setup_change WHERE at>=?") - rows.count) + max(0, try await count("SELECT count(*) AS n FROM setup_use WHERE first>=?") - used.count)
        var l = ToolLog(mac: mac, title: title, since: s?.since, now: s?.now ?? [:], changes: changes, used: used.compactMap { r in
            guard let at = r["first"]?.double, let t = r["tool"]?.string, let k = r["kind"]?.string, let v = r["value"]?.string else { return nil }; return .init(at: Date(timeIntervalSince1970: at), tool: t, kind: k, value: v, start: r["start"]?.double.map { Date(timeIntervalSince1970: $0) }, reported: r["reported"]?.int.map { $0 != 0 })
        }, usedSince: begin.map { Date(timeIntervalSince1970: $0) })
        l.sources = s?.reads?.map { .init(name: $0.key, readAt: $0.value.ok, triedAt: $0.value.tried, why: $0.value.why) }.sorted { $0.name < $1.name }; l.from = from; l.readAt = Date(); l.more = more > 0 ? more : nil; return l.checked()
    }
}

enum ToolWords {
    static func source(_ name: String) -> String {
        switch name { case "claude settings": "Claude Code's settings"; case "codex settings": "Codex's settings"; case "codex list": "Codex's model list"; case "antigravity settings": "Antigravity's settings"; case "claude": "Claude Code"; case "codex": "Codex"; case "apps": "The list of apps and commands"; default: "Antigravity" }
    }
    static func title(_ key: String) -> String {
        if key.hasPrefix("tool.") { return AgentTools.title(String(key.dropFirst(5))) ?? "A tool" }
        let p = key.split(separator: ".", maxSplits: 2).map(String.init), t = p.first == "claude" ? "Claude Code" : p.first.map(Say.tool) ?? ""
        switch p.dropFirst().first { case "version": return t; case "model": return "\(t) default model"; case "effort": return "\(t) effort\(p.count > 2 ? " for \(p[2])" : "")"; default: return "Codex list: \(p.last ?? "")" }
    }
    static func say(_ c: ToolChange) -> [String] {
        let t = Text.safe(title(c.key), max: 80); func w(_ s: String?) -> String { s.map { Text.safe($0, max: 60) } ?? "not set" }
        guard c.key.hasPrefix("codex.list.") else { return [c.was == nil && (c.key.hasSuffix(".version") || c.key.hasPrefix("tool.")) ? "\(t) \(w(c.now)) was installed" : c.now == nil && (c.key.hasSuffix(".version") || c.key.hasPrefix("tool.")) ? "\(t) is no longer found" : "\(t): \(w(c.was)) to \(w(c.now))"] }
        guard let was = c.was else { return ["\(t) was added"] }; guard let now = c.now else { return ["\(t) was removed"] }
        let a = was.components(separatedBy: "|"), b = now.components(separatedBy: "|"); guard a.count == 5, b.count == 5 else { return ["\(t) changed"] }
        var o: [String] = []
        if a[0] != b[0] { o.append("default effort \(w(a[0])) to \(w(b[0]))") }; if a[1] != b[1] { o.append("context \(w(a[1])) to \(w(b[1])) tokens") }; if a[4] != b[4] { o.append("efforts now \(w(b[4]))") }
        if a[2] != b[2] { o.append("built-in instructions changed, \(w(a[3])) to \(w(b[3])) characters") }
        return ["\(t): " + (o.isEmpty ? "changed" : o.joined(separator: ", "))]
    }
}
