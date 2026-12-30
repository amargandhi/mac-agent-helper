import Foundation
import HelperCore

/// What a chat file says of its own run beside the tokens: how it ended, how often each tool was used, how many files were changed.
/// Names of tools and counts only. What was passed to a tool, what came back and where a file is are looked at in the line and never kept:
/// a path is kept as four bytes of a hash, only to tell files apart.
struct RunTally: Codable, Sendable, Equatable {
    var run: String?                      // whose record this file is. Lines of another run in it are copies
    var whole = false                     // read from the start of the file. Otherwise the counts are only of its end, and not told
    var last: Double?                     // the newest of its lines, to tell which of two copies says more
    var used = 0, failed = 0, byTool: [String: Int] = [:]
    var files: [UInt32: Int] = [:], changes = 0, measured = 0, added = 0, removed = 0, tooMany = false
    var edits: [[UInt32]] = []            // the last changes that were asked for and their files, to take one back when it failed
    var stop: RunStop?, stopAt: Double?
    var items = false                     // a Codex chat that writes each finished step, so what the model asked for is not counted as well
    var reached = false                   // Codex said in this turn that a limit was reached
    var stops: [[Double]]?                // [stopped by a limit, first answer after it]. The second is not there until there was one
    var resets: [[Double]]?               // [first said, reset, last said] for the week of the account Codex used. That tells accounts apart

    static let most = 4000, names = 100
    mutating func use(_ name: String?) {
        used += 1; let n = name.flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
        byTool[byTool[n] != nil || byTool.count < Self.names ? n : "other", default: 0] += 1
    }
    private static func hash(_ s: String) -> UInt32 { UInt32(truncatingIfNeeded: UsageItem.key(s)) }
    mutating func change(_ path: String, id: String? = nil) {
        let f = Self.hash("\(run ?? "")|\(path)"); changes += 1
        if files[f] != nil || files.count < Self.most { files[f, default: 0] += 1 } else { tooMany = true }
        if let id { edits = edits.suffix(31) + [[Self.hash(id), f]] }
    }
    mutating func fail(_ id: String?) {
        failed += 1; guard let id else { return }; let h = Self.hash(id)
        guard let i = edits.lastIndex(where: { $0.first == h }) else { return }
        let f = edits.remove(at: i)[1]; changes -= 1; if let n = files[f] { files[f] = n > 1 ? n - 1 : nil }
    }
    mutating func saw(_ at: Double?) { if let at { last = max(last ?? at, at) } }
    mutating func end(_ s: RunStop, _ at: Double?) {
        if stops == nil, !limits.isEmpty { stops = limits }
        if s == .limit, let at, limits.last?.count != 1 { stops = limits.suffix(49) + [[at]] }
        stop = s; stopAt = s == .open ? nil : at
    }
    /// The model answered, so the work goes on. A new question or another try alone says nothing.
    mutating func wentOn(_ at: Double?) { guard let at, let l = limits.last, l.count == 1, at > l[0] else { return }; stops = limits.dropLast() + [[l[0], at]] }
    /// Before the stops were kept only the last one was, for as long as it was the end.
    private var limits: [[Double]] { stops ?? (stop == .limit ? stopAt.map { [[$0]] } : nil) ?? [] }
    mutating func reset(_ to: Int, at: Double) {
        var r = (resets ?? []).filter { $0.count == 3 }
        if let l = r.last, abs(l[1] - Double(to)) <= 120 { r[r.count - 1][2] = max(l[2], at) } else { r = r.suffix(7) + [[at, Double(to), at]] }; resets = r
    }
    /// The reset that was said around a time: before and after it, or within a minute. nil when nothing was, or two different ones.
    static func reset(in all: [[Double]], at t: Double) -> Double? {
        let all = all.filter { $0.count == 3 && $0[1] > t }, over = all.filter { $0[0] <= t && t <= $0[2] }, near = over.isEmpty ? all.filter { $0[0] - 60 <= t && t <= $0[2] + 60 } : over
        guard let one = near.first?[1], near.allSatisfy({ abs($0[1] - one) <= 120 }) else { return nil }; return one
    }

