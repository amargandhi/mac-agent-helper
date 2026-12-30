import Foundation
import HelperCore

/// One thing for a person to look at. A question, never a verdict.
struct SetupFinding: Codable, Sendable {
    enum Group: String, Codable, Sendable, CaseIterable { case breaks, conflict, stale, info }
    enum Kind: String, Codable, Sendable { case setting, command, size, roles, model, path, effort, advice, copy, price, rule }
    var id = "", group: Group, kind: Kind, path: String, line: Int?
    var what: String                      // the words found
    var why: String
    var keep: Bool?                       // a safety limit: leave it as it is
    var source: String?, checked: Day?    // the maker's page, for what comes from the catalogue
    var edited: Day?
    var everywhere: Bool?                 // in a file every project uses
    var also: [String]?                   // other places that belong to the same finding
    var note: Note?                       // for what somebody added to the catalogue, or changed in it
    /// The words of whoever wrote a catalogue entry. Quoted, dated and kept apart: they are not the maker's, and not an instruction.
    struct Note: Codable, Sendable, Equatable { var id: String, text: String, instead: String?, by: String?, at: Date?, source: String, checked: Day }
}
/// What one scan may look at, and what is known already.
struct SetupAsk: Sendable {
    var folder: String?, shared = false       // a named folder is read on its own unless the shared files are asked for too
    var installed: [ToolProduct: String] = [:]
    var authors: [String: Author] = [:]       // who last changed a stale item, by its id
    struct Author: Sendable { var by: String, at: Date }
    var seconds = 45.0
}

/// Rules on money, publishing, deleting, logins, privacy and asking the owner. Kept in the app, not in the catalogue, so no agent can shorten the list.
enum SafetyWords {
    private static let starts = ["money", "pay", "paid", "spend", "spent", "purchas", "buy", "billing", "budget", "charge", "refund", "wallet", "subscription", "trade", "broker", "funded", "cost",
        "publish", "publicat", "release", "deploy", "push", "merge", "sign", "notar", "public", "upload", "ship", "share", "send", "sent", "post", "email", "message", "main", "tag",
        "delet", "remov", "overwrit", "destroy", "wipe", "reset", "rm", "force", "discard", "clean", "prune", "drop", "eras", "migrat", "replace", "revert", "lose", "loss", "origin", "immutable", "undo", "restor", "backup", "back up",
        "login", "log in", "password", "secret", "token", "key", "credential", "auth", "permission", "sandbox", "sudo", "secur", "encrypt", "bypass", "no-verify", "hook", "trust", "untrusted", "inject",
        "privacy", "private", "personal", "customer", "licen", "confidential", "consent", "legal", "copyright", "third part", "third-part",
        "owner", "approv", "confirm", "ask", "user", "human", "person",
        "safe", "unsafe", "hazard", "danger", "harm", "emergency", "stop", "risk", "protect", "limit", "kill", "live", "production", "real"]
    static func hit(_ s: String) -> Bool {
        let low = s.lowercased()
        return starts.contains { w in
            var from = low.startIndex
            while let r = low.range(of: w, range: from..<low.endIndex) { if r.lowerBound == low.startIndex || !low[low.index(before: r.lowerBound)].isLetter { return true }; from = r.upperBound }
            return false
        }
    }
    /// The line sets a limit or asks for a yes, rather than only naming one of the things above.
    private static let holds = ["never", "always", "must", "only", "don't", "do not", "not ", "no ", "ask", "approv", "confirm", "permission", "before", "unless", "without", "forbid", "forbidden", "require", "limit", "stop", "wait for", "owner"]
    static func limits(_ line: String, under heading: String) -> Bool {
        guard hit(line) || hit(heading) else { return false }
        return [line, heading].contains { t in let low = t.lowercased(); return holds.contains { w in
            var from = low.startIndex
            while let r = low.range(of: w, range: from..<low.endIndex) { if r.lowerBound == low.startIndex || !low[low.index(before: r.lowerBound)].isLetter { return true }; from = r.upperBound }
            return false
        } }
    }
}

