import Foundation
import HelperCore

/// Project names, and whether a folder belongs to this Mac. Looked up once for each folder.
final class UsagePlaces {
    private struct Word: Hashable { var text: String, limit: Int }
    private var models: [String: (String?, Bool)] = [:]
    private var seen: [String: (project: String?, ran: Int, folder: String?)] = [:], labels: [Word: String?] = [:]
    /// About how much text is kept, in bytes. Outside text can be of any length, so what is too long to be a name is not looked at.
    private(set) var remembered = 0
    let gravity = GravityChats()
    let gemini = GeminiProjects()
    let home: String
    init(home: String = NSHomeDirectory()) { self.home = home }
    private func keep(_ n: Int) { remembered += n; if remembered > 1 << 20 { seen = [:]; labels = [:]; remembered = n } }
    /// `folder`: the last part of the path, when the project is not named after it.
    func look(_ path: String) -> (project: String?, ran: Int, folder: String?) {
        if let s = seen[path] { return s }
        guard path.utf8.count <= 4096 else { return (nil, 1, nil) }
        let parts = path.split(separator: "/"); var ran = 1
        if path == home || path.hasPrefix(home + "/") { ran = 2 }
        else if parts.count > 1, parts[0] == "Users", parts[1] != "Shared", !FileManager.default.fileExists(atPath: "/Users/\(parts[1])") { ran = 0 }
        let last = Clean.allowed(path) ? Clean.label((path as NSString).lastPathComponent) : nil, whole = last.flatMap { _ in repository(path, parts.map(String.init)) } ?? last
        let v = (whole, ran, whole == last ? nil : last); keep(path.utf8.count + 120); seen[path] = v; return v
    }
    /// The name of the repository a folder is in: one name for the main folder, its worktrees and what is inside them.
    /// A worktree is often gone by the time its chat is read, so the places the tools make them in are known by their path.
    private func repository(_ path: String, _ parts: [String]) -> String? {
        if let i = parts.indices.first(where: { $0 > 0 && $0 + 2 < parts.count && parts[$0] == ".claude" && parts[$0 + 1] == "worktrees" }) { return Clean.label(parts[i - 1]) }
        if let i = parts.indices.first(where: { $0 + 3 < parts.count && parts[$0] == ".codex" && parts[$0 + 1] == "worktrees" }) { return Clean.label(parts[i + 3]) }
        if let i = parts.indices.first(where: { $0 + 3 < parts.count && parts[$0] == ".t3" && parts[$0 + 1] == "worktrees" }) { return Clean.label(parts[i + 2]) }
        guard let c = WorkFolder.checkout(path, home: home) else { return nil }
        guard c.linked else { return Clean.label(c.folder.lastPathComponent) }
        // `gitdir: /somewhere/Repo/.git/worktrees/name`. A submodule has another line there, and is a repository of its own.
        guard let s = WorkFolder.gitFile(c.folder.path), let r = s.range(of: "/.git/worktrees/", options: .literal) else { return Clean.label(c.folder.lastPathComponent) }
        return s[..<r.lowerBound].split(separator: "/").last.flatMap { Clean.label(String($0)) }
    }
    func claudeModel(_ raw: String?) -> (name: String?, fast: Bool) {
        guard let raw, raw.utf8.count <= 1024 else { return (nil, false) }
        if let saved = models[raw] { return saved }
        let model = ClaudeModel.resolve(raw)
        // A deployment can have a price of its own, so its name stays as it was recorded. Reports put it with its model.
        let isDeployment = model != nil && !raw.lowercased().hasPrefix("claude-") && Catalogue.usageModel(raw).id == model?.name
        let result = (isDeployment ? label(raw) : model?.name ?? label(raw), model?.fast ?? false)
        if models.count >= 128 { models = [:] }
        models[raw] = result; return result
    }
    /// Model names and chat ids: tidied like every other outside text. An id, which is what the limit of 160 is for, also has to look like one.
    func label(_ s: String?, limit: Int = 80) -> String? {
        guard let s, s.utf8.count <= 1024 else { return nil }; let w = Word(text: s, limit: limit); if let l = labels[w] { return l }
        let l = limit == 160 ? Clean.id(s) : Clean.label(s, limit: limit); keep(s.utf8.count * 2); labels[w] = l; return l
    }
}

/// What must be remembered between the lines of one file, so reading can stop and go on later.
struct UsageState: Codable, Sendable, Equatable {
    var tool: Provider?, run: String?, chat: String?, model: String?, cwd: String?, effort: String?, version: String?, origin: String?, fast = false
    var tier: String?, turnEffort: Bool?    // a turn's effort takes precedence over thread settings
    // Codex keeps a running total, and also writes a record for each request in newer versions.
    var total: [Int]?, totalAt: Double?, last: [Int]?
    var records = false                   // this turn writes records, so its running total is only a check
    var copiedUntil: Double?              // a fork starts with its parent's history, stamped in one burst
    var forked = false
    var ownFrom: Int?                     // a helper's file starts with its parent's lines. Its own have this number or a higher one
    var recent: [Int64]?                  // the last requests written down, so one that is written again does not move the total
    var latest: Double?, totalsFromStart: Bool?
    var signIn: String?, signInChat: String?, who: String?, org: String?, lastTime: Double?, firstWho: String?, contextSeen: Bool?, ownersFromStart: Bool?
    var routes: [RunRoute]? = [], route: String?, plan: Bool?     // false: OpenAI, but no plan seen yet
    var nameless: Bool?                   // Antigravity: a request was saved before its database said which model it was, so the chat is read once more
    var tally: RunTally?                  // nil: saved by a version that did not look at how a run went
    var job: JobState?                    // commands whose answer has not come yet, for the card of this chat
}

/// What Codex itself wrote in a chat about its limits after a turn: figures only, under the names its app-server gives them,
/// so UsageKit reads both the same way. The chat does not say whose limits they are. UsageKit decides that, or leaves them out.
struct SeenLimit: Codable, Sendable, Equatable {
    struct Window: Codable, Sendable, Equatable { var usedPercent: Double, windowDurationMins: Int?, resetsAt: Int? }
    struct Credits: Codable, Sendable, Equatable { var hasCredits: Bool, unlimited: Bool }
    var limitName: String?, primary: Window?, secondary: Window?, credits: Credits?
    var spendControlReached: Bool?        // nil: Codex did not say
    /// The latest reset tells one account's figures from another's when a folder changed hands.
    var resets: Int { max(primary?.resetsAt ?? 0, secondary?.resetsAt ?? 0) }
}