    /// What is saved for the run. Lines are only told when every change said how many.
    struct Outcome: Codable, Sendable, Equatable { var tools: RunTools?, stop: RunStop?, stopAt: Double?, resets: [[Double]]?, stops: [[Double]]? = nil }
    var outcome: Outcome {
        var o = Outcome(stop: stop, stopAt: stopAt, resets: resets, stops: limits.isEmpty ? nil : limits); guard whole else { return o }
        let lines = changes > 0 && measured == changes; o.tools = RunTools(used: used, failed: failed, filesChanged: tooMany ? nil : files.count, linesAdded: lines ? added : nil, linesRemoved: lines ? removed : nil, byTool: RunWord.tools(byTool)); return o
    }
}

/// How the tools say that a limit stopped them. From code.claude.com/docs/en/errors, the strings in Claude Code itself,
/// and `CodexErrorInfo` in github.com/openai/codex, codex-rs/protocol. A server that is busy (429 without these words, 529) is an error, not a limit.
enum LimitNotice {
    private static let claude = ["hit your ", "usage limit reached", "hour limit reached", "weekly limit reached", "opus limit reached", "out of usage credits", "requires usage credits", "usage credits required", "credit balance is too low", "spend limit reached", "exceeds your group's budget"]
    static func isClaude(_ text: String) -> Bool { let t = text.prefix(400).lowercased(); return claude.contains { t.contains($0) } }
    static let codex: Set = ["usage_limit_exceeded", "session_budget_exceeded", "api_key_spend_limit_exceeded", "project_spend_limit_exceeded", "organization_spend_limit_exceeded", "gateway_spend_limit_exceeded"]
}

extension UsageBytes {
    /// The start of a text, without building all of it.
    func start(_ a: Int, _ b: Int, most: Int = 600) -> String? {
        guard b - a >= 2, p[a] == 34 else { return nil }
        if b - a <= most { return text(a, b) }
        var e = a + most; while e > a + 1, p[e] & 0xC0 == 0x80 || p[e - 1] == 92 { e -= 1 }
        // A cut inside \u0041 or between two halves of one sign only costs the last few letters.
        var raw = String(decoding: UnsafeBufferPointer(start: p + a + 1, count: e - a - 1), as: UTF8.self)
        if memchr(p + a + 1, 92, e - a - 1) != nil { raw = raw.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\\"", with: "\"") }
        return raw
    }
    /// How many lines a text has, by its line breaks. The last one counts when something is on it.
    func lines(_ a: Int, _ b: Int) -> Int {
        guard b - a > 2, p[a] == 34 else { return 0 }; var n = 0, i = a + 1, last = 0
        while i < b - 1 { if p[i] == 92 { if p[i + 1] == 110 { n += 1; last = i + 2 }; i += 2 } else { i += 1 } }
        return n + (last < b - 1 ? 1 : 0)
    }
    /// Lines of a unified diff that begin with + or -, after its first @@.
    func diff(_ a: Int, _ b: Int) -> (added: Int, removed: Int) {
        guard b - a > 2, p[a] == 34 else { return (0, 0) }; var add = 0, cut = 0, i = a + 1, first = true, body = false
        while i < b - 1 {
            if first { if p[i] == 64 { body = true } else if body, p[i] == 43 { add += 1 } else if body, p[i] == 45 { cut += 1 } }
            first = false; if p[i] == 92 { first = p[i + 1] == 110; i += 2 } else { i += 1 }
        }
        return (add, cut)
    }
}

/// The lines without tokens. They are read in the same pass, and only those that can change what is above.
extension UsageParser {
    static let claudeEdits: Set = ["Edit", "Write", "MultiEdit", "NotebookEdit"], gravityEdits: Set = ["edit_file", "write_file"]