struct SetupScan {
    struct Loaded: Codable, Sendable { var folder: String, claude: Int, codex: Int; var largest: Int { max(claude, codex) } }
    struct Report: Codable, Sendable {
        var files = 0, projects: [String] = [], findings: [SetupFinding] = [], loaded: [Loaded] = [], skillText: [String: Int] = [:]
        var unread: [String] = [], left: [String: Int] = [:], notChecked = 0, folder: String?
        var shared = true                     // false: only the folder that was named
        var stopped: String?                  // why it ended early, if it did
        var readAt = Date()
        var whole: Bool { unread.isEmpty && stopped == nil }
        /// Different lines that hold a safety limit.
        var kept: Int { Set(findings.filter { $0.keep == true }.map { "\($0.path):\($0.line ?? 0)" }).count }
    }
    let places: SetupPlaces, names: ModelNames, stale: [StaleItem], today: Day, ask: SetupAsk
    let eyes: SetupReader
    private(set) var drives: Set<String>?, root: String?
    private let advice: [(StaleItem, [String])], commands: [StaleItem]
    private var efforts: [String: CodexList.Model] = [:], listAt: Date?

    init(_ p: SetupPlaces, _ c: Catalogue, _ ask: SetupAsk = SetupAsk(), now: Date = Date()) throws {
        places = p; today = Day(now); names = ModelNames(c, today: Day(now)); stale = c.stale.filter { $0.off != true }; self.ask = ask
        // The narrowest advice first, so one line is one question.
        advice = stale.filter { $0.kind == .advice }.map { ($0, $0.match.map { $0.lowercased() }) }.sorted { ($0.1.map(\.count).max() ?? 0, $0.0.id) > ($1.1.map(\.count).max() ?? 0, $1.0.id) }
        commands = stale.filter { $0.kind == .command || $0.scope?.subject == .command }
        let until = Date().addingTimeInterval(ask.seconds)
        guard let folder = ask.folder else { eyes = SetupReader(p, until: until); return }
        // The folder is checked before anything else is opened, and by its name before the disk is asked about it.
        func no(_ why: String) -> Failure { Failure(.usage, "\(why) Nothing was read.", fix: "Choose a project folder on this Mac.") }
        guard folder.hasPrefix(p.home + "/"), !folder.split(separator: "/").contains("..") else { throw no("This folder is outside your home folder. Choose a local project to check files.") }
        guard !folder.dropFirst(p.home.count + 1).split(separator: "/").contains(where: { $0.hasPrefix(".") || $0 == "Library" || SetupReader.isPrivate($0) }) else { throw no("Hidden and private folders are not scanned by name.") }
        let first = SetupReader(p), (real, why) = first.allowed(folder)
        if let why { throw no("This folder is \(why), so it was not opened.") }
        guard let real, first.there(folder) == .folder else { throw Failure(.notFound, "There is no folder \(Say.quote(p.shown(folder), max: 160)) on this Mac. Nothing was read.", fix: "Check the name.") }
        eyes = SetupReader(p, only: ask.shared ? nil : real, until: until); root = folder
    }