struct ChatOwner: Sendable {
    var chat: String, at: Double, who: String, org: String, creator: String? = nil   // never part of a mark
    static func uuid(_ s: String) -> Bool { s.utf8.count == 36 && UUID(uuidString: s) != nil }
}
typealias ChatLink = (who: String, org: String, account: String, chat: String)

/// Turns the few lines that hold usage into requests.
struct UsageParser {
    var state: UsageState
    let path: String, places: UsagePlaces
    var totals: [String: ToolTotal] = [:]                               // Claude Code's own total of each chat, the last one written
    var copied = false                                                  // some lines were made in another chat, so the file has to be counted from its start
    var items: [Int64: UsageItem] = [:]
    var obsolete: [Int64: UsageTokens] = [:]
    var owners: [ChatOwner] = [], links: [ChatLink] = []
    var owner: (chat: String, who: String, organisation: String)?       // never part of a mark
    private(set) var copiedRequest = false
    var unread = 0                                                      // finished lines whose usage makes no sense, so it is missing
    var seen: [String: (at: Double, limit: SeenLimit)] = [:]            // the newest for each of Codex's limits

    var job = JobEvidence()               // what was found for the card since the last save. JobEvidence.swift

    var jobBegan = false, jobCwd: [UInt8]?, jobPlace: String?     // Claude repeats the same folder on most lines

    /// How the run of this file went. One that starts in the middle of a file knows only the rest.
    var gone: Double?                     // how this chat ran was cleared up to here, and no newer line was seen yet
    /// The first line that is newer: how the chat ran is looked at from here on.
    private mutating func meet(_ at: Double?) { if let g = gone, let at, at > g { gone = nil; state.routes = []; state.tally = RunTally(whole: true) } }
    var tally: RunTally { get { state.tally ?? RunTally() } set { state.tally = newValue } }

    static let slack = 120.0
    private static func word(_ s: String?) -> String? { Clean.label(s, limit: 40) }
    /// A folder's whole path is kept with the reading position, so one that looks like a login is not kept at all.
    static func folder(_ s: String?) -> String? { s.flatMap { $0.utf8.count <= 4096 && Clean.allowed($0) ? $0 : nil } }
    private mutating func add(_ i: UsageItem) { if items[i.key]?.join(i) == nil { items[i.key] = i } }