    // MARK: Which lines
    /// A line of Claude Code without tokens: something the person wrote, a stop, a tool that failed or a change to a file.
    static func claudeMatters(_ p: UnsafePointer<UInt8>, _ n: Int) -> Bool {
        if UsageBytes.find(#""api-request""#, p, n) != nil || UsageBytes.find(#""session-owner""#, p, n) != nil || UsageBytes.find(#""credential_org""#, p, n) != nil || UsageBytes.find(#""session_context""#, p, n) != nil { return true }
        guard UsageBytes.find(#""type":"user""#, p, min(n, 512)) != nil else { return false }
        return UsageBytes.find(#""tool_result""#, p, n) == nil || UsageBytes.find(#""is_error":true"#, p, n) != nil || UsageBytes.find(#""structuredPatch""#, p, n) != nil
    }
    private static let calls: [StaticString] = ["function_call", "custom_tool_call", "local_shell_call", "web_search_call", "tool_search_call", "image_generation_call"]
    private static let results: [StaticString] = ["function_call_output", "custom_tool_call_output"]
    private static let events: [StaticString] = ["task_started", "turn_started", "task_complete", "turn_complete", "turn_aborted", "patch_apply_end", "mcp_tool_call_end", "item_completed"]
    private static let kinds = calls + results + events
    /// Every kind of step has a name of its own length or begins differently, so few are compared to the end.
    private static func isIn(_ list: [StaticString], _ p: UnsafePointer<UInt8>, _ n: Int) -> Bool { list.contains { $0.utf8CodeUnitCount == n && memcmp($0.utf8Start, p, n) == 0 } }
    private static func isIn(_ list: [StaticString], _ s: String) -> Bool { var s = s; return s.withUTF8 { b in b.baseAddress.map { isIn(list, $0, b.count) } ?? false } }
    /// `at`: just after `"payload":{"type":"`.
    static func codexStep(_ p: UnsafePointer<UInt8>, _ at: Int, _ n: Int) -> Bool {
        var e = at; while e < n, e - at < 32, p[e] != 34 { e += 1 }
        guard isIn(kinds, p + at, e - at) else { return false }
        // Words and thoughts are finished steps too, and most of them.
        guard e - at == 14, p[at] == 105 else { return true }
        let head = min(n, 700); return ![#""type":"AgentMessage""#, #""type":"Reasoning""#].contains { UsageBytes.find($0, p, head) != nil }
    }

    // MARK: Claude
    var fileRun: String? {
        let name = (path as NSString).lastPathComponent.split(separator: ".").first.map(String.init) ?? ""
        if path.contains("/subagents/") { return name.hasPrefix("agent-") ? String(name.dropFirst(6)) : nil }
        return UUID(uuidString: name) != nil ? name : nil
    }
    /// True when a line of this run belongs to the run whose file this is. A chat that goes on from another starts with that one's lines.
    mutating func isOwn(_ run: String) -> Bool {
        if tally.run == nil { tally.run = fileRun.flatMap { places.label($0, limit: 160) } ?? run }
        return tally.run == run
    }
    /// The blocks of a reply, and how it ended.
    mutating func claudeReply(_ b: UsageBytes, content: Int, stop: String?, failed: Bool, synthetic: Bool, at: Double?) {
        var used = false, first: String?, t = tally; t.saw(at)
        b.items(content) { i in
            var type: String?, name: String?, id: String?, input = -1, words: String?
            b.each(i) { k, v, e in switch k { case "type": type = b.text(v, e); case "name": name = b.text(v, e); case "id": id = b.text(v, e); case "input": input = v; case "text" where failed: words = b.start(v, e); default: break } }
            if first == nil { first = words }
            guard type == "tool_use" else { return }; used = true; t.use(places.label(name, limit: 60))
            if gone == nil, let id, b.isObject(input) { jobTool(b, input, id) }
            guard let name, Self.claudeEdits.contains(name), b.isObject(input) else { return }
            b.each(input) { k, v, e in if k == "file_path" || k == "notebook_path", let f = b.text(v, e) { t.change(f, id: id) } }
        }
        if !failed, !synthetic { t.wentOn(at) }
        if failed { t.end(LimitNotice.isClaude(first ?? "") ? .limit : .error, at) }
        else if synthetic { }                                              // a note of Claude Code's own
        else if used { t.end(.open, at) }
        else { switch stop { case "end_turn", "stop_sequence": t.end(.finished, at); case "refusal": t.end(.error, at); case nil: t.end(.unknown, nil); default: t.end(.open, at) } }      // older versions never say how a reply ended
        tally = t
    }
    /// A line of the person or of a tool.
    mutating func claudeUser(_ b: UsageBytes, message: Int, result: Int, meta: Bool, at: Double?) {
        var content = -1, end = -1, results = 0, stopped = false, words: String?, t = tally; t.saw(at)
        guard b.each(message, { k, v, e in if k == "content" { content = v; end = e } }), content >= 0 else { return }
        words = b.start(content, end, most: 200)
        b.items(content) { i in
            var type: String?, id: String?, bad = false, text: String?
            b.each(i) { k, v, e in switch k { case "type": type = b.text(v, e); case "tool_use_id": id = b.text(v, e); case "is_error": bad = b.isTrue(v, e); case "text": text = b.start(v, e, most: 200); default: break } }
            if type == "tool_result" { results += 1; if bad { t.fail(id) } } else if type == "text", words?.hasPrefix("<") ?? true { words = text ?? words }
        }
        stopped = words?.hasPrefix("[Request interrupted by user") ?? false
        if b.isObject(result) {
            var patch = -1, created = false, whole = 0
            b.each(result) { k, v, e in switch k { case "structuredPatch": patch = v; case "type": created = b.text(v, e) == "create"; case "content": whole = b.lines(v, e); default: break } }
            if patch >= 0 {
                t.measured += 1; if created { t.added += whole }
                b.items(patch) { h in b.each(h) { k, v, _ in if k == "lines" { b.items(v) { l in if l + 1 < b.end { if b.p[l + 1] == 43 { t.added += 1 } else if b.p[l + 1] == 45 { t.removed += 1 } } } } } }
            }
        }
        if stopped { t.end(.interrupted, at) }
        // What the tool itself sends begins with a tag. Only new words make a finished chat go on.
        else if results == 0, !meta, let words, !words.isEmpty, !words.hasPrefix("<") { t.end(.open, at) }
        tally = t
    }

    // MARK: Antigravity
    /// Antigravity names the kind of line and how it went at the front. What a tool gave back is only of use when it failed.
    static func gravityMatters(_ p: UnsafePointer<UInt8>, _ n: Int) -> Bool {
        let head = min(n, 200); if [#""type":"USER_INPUT""#, #""type":"ERROR_MESSAGE""#, #""type":"PLANNER_RESPONSE""#, #""status":"ERROR""#, #""status":"CANCELED""#].contains(where: { UsageBytes.find($0, p, head) != nil }) { return true }
        return UsageBytes.find(#""input_tokens""#, p, n) != nil
    }
    mutating func gravityStep(_ b: UsageBytes, run: String, at: Double?) {
        var type: String?, status: String?, error: String?, calls = -1, said = false; b.each { k, v, e in
            switch k { case "type": type = b.text(v, e); case "status": status = b.text(v, e); case "tool_calls": calls = v; case "error": error = b.start(v, e)
            case "content": said = e - v > 2; if type == "ERROR_MESSAGE", error == nil { error = b.start(v, e) }; default: break }
        }
        if tally.run == nil { tally.run = run }; var t = tally; t.saw(at)
        switch type {
        case "USER_INPUT": t.end(.open, at)
        // Google calls a used-up limit a quota. A model without room for anyone is an error.
        case "ERROR_MESSAGE": t.end(error?.lowercased().contains("quota") == true ? .limit : .error, at)
        case "PLANNER_RESPONSE":
            var used = false
            if calls >= 0 { b.items(calls) { i in
                guard b.isObject(i) else { return }; var name: String?, args = -1; b.each(i) { k, v, e in if k == "name" { name = b.text(v, e) } else if k == "args" { args = v } }
                used = true; t.use(places.label(name, limit: 60)); guard let name, Self.gravityEdits.contains(name), b.isObject(args) else { return }
                b.each(args) { k, v, e in if k == "Path", let f = b.text(v, e) { t.change(f) } }
            } }
            if status == "CANCELED" { t.end(.interrupted, at) } else if status == "ERROR" { t.end(.error, at) }
            else { t.wentOn(at); t.end(used || !said || status != "DONE" ? .open : .finished, at) }
        default: if status == "ERROR" { t.fail(nil) } else if status == "CANCELED" { t.end(.interrupted, at) }
        }
        tally = t
    }

    // MARK: Codex
    /// `kind` is one of those above. `copied`: the line came from the chat this one was started from.
    mutating func codexStep(_ b: UsageBytes, _ kind: String, payload: Int, at: Double?, copied: Bool) {
        guard !copied else { return }
        if tally.run == nil { tally.run = state.run }
        var t = tally; t.saw(at)
        switch kind {
        case "task_started", "turn_started": t.reached = false; t.end(.open, at)
        case "task_complete", "turn_complete":
            var said = false, failed = false, info: String?
            b.each(payload) { k, v, e in
                if k == "last_agent_message" { said = !b.isNull(v, e) }
                else if k == "error", b.isObject(v) { failed = true; b.each(v) { k, v, e in if k == "codex_error_info" { info = b.text(v, e) } } }
            }
            // Older versions leave the error out. Then only a limit that was announced in the same turn tells why nothing was said.
            if !failed, said { t.wentOn(at) }
            t.end(failed ? info.map(LimitNotice.codex.contains) ?? false ? .limit : .error : said ? .finished : t.reached ? .limit : .unknown, at)
        case "turn_aborted":
            var why: String?; b.each(payload) { k, v, e in if k == "reason" { why = b.text(v, e) } }
            t.end(why == "budget_limited" ? .limit : .interrupted, at)
        case "patch_apply_end":
            var good = false, changes = -1; b.each(payload) { k, v, e in if k == "success" { good = b.isTrue(v, e) } else if k == "changes" { changes = v } }
            if good { Self.changes(b, changes, &t) }
        case "mcp_tool_call_end":
            b.each(payload) { k, v, _ in if k == "result", b.isObject(v) { b.each(v) { k, v, _ in
                if k == "Err" { t.fail(nil) } else if k == "Ok", b.isObject(v) { b.each(v) { k, v, e in if k == "isError" || k == "is_error", b.isTrue(v, e) { t.fail(nil) } } }
            } } }
        case "item_completed":
            var item = -1; b.each(payload) { k, v, _ in if k == "item" { item = v } }; guard b.isObject(item) else { return }
            var type: String?, status: String?, tool: String?, changes = -1
            var command: Range<Int>?, output: Range<Int>?, exit: Int?
            b.each(item) { k, v, e in switch k {
            case "type": type = b.text(v, e); case "status": status = b.text(v, e); case "tool": tool = b.text(v, e); case "changes": changes = v
            case "command": command = v..<e; case "aggregated_output": output = v..<e; case "exit_code": exit = b.count(v, e)
            default: break
            } }
            if gone == nil, type == "CommandExecution", let command { jobItem(b, command, output, exit, status, at) }
            if type != "Plan" { t.items = true }              // older chats write only their plans in this way
            let name: String? = switch type { case "CommandExecution": "shell"; case "FileChange": "apply_patch"; case "WebSearch": "web_search"; case "ImageView": "view_image"; case "ImageGeneration": "image_generation"
                case "McpToolCall", "DynamicToolCall", "CollabAgentToolCall": places.label(tool, limit: 60) ?? "unknown"; default: nil }
            guard let name else { break }
            t.wentOn(at); t.use(name); if status == "failed" || status == "declined" { t.fail(nil) } else if type == "FileChange" { Self.changes(b, changes, &t) }
        case _ where Self.isIn(Self.results, kind):
            guard !t.items else { return }; var end = -1, from = -1
            var id: Range<Int>?
            b.each(payload) { k, v, e in if k == "output" { from = v; end = e } else if k == "call_id" { id = v..<e } }
            if gone == nil, state.job?.open != nil, let id, id.count <= 256, let name = b.text(id.lowerBound, id.upperBound) { jobOutput(b, name, from, end, at) }
            if end - from >= 2, b.p[from] == 34, Self.failed(b, from, end) || Self.failedInside(b, from, end) { t.fail(nil) }
        // A message that says "token_ near its start is looked at as well, and is no tool.
        case _ where !Self.isIn(Self.calls, kind): return
        default:
            guard !t.items else { return }; var name: String?; b.each(payload) { k, v, e in if k == "name" { name = b.text(v, e) } }
            if gone == nil, kind == "function_call" || kind == "custom_tool_call" { jobCall(b, payload, name) }
            t.wentOn(at); t.use(name.map { places.label($0, limit: 60) ?? "unknown" } ?? ["local_shell_call": "shell", "web_search_call": "web_search", "tool_search_call": "tool_search", "image_generation_call": "image_generation"][kind])
        }
        tally = t
    }
    /// The heading Codex puts above what a command wrote. Words further down are the command's own.
    /// Looked for in the first 400 bytes, just as they are written in the line: a command can give back a lot, and nothing of it is taken out.
    private static func failed(_ b: UsageBytes, _ a: Int, _ e: Int) -> Bool {
        let p = b.p, from = a + 1, end = min(e - 1, a + 400)
        /// Just after a line break, which is written as \n here. One more backslash before it, and it is a letter.
        func fresh(_ i: Int) -> Bool {
            guard i >= from + 2, p[i - 1] == 110 else { return false }; var back = i - 2; while back >= from, p[back] == 92 { back -= 1 }
            return (i - back) & 1 == 1
        }
        var head = end, at = from
        while let i = UsageBytes.find("Output:", p + at, head - at) { if fresh(at + i) { head = at + i; break }; at += i + 7 }
        for mark: StaticString in ["Process exited with code ", "Exit code: "] {
            guard let i = UsageBytes.find(mark, p + from, head - from), i == 0 || fresh(from + i) else { continue }
            let code = from + i + mark.utf8CodeUnitCount; return code >= head || p[code] != 48
        }
        return false
    }
    /// The oldest versions wrap it as JSON in a text, with the exit code at its end.
    private static func failedInside(_ b: UsageBytes, _ a: Int, _ e: Int) -> Bool {
        let n = min(160, e - a), at = e - n; guard n > 20, b.p[a] == 34, b.p[a + 1] == 123, let i = UsageBytes.find(#"\"exit_code\":"#, b.p + at, n) else { return false }
        return b.p[at + i + 14] != 48
    }
    private static func changes(_ b: UsageBytes, _ at: Int, _ t: inout RunTally) {
        guard b.isObject(at) else { return }
        b.each(at) { file, v, _ in
            t.change(file.text); var kind: String?, add = 0, cut = 0, lines = 0, told = false
            b.each(v) { k, v, e in switch k { case "type": kind = b.text(v, e); case "content": lines = b.lines(v, e); told = true; case "unified_diff": (add, cut) = b.diff(v, e); told = true; default: break } }
            if told { t.measured += 1; t.added += kind == "add" ? lines : add; t.removed += kind == "delete" ? lines : cut }
        }
    }
}