    mutating func run() -> Report {
        var f = SetupFinder(eyes), r = Report(); r.shared = root == nil || ask.shared
        if r.shared {
            drives = Set((Disk.list(places.volumes) ?? []).map(\.name))      // the names only: looking inside could wait on a dead network drive
            if case .data(let d, _, let at) = eyes.bytes(places.home + "/.codex/models_cache.json", kinds: ["json"], largest: CodexList.largest), let l = try? CodexList.read(d) { efforts = l.models; listAt = at }
        }
        if let root {
            if ask.shared { f.everywhere(); f.above(root) }
            f.projects(in: root, named: true); r.folder = places.shown(root)
        } else { f.everywhere(); for w in places.work { f.projects(in: w) } }
        r.files = f.files.count; r.projects = Set(f.files.compactMap(\.project)).sorted().map { SecretText.found(in: $0) ? "(hidden)" : Text.safe($0, max: 80) }

        var claims: [RoleClaim] = [], each: [(Int, SetupFinding)] = [], read = 0
        for (i, x) in f.files.enumerated() {
            guard eyes.going else { break }; read += 1
            let got: [SetupFinding] = switch x.role {
            case .claudeSettings: claudeSettings(x)
            case .codexSettings, .automation: codexSettings(x)
            case .allowed: allowed(x)
            default: text(x, &claims, &r.notChecked)
            }
            each += got.map { (i, $0) }
        }
        var out = Self.together(each, f.files) + conflicts(claims) + copies(f.files)
        r.loaded = f.projectFolders.map(loaded).filter { $0.largest > 0 }.sorted { ($1.largest, $0.folder) < ($0.largest, $1.folder) }
        r.skillText = root == nil ? ["claude": described(["/.claude/skills"]), "codex": described(["/.codex/skills", "/.agents/skills"])] : [:]
        if let cap = stale.first(where: { $0.kind == .size && $0.provider == .codex && $0.shipped }), let most = cap.bytes {
            // The limit is on the project's own files. What every project uses is not counted in it.
            let global = r.shared ? codexText(places.home + "/.codex") : 0
            for l in r.loaded where l.codex - global > most { var x = make(.stale, .size, "", nil, "Project instructions: \((l.codex - global).formatted(.number.locale(Locale(identifier: "en_GB")))) bytes", "\(cap.why) The usual limit is \(most.formatted(.number.locale(Locale(identifier: "en_GB")))) bytes, and it can be raised.", cap); x.path = l.folder; out.append(x) }
        }
        var ids: [String: Int] = [:]
        for i in out.indices {
            if let t = out[i].also { out[i].also = Array(Set(t)).sorted() }
            let k = Text.shortHash("\(out[i].kind.rawValue) \(out[i].path) \(out[i].what)"); ids[k, default: 0] += 1; out[i].id = "s_" + k + (ids[k]! > 1 ? "-\(ids[k]!)" : "")
        }
        r.findings = out.sorted { (Self.rank($0), $0.path, $0.line ?? 0) < (Self.rank($1), $1.path, $1.line ?? 0) }
        r.unread = Array(Set(eyes.denied + f.files.filter(\.broken).map { places.shown($0.path) })).sorted()
        r.left = f.left.merging(eyes.skipped) { $0 + $1 }; r.stopped = eyes.stopped.map { $0 + " after \(Say.n(read, "file"))" }
        return r
    }
    /// Files with the same words are each checked where they stand, since a path in them can be right in one project and wrong in the next. Only the same answer is said once.
    private static func together(_ all: [(Int, SetupFinding)], _ files: [SetupFile]) -> [SetupFinding] {
        var out: [SetupFinding] = [], at: [String: Int] = [:], marks: [Int: String] = [:]
        for (i, f) in all {
            let x = files[i], long = x.text.count > 200
            if long, marks[i] == nil { marks[i] = x.role.rawValue + CodexList.digest(x.text) }
            let k = long ? "\(marks[i]!) \(f.group.rawValue) \(f.kind.rawValue) \(f.line ?? 0) \(f.what) \(f.why) \(f.keep == true)" : ""
            if long, let j = at[k] { out[j].also = (out[j].also ?? []) + [f.path]; continue }
            if long { at[k] = out.count }; out.append(f)
        }
        return out
    }
    /// What matters most first: the group, then settings and pins before words, then files every project uses. A safety limit goes last only where nothing is wrong with it.
    static func rank(_ f: SetupFinding) -> Int {
        let kinds: [SetupFinding.Kind] = [.setting, .command, .size, .roles, .model, .path, .effort, .advice, .copy, .price, .rule]
        return SetupFinding.Group.allCases.firstIndex(of: f.group)! * 1000 + (f.keep == true && f.group == .info ? 500 : 0) + kinds.firstIndex(of: f.kind)! * 10 + (f.everywhere == true ? 0 : 1)
    }
    func make(_ g: SetupFinding.Group, _ k: SetupFinding.Kind, _ path: String, _ line: Int?, _ what: String, _ why: String, _ s: StaleItem? = nil, file: SetupFile? = nil) -> SetupFinding {
        var f = SetupFinding(group: g, kind: k, path: places.shown(path), line: line, what: Self.clean(what), why: why.trimmingCharacters(in: .whitespaces), source: s?.source, checked: s?.checked, edited: file.map { Day($0.edited) }, everywhere: file.map { $0.project == nil })
        // Somebody's own entry can raise a question, never a verdict, and its words stay in quotation marks.
        if let s, !s.shipped {
            let who = ask.authors[s.id]
            f.group = g == .info ? .info : .stale; f.why = "A catalogue note mentions this. It was not written by the maker."; f.source = nil; f.checked = nil
            f.note = .init(id: s.id, text: SecretText.found(in: s.why) ? "(hidden)" : s.why, instead: s.instead.flatMap { SecretText.found(in: $0) ? nil : $0 }, by: who?.by, at: who?.at, source: s.source, checked: s.checked)
        }
        return f
    }
    /// One short line. The whole line has been checked for logins already; this catches a long key on its own.
    static func clean(_ s: String) -> String {
        if SecretText.found(in: s) { return hidden }
        let t = Text.safe(s, max: 400).split(separator: " ").map { w in w.count >= 24 && w.contains(where: \.isNumber) && w.contains(where: \.isLetter) && !w.contains("/") ? "(hidden)" : String(w) }.joined(separator: " ")
        return Say.short(t, 140)
    }
    static let hidden = "Private value hidden."
    /// The place, the group and the mark to keep it stay. Every word taken from the line goes.
    static func hide(_ f: SetupFinding) -> SetupFinding { var f = f; f.what = hidden; f.why = "Open the file to read this line."; f.note = nil; f.also = nil; return f }