    // MARK: Which lines
    /// Which tool wrote this whole line, or nil when it does not say. A guess from half a line would hide the rest of the file.
    private func tool(of b: UsageBytes) -> Provider? {
        if path.contains("/.system_generated/") { return .antigravity }
        if GeminiChats.isChat(path) { return .gemini }
        if path.contains("/.copilot/session-state/") { return .copilot }
        var kind: String?, payload = -1, data = -1, claude = false
        guard b.isWhole({ k, v, e in switch k { case "type": kind = b.text(v, e); case "payload": payload = v; case "data": data = v; case "sessionId", "message": claude = true; default: break } }) else { return nil }
        if b.isObject(payload), ["session_meta", "turn_context", "event_msg", "response_item", "token_usage_record", "compacted"].contains(kind) { return .codex }
        if claude { return .claude }
        // Copilot CLI's events, wherever the file is: {"type":"session.start","data":{…}}.
        if b.isObject(data), let kind, CopilotUsage.isEvent(kind) { return .copilot }
        return nil
    }
    /// The first line at or after `from` that may matter: its start, and its end if the line is finished.
    func next(_ p: UnsafePointer<UInt8>, from: Int, _ n: Int) -> (start: Int, end: Int?)? {
        func lineEnd(_ i: Int) -> Int? { memchr(p + i, 10, n - i).map { p.distance(to: $0.assumingMemoryBound(to: UInt8.self)) } }
        // Until a line has said which tool this is, every line is looked at.
        guard let tool = state.tool else { return from < n ? (from, lineEnd(from)) : nil }
        // Only names are looked for: how much space follows them is up to the tool that wrote it.
        if tool == .claude { return LineSigns.claude(p, from: from, n, waiting: state.job?.open, instructions: gone == nil) }
        if tool == .copilot {
            var start = from
            while start < n { let e = lineEnd(start), len = (e ?? n) - start
                if CopilotUsage.matters(p + start, len) { return (start, e) }
                guard let e else { return nil }; start = e + 1
            }
            return nil
        }
        guard tool == .codex else {
            var start = from
            while start < n { let e = lineEnd(start), len = (e ?? n) - start
                if tool == .gemini ? Self.geminiMatters(p + start, len) : Self.gravityMatters(p + start, len) { return (start, e) }
                guard let e else { return nil }; start = e + 1
            }
            return nil
        }
        var start = from
        while start < n { let e = lineEnd(start), len = (e ?? n) - start
            if Self.codexMatters(p + start, len) { return (start, e) }
            if gone == nil, UsageBytes.find("# AGENTS.md instructions", p + start, min(len, 400)) != nil,
               UsageBytes.find(#""response_item""#, p + start, min(len, 400)) != nil,
               UsageBytes.find(#""message""#, p + start, min(len, 400)) != nil { return (start, e) }
            guard let e else { return nil }; start = e + 1
        }
        return nil
    }
    /// What a line too long to read shows of its usage, piece by piece. 3: it had some, which is now missing.
    func usageSigns(_ p: UnsafePointer<UInt8>, _ n: Int, front: Bool) -> Int {
        switch state.tool {
        case .claude: (UsageBytes.find(#""usage""#, p, n) != nil ? 1 : 0) | (UsageBytes.find(#""type":"assistant""#, p, n) != nil ? 2 : 0)
        case .codex: front && UsageBytes.find(#""token_"#, p, min(n, 256)) != nil ? 3 : 0
        case .antigravity: UsageBytes.find(#""input_tokens""#, p, n) != nil ? 3 : 0
        case .gemini: (UsageBytes.find(#""tokens":{"#, p, n) != nil ? 1 : 0) | (front && UsageBytes.find(#""type":"gemini""#, p, min(n, 256)) != nil ? 2 : 0)
        case .copilot: UsageBytes.find(#""session.shutdown""#, p, n) != nil ? 3 : 0
        case .grok, .opencode, .muse, nil: 0
        }
    }
    /// Codex names the kind of line at the front. Only when it does not is the whole line searched.
    private static func codexMatters(_ p: UnsafePointer<UInt8>, _ n: Int) -> Bool {
        if let kind = codexKind(p, n) { return kind }
        func has(_ len: Int) -> Bool { UsageBytes.find(#""token_"#, p, len) != nil || UsageBytes.find(#""turn_context""#, p, len) != nil || UsageBytes.find(#""session_meta""#, p, len) != nil || UsageBytes.find(#""thread_settings_applied""#, p, len) != nil }
        let front = min(n, 256); if has(front) { return true }
        if let i = UsageBytes.find(#""payload":{"type":""#, p, front) { return codexStep(p, i + 19, n) }; if front == n { return false }
        if UsageBytes.find(#""type":"response_item""#, p, front) != nil { return false }
        return has(n)
    }

    /// Nearly every line begins with its time, its kind and the kind of what is in it, in that order and with nothing between them. nil: another one.
    private static func codexKind(_ p: UnsafePointer<UInt8>, _ n: Int) -> Bool? {
        // {"timestamp":"2026-12-26T03:00:00.123Z","type":"event_msg","payload":{"type":"
        guard n >= 100, UsageBytes.at(#"{"timestamp":""#, p, 0, n), UsageBytes.at(#"Z","type":""#, p, 37, n) else { return nil }
        let step: Int
        if UsageBytes.at(#"response_item","payload":{"type":""#, p, 48, n) { step = 82 }
        else if UsageBytes.at(#"event_msg","payload":{"type":""#, p, 48, n) { step = 78 }
        else { return UsageBytes.at(#"turn_context""#, p, 48, n) || UsageBytes.at(#"token_usage_record""#, p, 48, n) || UsageBytes.at(#"session_meta""#, p, 48, n) ? true : nil }
        if step == 78, UsageBytes.at(#"token_count""#, p, step, n) || UsageBytes.at(#"thread_settings_applied""#, p, step, n) { return true }
        return codexStep(p, step, n)
    }

    /// Asked for every reply, and the same for the whole file.
    var inSubagents: Bool?
    private mutating func isHelper() -> Bool { if let inSubagents { return inSubagents }; let yes = path.contains("/subagents/"); inSubagents = yes; return yes }

    mutating func line(_ b: UsageBytes) {
        let filtered = state.tool != nil
        if !filtered {
            state.tool = tool(of: b)
            if state.tool == .claude || state.tool == .codex { state.ownersFromStart = true }
            if state.tool == .claude { state.totalsFromStart = true }
        }
        switch state.tool { case .codex: codex(b, filtered); case .antigravity: antigravity(b); case .claude: claude(b, filtered); case .gemini: gemini(b); case .copilot: copilot(b); case .grok, .opencode, .muse, nil: break }      // newer providers are read by their own readers, not line by line here
    }

    // MARK: Claude. Its input leaves the cache out.
    private mutating func requestSignIn(_ b: UsageBytes) -> Bool {
        var type: String?, account: (Int, Int)?, session: (Int, Int)?, time: (Int, Int)?, repeated = false
        guard b.isWhole({ k, v, e in switch k {
        case "type": repeated = repeated || type != nil; type = b.text(v, e)
        case "account": repeated = repeated || account != nil; account = (v, e)
        case "sessionId": repeated = repeated || session != nil; session = (v, e)
        case "timestamp": repeated = repeated || time != nil; time = (v, e)
        default: break
        } }), type == "api-request" else { return false }
        guard !repeated, let (v, e) = account, e - v == 66, let raw = b.text(v, e), raw.utf8.count == 64, raw.allSatisfy(\.isHexDigit),
              let (t, end) = time, let at = b.time(t, end), let (i, j) = session, j - i <= 1026, let chat = places.label(b.text(i, j), limit: 160) else { return true }
        let signIn = Text.shortHash(raw)
        // The mark is made anew for each session: one account has as many marks as sessions. So only another mark within the same session is
        // another sign-in. A chat that went on under a new session id starts with the lines of the old one, and that is no change.
        if let last = state.signIn, last != signIn, state.signInChat ?? chat == chat {
            owners.append(.init(chat: chat, at: at, who: "", org: ""))
            state.who = nil; state.org = nil; owner = nil
        }
        state.signIn = signIn; state.signInChat = chat; state.lastTime = max(state.lastTime ?? at, at); state.latest = max(state.latest ?? at, at)
        return true
    }
    private mutating func claude(_ b: UsageBytes, _ filtered: Bool) {
        if b.has(#""api-request""#), requestSignIn(b) { return }
        var directory: Range<Int>?, branch: Range<Int>?, skill = false
        var cacheAsked: String?, provider: String?, inherited = false
        var attachment = -1, account: String?, organisation: String?
        var type: String?, message = -1, request = "", session: String?, parent: String?, agent: String?, side = false, at: Double?, asked: String?, effort: String?, version: String?, origin: String?, api = false, meta = false, result = -1
        guard b.isWhole({ k, v, e in
            switch k {
            case "attachment": attachment = v
            case "accountUuid": account = b.text(v, e) ?? ""
            case "organizationUuid": organisation = b.text(v, e)
            case "promptCacheRequested": cacheAsked = b.text(v, e)
            case "requestedModel": asked = b.text(v, e); case "effort": effort = b.text(v, e); case "version": version = b.text(v, e)
            case "entrypoint": origin = b.text(v, e); case "entrypointInherited": inherited = b.isTrue(v, e)
            case "provider": provider = b.text(v, e)
            case "type": type = b.text(v, e); case "message": message = v; case "requestId": request = b.text(v, e) ?? ""
            case "isApiErrorMessage": api = b.isTrue(v, e); case "isMeta": skill = b.isTrue(v, e); meta = meta || skill; case "isCompactSummary": meta = meta || b.isTrue(v, e); case "toolUseResult": result = v
            case "forkedFrom": b.each(v) { k, v, e in if k == "sessionId" { parent = b.text(v, e) } }
            case "sessionId": session = b.text(v, e); case "agentId": agent = b.text(v, e); case "isSidechain": side = b.isTrue(v, e)
            case "timestamp": at = b.time(v, e); case "cwd": directory = v..<e; case "gitBranch": branch = v..<e; default: break
            }
        }) else { if b.has(#""type":"assistant""#) { unread += 1 }; return }
        // Reapply the old filter only to the extra candidates. Even a very late answer must not move the usage clock.
        if type == "attachment" || type == "session-owner" || type == "user" && state.job?.open != nil {
            let only = filtered && type != "session-owner" && LineSigns.claude(b.p, from: 0, b.end) == nil
            if only || type == "attachment" || type == "session-owner" {
                jobExtra(b, session: session, parent: parent, agent: agent, side: side, attachment: attachment, message: message, result: result, at: at, directory: directory, branch: branch)
                if only { return }
            }
        }
        if type == "cost-state" {
            if let until = state.latest ?? state.lastTime, let t = ToolTotal.read(b, until: until) { totals[t.chat] = t }; return
        }
        if let at { state.latest = max(state.latest ?? at, at) }
        guard type == "assistant" || type == "user" || type == "session-owner" || type == "attachment" || type == "api-request-route" else { return }
        if let at { state.lastTime = max(state.lastTime ?? at, at) }
        if type == "session-owner" || type == "attachment", let chat = places.label(session, limit: 160) {
            if type == "session-owner" { tell(chat, at, account, organisation, named: true) }
            else { attached(b, attachment, chat, at, origin) }
            return
        }
        guard message >= 0 || type == "api-request-route" else { return }; meet(at)
        let file = places.label(session, limit: 160) ?? "claude-" + Text.shortHash(path), helper = side || isHelper()
        let chat = helper ? file : places.label(parent, limit: 160) ?? file, run = helper ? places.label(agent, limit: 160) ?? chat : chat
        let copy = chat == file ? nil : file, own = copy == nil && isOwn(run); if copy != nil { copied = true }
        if gone != nil { jobBegan = true }
        if own, gone == nil {
            jobClaude(b, at, chat, run, directory, branch)
            if type == "user", skill || state.job?.open != nil { jobUser(b, message, result, skill, at) }
        }
        if type == "api-request-route" { if own { state.learned(RunRoute.claude(provider)) }; return }
        if type == "user", own { claudeUser(b, message: message, result: result, meta: meta, at: at) }
        guard type == "assistant" else { return }
        var id = "", model: String?, usage = -1, diagnostics = -1, ended = false, stop: String?, content = -1
        guard b.each(message, { k, v, e in switch k { case "id": id = b.text(v, e) ?? ""; case "model": model = b.text(v, e); case "usage": usage = v; case "diagnostics": diagnostics = v; case "stop_reason": stop = b.text(v, e); ended = stop != nil; case "content": content = v; default: break } }) else { unread += 1; return }
        if own, state.origin == nil { state.origin = Self.word(origin) }          // how it was started, not how it was last gone on with
        if own { claudeReply(b, content: content, stop: stop, failed: api, synthetic: model == "<synthetic>", at: at) }
        // Claude Code writes <synthetic> for lines that were never sent to a model.
        guard b.isObject(usage), model != "<synthetic>" else { return }
        var bad = false; let found = Self.claudeTokens(b, usage, bad: &bad)
        guard let at, !bad else { unread += 1; return }
        guard let t = found else { return }
        let resolved = places.claudeModel(model)
        if own { state.span(at, origin, version, inherited: inherited, asked: asked, effort: effort, speed: resolved.fast ? "fast" : t.speed, tier: t.tier, cacheAsked: cacheAsked) }
        let cwd = directory.flatMap { own && gone == nil ? jobPlace : b.text($0.lowerBound, $0.upperBound) }
        let place = cwd.map(places.look)
        func fallback(_ chat: String) -> String { "claude|\(chat)|\(at)|\(t.input)|\(t.output)" }
        let unnamed = id.isEmpty && request.isEmpty
        let name = unnamed ? fallback(chat) : "claude|\(id)|\(request)"
        let former = unnamed ? copy.map(fallback) : nil
        let key = UsageItem.key(name)
        var reason: String?, missed: Int?
        if b.isObject(diagnostics) { b.each(diagnostics) { k, v, _ in
            if k == "cache_miss_reason", b.isObject(v) { b.each(v) { k, v, e in
                if k == "type" { reason = b.text(v, e) } else if k == "cache_missed_input_tokens" { missed = b.count(v, e) }
            } }
        } }
        let miss = reason.map { UsageMiss(key: key, reason: $0, tokens: missed).checked }
        add(UsageItem(key: key, at: at, provider: .claude, model: resolved.name, project: place?.project, chat: chat, run: run, copiedIn: copy, copiedKey: former.map(UsageItem.key), fast: t.fast || resolved.fast, ran: place?.ran ?? 1, asked: places.label(asked), effort: RunWord.effort(effort), version: places.label(version), origin: own ? state.origin : Self.word(origin), ownSignIn: origin == "claude-desktop", told: model != nil, grade: ended ? 2 : 0, folderName: place?.folder, tokens: t.tokens, miss: miss))
        // Advice from a second model is billed on its own and is not in the figures above.
        for (n, a) in t.advice {
            if a.model == "<synthetic>" { obsolete[UsageItem.key(name + "|advice|\(n)")] = a.tokens; continue }
            let advisor = places.claudeModel(a.model)
            add(UsageItem(key: UsageItem.key(name + "|advice|\(n)"), at: at, provider: .claude, model: advisor.name, project: place?.project, chat: chat, run: run, copiedIn: copy, copiedKey: former.map { UsageItem.key($0 + "|advice|\(n)") }, fast: t.fast || advisor.fast, ran: place?.ran ?? 1, ownSignIn: origin == "claude-desktop", told: a.model != nil, isAdvice: true, grade: ended ? 2 : 0, folderName: place?.folder, tokens: a.tokens))
        }
    }
    private mutating func tell(_ chat: String, _ at: Double?, _ account: String?, _ organisation: String?, named: Bool) {
        guard let organisation, ChatOwner.uuid(organisation), account.map(ChatOwner.uuid) ?? !named else { return }
        let who = account.map(Text.shortHash) ?? "", org = Text.shortHash(organisation)
        if !who.isEmpty {
            if state.firstWho == nil { state.firstWho = who } else if state.firstWho != who { state.firstWho = "" }
            if named { owner = (chat, who, organisation) }
        }
        guard state.org != org || !who.isEmpty && state.who != who else { return }
        state.who = who; state.org = org
        owners.append(.init(chat: chat, at: at ?? state.lastTime.map { $0 + 0.001 } ?? 0, who: who, org: org))
    }
    private mutating func attached(_ b: UsageBytes, _ start: Int, _ chat: String, _ at: Double?, _ origin: String?) {
        var kind: String?, account: String?, organisation: String?, context = -1
        guard b.each(start, { k, v, e in switch k {
        case "type": kind = b.text(v, e)
        case "accountUuid": account = b.text(v, e) ?? ""
        case "organizationUuid": organisation = b.text(v, e)
        case "context": context = v
        default: break
        } }) else { return }
        if kind == "credential_org" { tell(chat, at, account, organisation, named: false); return }
        guard kind == "session_context", state.contextSeen != true else { return }
        state.contextSeen = true
        // The desktop app can give the address of another sign-in.
        guard origin != "claude-desktop", let owner, owner.chat == chat, owner.who == state.firstWho, owner.who == state.who,
              let org = state.org, org == Text.shortHash(owner.organisation) else { return }
        var text: String?
        guard b.each(context, { k, v, e in if k == "userEmail", e - v < 4096 { text = b.text(v, e) } }), let text, let email = Self.address(text) else { return }
        links.append((owner.who, org, "claude/" + Text.shortHash(email + "|" + owner.organisation), chat))
    }
    private static func address(_ text: String) -> String? {
        let start = "The user's email address is "
        var email = text
        if text.hasPrefix(start) {
            let rest = text.dropFirst(start.count)
            let first = rest.prefix { !$0.isWhitespace }
            guard !rest.dropFirst(first.count).contains("@") else { return nil }
            email = String(first.hasSuffix(".") ? first.dropLast() : first)
        }
        guard email.utf8.count <= 254, !email.contains(".."), email.range(of: #"^[A-Za-z0-9_%+-][A-Za-z0-9._%+-]{0,63}(?<!\.)@(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}\z"#, options: .regularExpression) != nil else { return nil }
        return email
    }
    private struct ClaudeUsage { var tokens = UsageTokens(), speed: String?, tier: String?, advice: [(Int, (model: String?, tokens: UsageTokens))] = []; var fast: Bool { speed == "fast" }; var input: Int { tokens.input }; var output: Int { tokens.output } }
    /// nil when the output is missing: the reply has not got that far, and unknown is not zero. `bad`: something is there and it is no count.
    private static func claudeTokens(_ b: UsageBytes, _ at: Int, inner: Bool = false, bad: inout Bool) -> ClaudeUsage? {
        var u = ClaudeUsage(), output: Int?, writes: Int?, short = 0, hour = 0, type: String?, model: String?, wrong = false, n = -1
        func count(_ v: Int, _ e: Int) -> Int? { let c = b.count(v, e); if c == nil, !b.isNull(v, e) { wrong = true }; return c }
        // A figure from a damaged object would stay for good, as the highest one wins.
        let sound = b.each(at) { k, v, e in
            switch k {
            case "input_tokens": u.tokens.newInput = count(v, e) ?? 0
            case "cache_read_input_tokens": u.tokens.cacheRead = count(v, e) ?? 0
            case "cache_creation_input_tokens": writes = count(v, e)
            case "cache_creation" where b.isObject(v): b.each(v) { k, v, e in if k == "ephemeral_1h_input_tokens" { hour = count(v, e) ?? 0 } else if k == "ephemeral_5m_input_tokens" { short = count(v, e) ?? 0 } }
            case "output_tokens": output = count(v, e)
            case "output_tokens_details" where b.isObject(v): b.each(v) { k, v, e in if k == "thinking_tokens" { u.tokens.thinking = count(v, e) ?? 0 } }
            case "speed": u.speed = b.text(v, e)
            case "service_tier": u.tier = b.text(v, e)
            case "type": type = b.text(v, e); case "model": model = b.text(v, e)
            case "iterations" where !inner: b.items(v) { i in n += 1; if let a = claudeTokens(b, i, inner: true, bad: &wrong) { u.advice += a.advice.map { (n, $0.1) } } }
            default: break
            }
        }
        if !sound || wrong { bad = true }
        guard sound, !wrong, let output else { return nil }
        let all = writes ?? short + hour                  // some say only how the total splits
        u.tokens.output = output; u.tokens.thinking = min(output, u.tokens.thinking); u.tokens.cacheWrite1h = min(hour, all); u.tokens.cacheWrite5m = all - u.tokens.cacheWrite1h
        if inner { u.advice = type == "advisor_message" ? [(0, (model, u.tokens))] : [] }
        return u
    }

    // MARK: Codex. Its input has the cache in it.
    private static let fields: [UsageBytes.Key] = ["input_tokens", "cached_input_tokens", "cache_write_input_tokens", "output_tokens", "reasoning_output_tokens"]
    private static func counters(_ b: UsageBytes, _ at: Int) -> [Int]? {
        var n = [Int](repeating: 0, count: 5), found = 0, bad = false
        // Each figure once, and every one that is there a count: input and output are always there.
        guard at >= 0, b.each(at, { k, v, e in
            guard let i = fields.firstIndex(of: k), !b.isNull(v, e) else { return }
            if let x = b.count(v, e), found & 1 << i == 0 { n[i] = x; found |= 1 << i } else { bad = true }
        }), !bad, found & 9 == 9 else { return nil }
        return n
    }
    /// `[1, 2, 3]`, as Swift writes a list, but without asking each number how it wants to be written. Requests are known by it, so it must never change.
    private static func list(_ n: [Int]) -> String { var s = "["; for (i, x) in n.enumerated() { if i > 0 { s += ", " }; s += String(x) }; return s + "]" }
    private static func tokens(_ n: [Int]) -> UsageTokens {
        let read = min(n[1], n[0]), write = min(n[2], n[0] - read)
        return .init(newInput: n[0] - read - write, cacheRead: read, cacheWrite5m: write, output: n[3], thinking: min(n[4], n[3]))
    }
    private mutating func codex(_ b: UsageBytes, _ filtered: Bool) {
        var type: String?, payload = -1, at: Double?, place: Int?, from: Int?
        guard b.isWhole({ k, v, e in switch k { case "type": type = b.text(v, e); case "payload": payload = v; case "timestamp": at = b.time(v, e); case "ordinal": place = b.count(v, e); default: break } }), b.isObject(payload) else {
            if b.has(#""token_usage_record""#) || b.has(#""token_count""#) { unread += 1 }; return
        }
        let first = type == "session_meta" && state.run == nil
        var creator: String?, scoped = false, git = -1
        var s: [String: String] = [:], usage = -1, info = -1, source = -1, settings = -1, rates = -1
        // A fork starts with its parent's lines under new times. Newer files number their lines and say where the helper's own begin;
        // older ones only show it by one burst of times.
        let copied = state.ownFrom.flatMap { f in place.map { $0 < f } }
        guard b.each(payload, { k, v, e in
            switch k {
            case "git" where first: git = v
            case "creator_account_id" where first && e - v == 38: creator = b.text(v, e)
            case "account_scoped" where first: scoped = b.isTrue(v, e)
            case "id", "session_id", "thread_id", "parent_thread_id", "forked_from_id", "model", "cwd", "response_id", "effort", "cli_version", "originator", "model_provider", "type": s[k.text] = b.text(v, e)
            case "usage": usage = v; case "info": info = v; case "rate_limits": rates = v; case "source": source = v; s["source"] = b.text(v, e); case "thread_settings": settings = v; case "subagent_history_start_ordinal": from = b.count(v, e); default: break
            }
        }) else { return }
        if type == "response_item", s["type"] == "message", UsageBytes.find("# AGENTS.md instructions", b.p, min(b.end, 400)) != nil {
            if gone == nil, !(copied ?? state.copiedUntil.map { u in at.map { $0 < u } ?? true } ?? false) { jobAgents(b, payload, at) }
            if filtered, !Self.codexMatters(b.p, b.end) { return }
        }
        meet(at)
        if type == "response_item" || type == "event_msg", let kind = s["type"], kind != "token_count", kind != "thread_settings_applied" {
            codexStep(b, kind, payload: payload, at: at, copied: copied ?? state.copiedUntil.map { u in at.map { $0 < u } ?? true } ?? false); return
        }
        copiedRequest = copied ?? state.copiedUntil.map { u in at.map { $0 < u } ?? true } ?? false
        switch type {
        case "session_meta":
            guard state.run == nil else { return }             // a second one is copied from the parent
            state.route = RunRoute.codex(provider: s["model_provider"], plan: false)
            state.plan = s["model_provider"]?.lowercased() == "openai" ? false : nil
            var parent = s["parent_thread_id"]
            if b.isObject(source) { b.each(source) { k, v, _ in if k == "subagent", b.isObject(v) { b.each(v) { k, v, _ in if k == "thread_spawn", b.isObject(v) { b.each(v) { k, v, e in if k == "parent_thread_id" { parent = parent ?? b.text(v, e) } } } } } } }
            let run = places.label(s["id"] ?? s["session_id"], limit: 160) ?? "codex-" + Text.shortHash(path)
            // session_id is the chat the owner started; id is this thread in it.
            state.run = run; state.chat = places.label(s["id"] == nil ? nil : s["session_id"], limit: 160).flatMap { $0 == run ? nil : $0 } ?? places.label(parent, limit: 160) ?? run
            if scoped, let creator, ChatOwner.uuid(creator), let chat = state.chat {
                let who = Text.shortHash(creator); state.who = who
                owners.append(.init(chat: chat, at: 0, who: who, org: "codex", creator: creator))
            }
            state.origin = Self.word(s["originator"] ?? s["source"]); state.version = places.label(s["cli_version"]); state.cwd = Self.folder(s["cwd"]); state.forked = s["forked_from_id"] != nil || parent != nil; if state.forked { state.copiedUntil = at.map { $0 + 1 } }; state.ownFrom = from
            if gone == nil { jobCodexStart(b, git, at); job.folder = state.cwd }
        case "turn_context":
            let cwd = Self.folder(s["cwd"])
            if gone == nil, !copiedRequest, let cwd { job.folder = cwd }
            state.records = false; state.model = places.label(s["model"]) ?? state.model; state.cwd = cwd ?? state.cwd
            if let effort = s["effort"] { state.effort = RunWord.effort(effort); state.turnEffort = true }
        case "token_usage_record":
            guard b.isObject(usage) else { return }
            guard let at, let n = Self.counters(b, usage) else { unread += 1; return }
            // A copied anonymous record gets a new time, so a key made from that time
            // cannot find its original. Use it only to advance the inherited baseline.
            if copiedRequest { state.copiedUntil = at + 1 }
            else { state.copiedUntil = nil }
            state.records = true
            if let id = s["response_id"], !id.isEmpty {
                let key = UsageItem.key("codex|" + id), again = state.recent?.contains(key) ?? false
                if !again { state.recent = (state.recent ?? []).suffix(7) + [key] }
                else { emit("codex|" + id, at, n, model: places.label(s["model"]), run: places.label(s["thread_id"], limit: 160), chat: places.label(s["session_id"], limit: 160)); return }
            }
            for i in 0..<5 { state.total = state.total ?? [0, 0, 0, 0, 0]; state.total![i] += n[i] }; state.totalAt = at
            guard let id = s["response_id"], !id.isEmpty else {
                let key = "codex|\(places.label(s["thread_id"], limit: 160) ?? state.run ?? path)|\(at)|\(Self.list(n))"
                if copiedRequest { obsolete[UsageItem.key(key)] = Self.tokens(n); return }
                emit(key, at, n, model: places.label(s["model"]), run: places.label(s["thread_id"], limit: 160), chat: places.label(s["session_id"], limit: 160)); return }
            // The record names its own thread, so a copy in a fork still belongs to the chat that made it.
            emit("codex|" + id, at, n, model: places.label(s["model"]), run: places.label(s["thread_id"], limit: 160), chat: places.label(s["session_id"], limit: 160))
        case "event_msg" where s["type"] == "thread_settings_applied":
            guard b.isObject(settings) else { return }
            state.tier = nil                         // each set replaces the previous tier
            b.each(settings) { k, v, e in
                switch k {
                case "service_tier": state.tier = RunWord.short(b.text(v, e))
                case "model" where state.model == nil: state.model = places.label(b.text(v, e))
                case "reasoning_effort" where state.turnEffort != true: state.effort = RunWord.effort(b.text(v, e))
                default: break
                }
            }
            state.fast = ["priority", "fast", "ultrafast"].contains(state.tier)
        case "event_msg" where s["type"] == "token_count":
            guard let at else { return }
            // A copied line's figures are old.
            if b.isObject(rates), !copiedRequest { limits(b, rates, at) }
            guard b.isObject(info) else { return }
            var total = -1, last = -1; b.each(info) { k, v, _ in if k == "total_token_usage" { total = v } else if k == "last_token_usage" { last = v } }
            let all = Self.counters(b, total), step = Self.counters(b, last)
            if b.isObject(total) && all == nil || b.isObject(last) && step == nil { unread += 1; return }
            snapshot(at, total: all, last: step)
        default: break
        }
    }
    private mutating func limits(_ b: UsageBytes, _ start: Int, _ at: Double) {
        func window(_ i: Int) -> SeenLimit.Window? {
            var used: Double?, minutes: Int?, resets: Int?
            b.each(i) { k, v, e in switch k { case "used_percent": used = b.number(v, e); case "window_minutes": minutes = b.count(v, e); case "resets_at": resets = b.count(v, e); default: break } }
            return used.map { .init(usedPercent: $0, windowDurationMins: minutes, resetsAt: resets) }
        }
        var id = "codex", l = SeenLimit(); if tally.run == nil { tally.run = state.run }
        b.each(start) { k, v, e in
            switch k {
            case "plan_type" where b.text(v, e)?.isEmpty == false:
                if state.plan == false { state.learned("plan") }; state.plan = true
            case "rate_limit_reached_type" where !b.isNull(v, e): tally.reached = true
            case "limit_id": id = Self.word(b.text(v, e)) ?? id
            case "limit_name": l.limitName = Self.word(b.text(v, e))
            case "spend_control_reached": l.spendControlReached = b.isTrue(v, e) ? true : b.isFalse(v, e) ? false : nil
            case "primary" where b.isObject(v): l.primary = window(v)
            case "secondary" where b.isObject(v): l.secondary = window(v)
            case "credits" where b.isObject(v):
                var has: Bool?, all: Bool?
                b.each(v) { k, v, e in if k == "has_credits" { has = b.isTrue(v, e) } else if k == "unlimited" { all = b.isTrue(v, e) } }
                l.credits = has.map { .init(hasCredits: $0, unlimited: all ?? false) }
            default: break
            }
        }
        // Only the week of the whole account. A shorter limit, or one of a single model, can fall on the same time for two accounts.
        if id == "codex" { for w in [l.primary, l.secondary] { if let w, abs((w.windowDurationMins ?? 0) - 10_080) <= 60, let to = w.resetsAt { tally.reset(to, at: at) } } }
        guard at <= Date().timeIntervalSince1970 + Self.slack else { return }           // a clock that was wrong would hide every later one
        if l.primary != nil || l.secondary != nil, seen[id].map({ $0.at <= at }) ?? true { seen[id] = (at, l) }
    }
    /// A running total and the step that led to it. Older versions write nothing else.
    private mutating func snapshot(_ at: Double, total: [Int]?, last: [Int]?) {
        if state.copiedUntil != nil || copiedRequest {
            if copiedRequest { state.copiedUntil = at + 1; if let total { state.total = total; state.totalAt = at }; state.last = last; return }
            state.copiedUntil = nil
        }
        guard let total else {
            guard let last, !state.records, last != state.last else { return }
            state.last = last; state.total = zip(state.total ?? [0, 0, 0, 0, 0], last).map(+); state.totalAt = at
            if last[0] + last[3] > 0 { emit("codex|\(state.run ?? path)|\(at)|\(Self.list(last))", at, last) }; return
        }
        let before = state.total, older = state.totalAt.map { at < $0 } ?? false
        if total == before { state.last = last; return }                                  // said again
        let fell = before.map { b in zip(total, b).contains { $0 < $1 } } ?? false
        if fell, older { return }                                                         // an old line written again
        state.total = total; state.totalAt = at; state.last = last
        guard !state.records, last.map({ $0[0] + $0[3] > 0 }) ?? true else { return }     // 0 and 0 says how full the chat is, not a request
        var step = total
        if let before, !fell { step = zip(total, before).map(-) }
        else if let last { step = last }                    // a first snapshot can contain an inherited prefix
        let key = "codex|\(state.run ?? path)|\(at)|\(Self.list(total))"
        if before == nil, !state.forked, step != total { obsolete[UsageItem.key(key)] = Self.tokens(total) }
        if step[0] + step[3] > 0 { emit(key, at, step) }
    }
    private mutating func emit(_ name: String, _ at: Double, _ n: [Int], model: String? = nil, run: String? = nil, chat: String? = nil) {
        let mine = state.run ?? "codex-" + Text.shortHash(path), place = state.cwd.map(places.look)
        if !copiedRequest, (run ?? mine) == state.run { state.span(at, state.origin, state.version, asked: state.model, effort: state.effort, tier: state.tier) }
        add(UsageItem(key: UsageItem.key(name), at: at, provider: .codex, model: model ?? state.model, project: place?.project, chat: chat ?? state.chat ?? mine, run: run ?? mine, fast: state.fast, ran: place?.ran ?? 1, asked: state.model, effort: state.effort, version: state.version, origin: state.origin, told: model != nil, grade: run == nil || run == mine ? 2 : 1, folderName: place?.folder, tokens: Self.tokens(n)))
    }

    // MARK: Antigravity. Its input leaves the cache out.
    private mutating func antigravity(_ b: UsageBytes) {
        var step = "", at: Double?, model: String?, input: Int?, output: Int?, read = 0
        var bad = false
        func count(_ v: Int, _ e: Int) -> Int? { let c = b.count(v, e); if c == nil, !b.isNull(v, e) { bad = true }; return c }
        let whole = b.isWhole { k, v, e in
            switch k {
            case "step_index": step = b.count(v, e).map(String.init) ?? ""; case "created_at", "timestamp": at = b.time(v, e) ?? at; case "model": model = b.text(v, e)
            case "input_tokens": input = count(v, e); case "output_tokens": output = count(v, e); case "cache_read_tokens": read = count(v, e) ?? 0; default: break
            }
        }
        if !whole || bad { unread += 1; return }
        meet(at)
        let folders = path.components(separatedBy: "/"), i = folders.firstIndex(of: ".system_generated") ?? 0
        let run = i > 0 ? places.label(folders[i - 1], limit: 160) ?? "antigravity-" + Text.shortHash(path) : "antigravity-" + Text.shortHash(path)
        gravityStep(b, run: run, at: at); guard let at, let input, let output else { return }
        // The transcript may name no model. Then the chat's own database does, step by step.
        let more = places.gravity.chat(path), found = Int(step).flatMap { more?.model($0) }, said = places.label(model)
        let answer = Int(step).flatMap { more?.answers[$0] }, same = answer?.input == input && answer?.cached == read && answer?.output == output
        if let said { state.model = said }
        else if model?.isEmpty == false || answer?.rejected == true { state.model = nil }
        else if let found { state.model = places.label(found.name) }
        if let f = more?.folder, Clean.allowed(f), f.utf8.count <= 4096 { state.cwd = f }
        let place = state.cwd.map(places.look), chat = i > 0 ? places.label(places.gravity.top(path, run, more), limit: 160) ?? run : run
        var settings = Catalogue.usageModel(state.model ?? "")
        // A transcript can name the deployment and leave one setting to this step's label.
        if said != nil, let id = answer?.model, id != said {
            let other = Catalogue.usageModel(id)
            if settings.id == other.id { settings.effort = settings.effort ?? other.effort; settings.fast = settings.fast || other.fast }
        }
        let effort = settings.effort
        // The database is a little behind. A step it has passed over will not come any more.
        if said == nil, let n = Int(step), n > more?.answers.keys.max() ?? -1 { state.nameless = true }
        // A cloud provider's spelling of a model is one model with it. Its effort and speed were read from the label before.
        let resolved = places.claudeModel(state.model), fast = settings.fast || resolved.fast
        state.run = run; state.chat = chat; state.span(at, state.origin, state.version, effort: effort, speed: fast ? "fast" : nil)
        add(UsageItem(key: UsageItem.key("antigravity|\(run)|\(step.isEmpty ? "\(at)" : step)"), at: at, provider: .antigravity, model: resolved.name, project: place?.project, chat: chat, run: run, fast: fast, ran: place?.ran ?? 1, effort: effort, told: said != nil || found?.told == true, folderName: place?.folder, tokens: .init(newInput: input, cacheRead: read, output: output, thinking: same ? answer!.thinking : 0)))
    }

    // MARK: Gemini CLI. Its prompt counts the cache in. GeminiUsage.swift says how its chats are written.
    /// The chat's own line, a change to it, or a message: everything else is in the message text.
    private static func geminiMatters(_ p: UnsafePointer<UInt8>, _ n: Int) -> Bool {
        UsageBytes.at(#"{"sessionId":""#, p, 0, n) || UsageBytes.at(#"{"$set":{"#, p, 0, n)
            || UsageBytes.find(#""projectHash":""#, p, min(n, 400)) != nil || UsageBytes.find(#""tokens":{"#, p, n) != nil
    }
    private mutating func gemini(_ b: UsageBytes) {
        var type: String?, id: String?, at: Double?, model: String?, tokens = -1, session: String?, hash: String?, kind: String?, set = -1, folders = -1
        let whole = b.isWhole { k, v, e in
            switch k {
            case "type": type = b.text(v, e); case "id": id = b.text(v, e); case "timestamp": at = b.time(v, e); case "model": model = b.text(v, e)
            case "tokens": tokens = v; case "sessionId": session = b.text(v, e); case "projectHash": hash = b.text(v, e); case "kind": kind = b.text(v, e)
            case "directories": folders = v; case "$set": set = v
            default: break
            }
        }
        guard whole else { if b.has(#""tokens":{"#) { unread += 1 }; return }
        if b.isObject(set) {
            b.each(set) { k, v, e in switch k { case "sessionId": session = b.text(v, e); case "kind": kind = b.text(v, e); case "directories": folders = v; default: break } }
        }
        if session != nil || hash != nil || folders >= 0 { geminiChat(b, session: session, hash: hash, kind: kind, folders: folders); return }
        // A reply before its figures came has `"tokens":null`. It is written again with them.
        guard type == "gemini", b.isObject(tokens) else { return }
        var n = [0, 0, 0, 0, 0], bad = false
        b.each(tokens) { k, v, e in
            let i: Int? = switch k { case "input": 0; case "output": 1; case "cached": 2; case "thoughts": 3; case "tool": 4; default: nil }
            guard let i else { return }
            if let c = b.count(v, e) { n[i] = c } else if !b.isNull(v, e) { bad = true }
        }
        guard !bad, let at, let raw = id, !raw.isEmpty, raw.utf8.count <= 1024 else { unread += 1; return }
        let t = GeminiChats.tokens(input: n[0], cached: n[2], output: n[1], thoughts: n[3], tool: n[4])
        guard t.total > 0 else { return }
        meet(at)
        let run = state.run ?? "gemini-" + Text.shortHash(path), chat = state.chat ?? run, said = places.label(model)
        let resolved = places.claudeModel(model), place = state.cwd.map(places.look)
        state.span(at, nil, nil, asked: said)
        // The message id is a UUID of its own, the same in a chat written whole and in its JSONL copy.
        add(UsageItem(key: UsageItem.key("gemini|" + raw), at: at, provider: .gemini, model: resolved.name, project: place?.project, chat: chat, run: run, fast: resolved.fast, ran: place?.ran ?? 1, told: said != nil, folderName: place?.folder, tokens: t))
    }
    /// Which chat this is, and for which folder. A helper's chat is in a folder named after the chat that started it.
    private mutating func geminiChat(_ b: UsageBytes, session: String?, hash: String?, kind: String?, folders: Int) {
        if let s = places.label(session, limit: 160) {
            let parent = GeminiChats.folders(path)?.parent.flatMap { places.label($0, limit: 160) }
            state.run = s; state.chat = parent ?? s
        }
        if let root = places.gemini.root(path, hash: hash) { state.cwd = root; return }
        guard state.cwd == nil, folders >= 0 else { return }
        var first: String?
        b.items(folders) { i in if first == nil, b.p[i] == 34, let q = LineSigns.quote(b.p, i + 1, b.end) { first = b.text(i, q + 1) } }
        if let f = Self.folder(first), f.hasPrefix("/") { state.cwd = f }
    }
}

extension UsageParser {
    // MARK: Copilot CLI. Only the end of a session says its tokens: see CopilotUsage.
    fileprivate mutating func copilot(_ b: UsageBytes) {
        guard let line = CopilotUsage.line(b) else { return }
        if line.broken { unread += 1 }
        if let at = line.at, let g = gone, at > g { gone = nil; state.routes = []; state.tally = RunTally(whole: true) }
        if let cwd = line.cwd.flatMap(Self.folder) { state.cwd = cwd }
        if let model = line.model { state.model = places.label(model) }
        let chat = CopilotUsage.chat(path), place = state.cwd.map(places.look)
        state.chat = places.label(chat, limit: 160) ?? "copilot-" + Text.shortHash(path); state.run = state.chat
        for i in CopilotUsage.items(line, chat: state.chat!, place: place, places) where items[i.key]?.join(i) == nil { items[i.key] = i }
    }
}