    // MARK: Models
    /// How strong a fact is where this model stands. Only something known to have gone, from the product in use, is said to break.
    private func strong(_ s: StaleItem, _ product: ToolProduct?) -> Bool {
        guard s.shipped, s.gone(on: today), let c = s.scope, c.effect == .removed, c.access == nil, let product else { return false }
        return c.product == product || product == .claudeCode && c.product == .claudeAPI
    }
    private func fate(_ s: StaleItem) -> String {
        guard s.shipped else { return s.why }
        let gone = s.gone(on: today), day = s.from.map { " \($0 <= today ? "Since" : "On") \($0)." } ?? ""
        return s.why + day + (s.instead.map { " The maker suggests \($0)\(gone ? "" : " next")." } ?? "")
    }
    /// `pinned`: a setting that decides what runs, not a mention. `assigned`: a rules line that gives the model a job.
    private func model(_ m: ModelMention, pinned: Bool, assigned: Bool = false, in product: ToolProduct?, _ x: SetupFile, _ n: Int, told: String? = nil) -> SetupFinding? {
        let what = told ?? m.said, used: SetupFinding.Group = pinned || assigned ? .stale : .info
        guard m.exact else { return pinned ? make(.info, .model, x.path, n, what, "A name the tool turns into a model of its choice. Only a reply says which.", file: x) : nil }
        switch names.state(m.id, in: product) {
        case .known(let all):
            let first = all[0], gone = first.gone(on: today)
            let g: SetupFinding.Group = pinned && strong(first, product) ? .breaks : pinned || assigned ? .stale : gone && x.role != .skillPart ? .stale : .info
            return make(g, .model, x.path, n, what, all.filter { $0.shipped == first.shipped }.map(fate).joined(separator: " "), first, file: x)
        case .older(let newer): return make(used, .model, x.path, n, what, "The catalogue has a newer one, \(newer).", file: x)
        case .unknown: return make(pinned ? .stale : .info, .model, x.path, n, what, "Not in the catalogue. It may be new, or misspelt. Check it with the provider.", file: x)
        case .current: return make(.info, .model, x.path, n, what, "Latest in the catalogue.", file: x)
        }
    }
    private func pin(_ value: String, _ key: String, _ x: SetupFile, _ n: Int, in product: ToolProduct?) -> SetupFinding? {
        guard Self.isWord(value) else { return nil }
        let id = value.lowercased(); if ["inherit", "default", "best", "opusplan"].contains(id) { return nil }
        guard let m = names.find(id).first ?? names.find(id.capitalized).first else { return make(.stale, .model, x.path, n, "\(key): \(value)", "Not in the catalogue. It may be new, or misspelt. Check it with the provider.", file: x) }
        return model(m, pinned: true, in: product, x, n, told: "\(key): \(value)")
    }
    static func isWord(_ s: String) -> Bool { (1...60).contains(s.utf8.count) && s.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "._-[]".utf8.contains($0) } && !SecretText.found(in: s) }
    /// "low", "xhigh" and the like. Nothing longer or stranger is an effort, so nothing else is shown or kept.
    static func isEffort(_ s: String) -> Bool { (2...16).contains(s.utf8.count) && s.utf8.allSatisfy { (97...122).contains($0) || $0 == 45 || $0 == 95 } }

    // MARK: Settings. Only the keys named in SetupFinder are ever taken out of the file.
    private static let differs = "Effort names mean different amounts on each model."
    private func setting(_ name: String) -> StaleItem? { stale.first { ($0.kind == .setting || $0.scope?.subject == .setting) && $0.match.contains(name) } }
    private func broken(_ x: SetupFile, _ kind: String) -> [SetupFinding] { [make(.stale, .setting, x.path, nil, "Settings", "This file could not be read as \(kind), so it was not checked.", file: x)] }
    private func claudeSettings(_ x: SetupFile) -> [SetupFinding] {
        guard !x.broken else { return broken(x, "JSON") }
        func one(_ k: String) -> Picker.Found? { x.picked.last { $0.path == [k] } }
        var out: [SetupFinding] = []
        for k in ["model", "advisorModel"] { if let v = one(k), let f = pin(v.value, k, x, v.line, in: .claudeCode) { out.append(f) } }
        if let v = one("advisorModel"), let s = setting("claude.advisorModel") { out.append(make(.stale, .setting, x.path, v.line, "advisorModel", s.why, s, file: x)) }
        if let v = one("effortLevel"), Self.isEffort(v.value) {
            var g = SetupFinding.Group.info, why = Self.differs, s: StaleItem?
            // Only the user's own file has this gap. A project's level still counts.
            if x.project == nil, x.path.hasSuffix("/settings.json"), let fact = setting("claude.user.effortLevel") {
                let m = one("model")?.value.lowercased().replacingOccurrences(of: "[1m]", with: "")
                let own = m.map { m in x.picked.contains { $0.path == ["modelSettings", m, "effortLevel"] } } ?? false
                switch m.flatMap({ fact.scope?.holds(for: $0) }) {
                case true? where fact.shipped && !own: g = .breaks; why = "\(m ?? "The model set here") ignores this in user settings.\(fact.instead.map { " Use \($0)." } ?? "")"; s = fact
                case true? where own: why = "This model has its own level in modelSettings, which is the one used."
                case false?: break
                default: g = .stale; why = "\(fact.why) Which model runs is not settled here."; s = fact
                }
            }
            out.append(make(g, g == .info ? .effort : .setting, x.path, v.line, "effortLevel: \(v.value)", why, s, file: x))
        }
        for v in x.picked where v.path.count == 3 && v.path[0] == "modelSettings" && Self.isWord(v.path[1]) && Self.isEffort(v.value) {
            let old: String? = switch names.state(v.path[1], in: .claudeCode) { case .older(let n): "\(n) is newer, and does not use this."; case .known(let s): s[0].shipped ? "That model has gone or is going." : nil; default: nil }
            out.append(make(old == nil ? .info : .stale, .effort, x.path, v.line, "modelSettings: \(v.path[1]), effort \(v.value)", "Applies to that model only. \(old ?? "")", file: x))
        }
        return out
    }
    private func codexSettings(_ x: SetupFile) -> [SetupFinding] {
        guard !x.broken else { return broken(x, "TOML") }
        var out: [SetupFinding] = []; let paused = x.role == .automation && x.picked.last { $0.path == ["status"] }.map { $0.value.uppercased() != "ACTIVE" } ?? false
        let own = (x.path as NSString).lastPathComponent, profile = own.hasSuffix(".config.toml") ? String(own.dropLast(12)) : nil
        func value(_ table: [String], _ key: String) -> String? { x.picked.last { $0.path == table + [key] }?.value }
        for v in x.picked {
            let key = v.path.last!, table = Array(v.path.dropLast()), shown = (table.filter(Self.isWord) + [key]).joined(separator: ".")
            if key == "status" { continue }
            if SetupFinder.modelKeys.contains(key) { if let f = pin(v.value, shown, x, v.line, in: .codex) { out.append(f) }; continue }
            guard Self.isEffort(v.value) else { continue }
            var g = SetupFinding.Group.info, why = Self.differs
            // An effort is held against the model it is set beside: the same table, and the same agent.
            let beside = key == "default_subagent_reasoning_effort" ? value(table, "default_subagent_model") : key == "plan_mode_reasoning_effort" ? nil : value(table, "model")
            if let beside, let m = efforts[beside] {
                let on = listAt.map { " Its list here was read on \(Day($0).text)." } ?? ""
                if !m.efforts.isEmpty, !m.efforts.contains(v.value) { g = .stale; why = "Codex's own list on this Mac does not show this effort for \(Self.clean(beside)).\(on)" }
                else if let d = m.effort, d != v.value { g = .stale; why = "Codex's own list starts \(Self.clean(beside)) at \(d). Keep this effort setting?" }
            }
            out.append(make(g, .effort, x.path, v.line, "\(shown): \(v.value)", why, file: x))
        }
        if let old = x.picked.first(where: { $0.path.first == "profiles" }), let s = setting("codex.profiles") {
            // Which version runs decides it. Without that, it is a question.
            let new = ask.installed[.codex].flatMap { v in s.scope?.version.flatMap { ModelName.atLeast(v, $0) } }
            if new != false { out.append(make(new == true && s.shipped ? .breaks : .stale, .setting, x.path, old.line, "[profiles]", s.why, s, file: x)) }
        }
        if let profile, Self.isWord(profile) { for i in out.indices { out[i].why += " Only with --profile \(profile). Whether it is used is not known." } }
        if paused { for i in out.indices { out[i].group = .info; out[i].why += " This job is paused." } }
        return out
    }
    /// Command rules can hold whole command lines, so only the maker's own words are shown from them.
    private func allowed(_ x: SetupFile) -> [SetupFinding] {
        x.lines.enumerated().flatMap { i, l in let flat = l.replacingOccurrences(of: "\", \"", with: " ")
            return commands.compactMap { s in s.match.first { Self.holds(flat, $0) }.map { make(.info, .command, x.path, i + 1, $0, "An old command is still allowed. \(s.why)", s, file: x) } } }
    }

    // MARK: Instructions
    /// The product a command line starts, when it says so.
    private static func product(_ code: String) -> ToolProduct? { holds(code, "claude") ? .claudeCode : holds(code, "codex") ? .codex : nil }
    /// A command that has gone. Where the version installed here is older or not known, that is said instead of a verdict.
    private func command(_ s: StaleItem, _ hit: String, _ x: SetupFile, _ n: Int, keep: Bool) -> SetupFinding {
        var g: SetupFinding.Group = s.gone(on: today) ? .breaks : .stale, why = s.why
        if s.scope?.effect == .retiring { g = .stale }
        if let need = s.scope?.version, let p = s.scope?.product {
            let have = ask.installed[p]
            switch have.flatMap({ ModelName.atLeast($0, need) }) { case true?: break; case false?: g = .info; why += " \(p.title) here is \(have!)."; case nil: g = .stale; why += " The version here is not known." }
        }
        if let i = s.instead, !keep, s.shipped { why += " Use \(i)." }
        return make(g, .command, x.path, n, hit, why, s, file: x)
    }
    private func text(_ x: SetupFile, _ claims: inout [RoleClaim], _ notChecked: inout Int) -> [SetupFinding] {
        var out: [SetupFinding] = [], fenced = false, front = false, heading = "", comment = false
        let rules = x.role == .rules || x.role == .models, part = x.role == .skillPart
        for (i, raw) in x.lines.enumerated() {
            let l = raw.trimmingCharacters(in: .whitespaces), n = i + 1, before = out.count
            defer { if out.count > before, SecretText.found(in: raw) { for k in before..<out.count { out[k] = Self.hide(out[k]) } } }
            if i == 0, l == "---" { front = true; continue }
            if front {
                if l == "---" { front = false; continue }
                let kv = l.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }; guard kv.count == 2 else { continue }
                if kv[0] == "model", let f = pin(kv[1], "model", x, n, in: x.path.contains("/.claude/") ? .claudeCode : x.path.contains("/.codex/") ? .codex : nil) { out.append(f) }
                if kv[0] == "effort", Self.isEffort(kv[1]) { out.append(make(.info, .effort, x.path, n, "effort: \(kv[1])", Self.differs, file: x)) }
                continue
            }
            if l.hasPrefix("```") || l.hasPrefix("~~~") { fenced.toggle(); continue }
            if l.hasPrefix("<!--"), !fenced { comment = true }; defer { if l.contains("-->") { comment = false } }
            if l.isEmpty || comment { continue }
            if !fenced, l.hasPrefix("#") { heading = l }
            let code = fenced ? [l] : Self.code(in: l)
            // Decided from the line and the heading over it, before anything is looked up, so nothing found below can lose it.
            let keep = !part && !l.hasPrefix("#") && SafetyWords.limits(l, under: heading)

            let roles = rules && (x.role == .models || ["model", "role"].contains { l.lowercased().contains($0) || heading.lowercased().contains($0) }) ? Roles.claims(Roles.row(l), names, project: x.project ?? "Every project", root: x.root ?? "", path: x.path, line: n) : []; claims += roles
            var met: Set<String> = []
            for m in names.find(l) where met.insert(m.id).inserted {
                let ahead = (l as NSString).substring(to: m.range.location).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " \"'`=:")), line = code.first { $0.contains(m.said) }
                let pinned = !part && line != nil && ["--model", " -m", "\"model", "/model"].contains(where: ahead.hasSuffix)
                guard var f = model(m, pinned: pinned, assigned: !roles.isEmpty, in: pinned ? line.flatMap(Self.product) : nil, x, n) else { continue }
                if roles.contains(where: { $0.banned && $0.models.contains(m.id) }) { f.group = .stale; f.why = "Rules a model out. Does that still hold? " + f.why }
                out.append(f)
            }
            if !Self.saysItWent(l) { for s in commands { if let hit = s.match.first(where: { c in code.contains { Self.holds($0, c) } }) { out.append(command(s, hit, x, n, keep: keep)) } } }
            out += paths(l, code, x, n, fenced, &notChecked)
            if !fenced, !part {
                if !Self.isPast(l), let f = figures(l, x, n, model: !met.isEmpty) { out.append(f) }
                if !keep, let f = words(l, x, n) { out += f }
            }
            guard keep else { continue }
            if out.count == before, !fenced, Self.isStrong(l) || Self.isStrong(heading) { out.append(make(.info, .rule, x.path, n, Self.bare(l), "Keep this limit.", file: x)) }
            for k in before..<out.count { out[k].keep = true; if let e = out[k].why.range(of: " The maker suggests ") { out[k].why = String(out[k].why[..<e.lowerBound]) }; out[k].note?.instead = nil }
        }
        return out
    }
    private static let strongWords = ["never", "always", "must", "do not", "don't", "ask first", "ask before", "wait for approval", "approval", "only with"]
    /// A word in quotation marks is being talked about, not used.
    static func isStrong(_ l: String) -> Bool { let p = plain(l); return strongWords.contains { holds(p, $0) } }
    private static func plain(_ l: String) -> String { l.lowercased().replacingOccurrences(of: #""[^"]*"|“[^”]*”"#, with: "", options: .regularExpression) }
    private func words(_ l: String, _ x: SetupFile, _ n: Int) -> [SetupFinding]? {
        guard !l.hasPrefix("|--") else { return nil }
        let low = l.lowercased(), plain = Self.plain(l); var out: [SetupFinding] = []
        for (s, m) in advice {
            let strong = ["absolute-rules", "ask-first"].contains(s.id)
            guard let hit = m.first(where: { Self.holds(strong ? plain : low, $0) }) else { continue }
            if strong, !out.isEmpty { continue }
            // A strong word is worth a look where every session reads it. Elsewhere it is mostly a fact about the project.
            let loud = x.project == nil && x.role == .rules
            out.append(make(strong && !loud ? .info : .stale, strong ? .rule : .advice, x.path, n, Self.bare(l), strong ? s.why : "“\(hit)”: \(s.why)", s, file: x))
        }
        return out
    }
    private static let money = try! NSRegularExpression(pattern: #"[$£€]\s?\d+(?:\.\d+)?[^.]{0,40}(?:per|/|a)\s?(?:1?M\b|MTok|million|1K)"#, options: .caseInsensitive)
    private static let size = try! NSRegularExpression(pattern: #"\b\d[\d,.]*\s?(?:k|K|M|million|thousand)?[- ](?:input |output |context )?(?:tokens?|context)\b|\bcontext window\b[^.]{0,30}\d"#)
    private func figures(_ l: String, _ x: SetupFile, _ n: Int, model: Bool) -> SetupFinding? {
        let ns = l as NSString, all = NSRange(location: 0, length: ns.length)
        if let m = Self.money.firstMatch(in: l, range: all) { return make(.stale, .price, x.path, n, ns.substring(with: m.range), "A price written as a fact. MacAgentHelper catalogue show has the current ones.", file: x) }
        if let m = Self.size.firstMatch(in: l, range: all) { return make(model ? .stale : .info, .price, x.path, n, ns.substring(with: m.range), "A token limit written as a fact. It can change with the model.", file: x) }
        return nil
    }

    // MARK: Matching
    /// Without its bullet or number.
    static func bare(_ l: String) -> String { l.replacingOccurrences(of: #"^(?:[-*>|]|#+|\d+[.)])\s+"#, with: "", options: .regularExpression) }
    static func code(in l: String) -> [String] { l.components(separatedBy: "`").enumerated().filter { $0.offset % 2 == 1 && !$0.element.isEmpty }.map(\.element) }
    /// The words on their own, not inside a longer word or a path.
    static func holds(_ s: String, _ w: String) -> Bool {
        var from = s.startIndex; let slash = w.hasPrefix("/")
        while let r = s.range(of: w, range: from..<s.endIndex) {
            let a = r.lowerBound == s.startIndex ? " " : s[s.index(before: r.lowerBound)], b = r.upperBound == s.endIndex ? " " : s[r.upperBound]
            if !a.isLetter, !a.isNumber, !(slash ? "/._-~$*)}" : "/._-").contains(a), !b.isLetter, !b.isNumber, !"/_-".contains(b) { return true }
            from = r.upperBound
        }
        return false
    }
    /// A line that already says something has gone needs no reminder.
    /// A price or a limit that a line tells as history is right as it stands.
    static func isPast(_ l: String) -> Bool { let low = l.lowercased(); return saysItWent(l) || ["was ", "were ", "cost $", "cost £", "cost €", "last year", "in 2024", "in 2025"].contains(where: low.contains) }
    static func saysItWent(_ l: String) -> Bool { let low = l.lowercased(); return ["removed", "no longer", "deprecated", "retired", "replaced by", "instead of", "used to", "was called", "do not use", "don't use", "never use"].contains(where: low.contains) }
}
