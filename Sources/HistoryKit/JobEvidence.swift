import CryptoKit
import Foundation
import HelperCore

extension JobEvidence {
    mutating func add(_ o: JobEvidence) {
        run = o.run ?? run; parent = o.parent ?? parent; folder = o.folder ?? folder; start = start ?? o.start
        commits += o.commits; tests += o.tests; rules += o.rules; flags.formUnion(o.flags)
    }
}

extension UsageParser {
    mutating func takeJob() -> JobEvidence {
        defer { job = JobEvidence() }
        guard gone == nil else { return JobEvidence() }
        job.run = state.tool == .codex ? state.run : state.tally?.run
        if let run = job.run, let chat = state.chat, run != chat { job.parent = chat }
        return job
    }

    mutating func jobCodexStart(_ b: UsageBytes, _ git: Int, _ at: Double?) {
        guard let at else { return }
        var head: String?, branch: String?
        b.each(git) { k, v, e in
            if k == "commit_hash", e - v <= 66, let s = b.text(v, e), JobTables.bytes(s) != nil { head = s.lowercased() }
            if k == "branch", e - v <= 6 * JobTables.branch + 2 { branch = JobTables.branch(b.text(v, e)) }
        }
        job.start = .init(at: at, head: head, branch: branch)
        if head != nil || branch != nil { job.flags.insert(.told) }
    }

    /// An attachment or a tool answer may be the only reason for reading this line. Check ownership without initialising the tally.
    mutating func jobExtra(_ b: UsageBytes, session: String?, parent: String?, agent: String?, side: Bool, attachment: Int, message: Int, result: Int, at: Double?, directory: Range<Int>?, branch: Range<Int>?) {
        guard gone == nil, let chat = places.label(session, limit: 160), parent == nil || parent == session else { return }
        let run = side || path.contains("/subagents/") ? places.label(agent, limit: 160) ?? chat : chat
        guard (state.tally?.run ?? fileRun ?? run) == run else { return }
        jobClaude(b, at, chat, run, directory, branch)
        if attachment >= 0, let at { jobFiles(b, attachment, at) }
        if message >= 0, state.job?.open != nil { jobUser(b, message, result, false, at) }
    }

    mutating func jobClaude(_ b: UsageBytes, _ at: Double?, _ chat: String, _ run: String, _ directory: Range<Int>?, _ branch: Range<Int>?) {
        if chat != run { job.parent = chat }
        if !jobBegan, let at, state.tally?.whole == true, state.tally?.last == nil {
            jobBegan = true
            let name = branch.flatMap { $0.count <= 6 * JobTables.branch + 2 ? JobTables.branch(b.text($0.lowerBound, $0.upperBound)) : nil }
            job.start = .init(at: at, branch: name)
            if name != nil { job.flags.insert(.told) }
        }
        guard let r = directory else { return }
        let bytes = UnsafeBufferPointer(start: b.p + r.lowerBound, count: r.count)
        if jobCwd?.elementsEqual(bytes) != true {
            jobPlace = b.text(r.lowerBound, r.upperBound)
            jobCwd = r.count <= 24578 ? Array(bytes) : nil
            if let folder = Self.folder(jobPlace) { job.folder = folder }
        } else if job.folder == nil { job.folder = Self.folder(jobPlace) }
    }

    // MARK: Rules. The same words have the same fingerprint, whoever read them and from which folder. RuleTexts.swift
    private mutating func rule(_ words: String, _ kind: JobCard.Rule.Kind, _ at: Double, name: String? = nil, place: String? = nil, whole: String? = nil) {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines); guard !text.isEmpty else { return }
        let hash = RuleTexts.hash(text), key = hash.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        var seen = state.job?.rules ?? []
        guard !seen.contains(key), seen.count < 24 else { return }
        seen.append(key); if state.job == nil { state.job = JobState() }; state.job?.rules = seen
        job.rules.append(.init(hash: hash, kind: kind, name: name, bytes: text.utf8.count, at: at, text: text, place: place.map { RuleTexts.short($0, home: places.home) }, was: RuleTexts.hash(whole ?? words)))
    }

    private mutating func jobFiles(_ b: UsageBytes, _ attachment: Int, _ at: Double) {
        var instructions = false, files = -1
        b.each(attachment) { k, v, e in
            if k == "type" { instructions = b.text(v, e) == "instructions" } else if k == "files" { files = v }
        }
        guard instructions else { return }
        b.items(files) { i in
            guard (state.job?.rules?.count ?? 0) < 24 else { return }
            var kind = JobCard.Rule.Kind.other, text: String?, place: String?
            b.each(i) { k, v, e in
                if k == "content" { text = b.text(v, e) }
                if k == "path", e - v <= 4096 { place = b.text(v, e) }
                if k == "type" { switch b.text(v, e) { case "User": kind = .user; case "Project": kind = .project; case "AutoMem": kind = .memory; default: break } }
            }
            if let text { rule(text, kind, at, place: place) }
        }
    }

    mutating func jobAgents(_ b: UsageBytes, _ payload: Int, _ at: Double?) {
        guard let at else { return }
        var user = false, content = -1
        b.each(payload) { k, v, e in if k == "role" { user = b.text(v, e) == "user" } else if k == "content" { content = v } }
        guard user, let r = b.jobText(content, type: "input_text"), b.begins("# AGENTS.md instructions", r),
              let text = b.text(r.lowerBound, r.upperBound) else { return }
        for part in RuleTexts.codex(text, home: RuleTexts.codexHome(path)) { rule(part.text, .agents, at, place: part.place, whole: text) }
    }

    mutating func jobUser(_ b: UsageBytes, _ message: Int, _ toolResult: Int, _ skill: Bool, _ at: Double?) {
        var content: Range<Int>?
        b.each(message) { k, v, e in if k == "content" { content = v..<e } }
        guard let content else { return }
        if skill, let at, let r = b.outputText(content), b.begins("Base directory for this skill: ", r),
           let text = b.text(r.lowerBound, r.upperBound) {
            let path = text.dropFirst("Base directory for this skill: ".count).prefix { !$0.isNewline }
            let name = path.split(separator: "/").last.flatMap { $0.utf8.count <= JobTables.name ? Clean.label(String($0)) : nil }
            rule(RuleTexts.skill(text), .skill, at, name: name, place: path + "/SKILL.md", whole: text)
        }
        guard state.job?.open != nil else { return }
        var interrupted = false
        b.each(toolResult) { k, v, e in if k == "interrupted" { interrupted = b.isTrue(v, e) } }
        b.items(content.lowerBound) { i in
            var result = false, id: String?, output: Range<Int>?, failed = false
            b.each(i) { k, v, e in switch k {
            case "type": result = b.text(v, e) == "tool_result"
            case "tool_use_id" where e - v <= 256: id = b.text(v, e)
            case "content": output = v..<e
            case "is_error": failed = b.isTrue(v, e)
            default: break
            } }
            guard result, let id, let call = removeJob(id) else { return }
            let r = output.flatMap { b.outputText($0) }
            var exit: Int? = failed ? nil : 0
            if let r {
                if b.begins("The user doesn't want to proceed with this tool use", r) || b.begins("Claude requested permissions to use Bash", r)
                    || b.begins("This command requires approval", r) || b.begins("<tool_use_error>", r)
                    || b.begins("Permission to use Bash with command", r) && b.hasJob("has been denied", r) { return }
                if failed {
                    let head = b.start(r.lowerBound, r.upperBound, most: 512) ?? ""
                    if let m = head.prefixMatch(of: #/Exit code ([0-9]+)(?:\s|$)/#) { exit = Int(m.1) }
                    else if head.localizedCaseInsensitiveContains("hook error") || head.localizedCaseInsensitiveContains("blocked by") { return }
                }
            }
            answer(call, b, r, at, exit: exit, interrupted: interrupted)
        }
    }
}

private extension UsageBytes {
    func hasJob(_ s: StaticString, _ r: Range<Int>) -> Bool { Self.find(s, p + r.lowerBound, r.count) != nil }
    func begins(_ s: StaticString, _ r: Range<Int>) -> Bool { r.count >= 2 && p[r.lowerBound] == 34 && Self.at(s, p, r.lowerBound + 1, r.upperBound - 1) }
    func outputText(_ r: Range<Int>) -> Range<Int>? { p[r.lowerBound] == 34 ? r : jobText(r.lowerBound, type: "text") }
    func jobText(_ content: Int, type: String) -> Range<Int>? {
        var first: Range<Int>?
        items(content) { i in
            guard first == nil else { return }
            var matches = false, text: Range<Int>?
            each(i) { k, v, e in if k == "type" { matches = self.text(v, e) == type } else if k == "text" { text = v..<e } }
            if matches { first = text }
        }
        return first
    }

    /// Cut the JSON string itself. Drop a partial line at the cut, or its end might look like a summary in its own right.
    func jobPart(_ r: Range<Int>, last: Bool, limit: Int = JobTests.limit) -> String {
        guard r.count >= 2, p[r.lowerBound] == 34 else { return "" }
        if r.count <= limit + 2 { return text(r.lowerBound, r.upperBound) ?? "" }
        let a = last ? r.upperBound - 1 - limit : r.lowerBound + 1
        var i = a, cut: Int?
        while i < a + limit - 1 {
            if p[i] != 92 { i += 1; continue }
            if p[i + 1] == 110 { cut = i; if last { break } }
            i += 2
        }
        guard let cut else { return "" }
        let lo = last ? cut + 2 : a, hi = last ? a + limit : cut
        var data = Data([34]); data.append(p + lo, count: hi - lo); data.append(34)
        return (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? String) ?? ""
    }
}

private extension UsageBytes {
    func candidate(_ r: Range<Int>) -> Bool {
        hasJob("test", r) || hasJob("commit", r) || hasJob("jest", r) || hasJob("mocha", r) || hasJob("rspec", r)
    }
    func command(_ r: Range<Int>) -> String? {
        let a = r.lowerBound
        if p[a] == 34 { return start(a, r.upperBound, most: 8192) }
        var words: [String] = [], size = 0
        items(a) { i in
            guard size < 8192, p[i] == 34, let e = LineSigns.quote(p, i + 1, r.upperBound),
                  let word = start(i, e + 1, most: 8192 - size + 2) else { return }
            words.append(word); size += word.utf8.count + 1
        }
        if words.count == 1 { return words[0] }
        if let shell = words.first?.split(separator: "/").last, ["bash", "zsh", "sh", "fish"].contains(String(shell)),
           let flag = words.firstIndex(where: { $0.hasPrefix("-") && $0.contains("c") }), flag + 1 < words.count { return words[flag + 1] }
        return words.map { word in word.contains(where: { $0.isWhitespace || ";|&".contains($0) }) ? "'" + word.replacingOccurrences(of: "'", with: "") + "'" : word }.joined(separator: " ")
    }
}

extension UsageParser {
    private mutating func waitJob(_ call: JobState.Open) {
        guard !call.id.isEmpty, call.id.utf8.count <= 128, call.id.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0 | 32) || $0 == 45 || $0 == 95 }), Clean.allowed(call.id) else { return }
        var open = state.job?.open ?? []
        guard !open.contains(where: { $0.id == call.id }) else { return }
        if open.count >= JobState.most {
            let old = open.removeFirst()
            if old.what & 1 != 0 { job.flags.insert(.lostTest) }
            if old.what & 2 != 0 { job.flags.insert(.lostCommit) }
        }
        open.append(call); if state.job == nil { state.job = JobState() }; state.job?.open = open
    }
    private mutating func removeJob(_ id: String) -> JobState.Open? {
        guard var open = state.job?.open, let i = open.firstIndex(where: { $0.id == id }) else { return nil }
        let call = open.remove(at: i); state.job?.open = open.isEmpty ? nil : open
        if state.job == JobState() { state.job = nil }
        return call
    }
    mutating func jobTool(_ b: UsageBytes, _ input: Int, _ id: String) {
        b.each(input) { k, v, e in
            if k == "command", b.p[v] == 34, b.candidate(v..<e), let script = b.command(v..<e), let call = JobState.Open.command(script, id: id) { waitJob(call) }
        }
    }
    mutating func jobItem(_ b: UsageBytes, _ command: Range<Int>, _ output: Range<Int>?, _ exit: Int?, _ status: String?, _ at: Double?) {
        guard status != "declined", b.candidate(command), let script = b.command(command), let call = JobState.Open.command(script) else { return }
        let interrupted = ["cancelled", "canceled", "interrupted", "aborted"].contains(status)
        answer(call, b, output, at, exit: exit, interrupted: interrupted)
    }
    mutating func jobCall(_ b: UsageBytes, _ payload: Int, _ name: String?) {
        let resume = name == "write_stdin"
        if resume, state.job?.open == nil { return }
        var id: String?, args: Range<Int>?
        b.each(payload) { k, v, e in
            if k == "call_id", e - v <= 256 { id = b.text(v, e) }
            if k == "arguments" || k == "input" { args = v..<e }
        }
        guard let id, let r = args, resume || b.candidate(r) else { return }
        var script: String?, session: Int?
        func arguments(_ bytes: UsageBytes, _ i: Int) {
            bytes.each(i) { k, v, e in
                if k == "cmd" || k == "command" { script = bytes.command(v..<e) }
                if k == "session_id" { session = bytes.count(v, e) }
            }
        }
        if b.isObject(r.lowerBound) { arguments(b, r.lowerBound) }
        else if var s = b.start(r.lowerBound, r.upperBound, most: 32768) {
            if s.drop(while: \.isWhitespace).first == "{" {
                s.withUTF8 { buf in if let p = buf.baseAddress { arguments(UsageBytes(p: p, end: buf.count), 0) } }
            } else { script = s }
        }
        if resume {
            if let session, let i = state.job?.open?.firstIndex(where: { $0.session == session }), Clean.id(id) != nil {
                state.job?.open?[i].id = id; state.job?.open?[i].session = nil
            }
        } else if let script, let call = JobState.Open.command(script, id: id) { waitJob(call) }
    }
    mutating func jobOutput(_ b: UsageBytes, _ id: String, _ a: Int, _ e: Int, _ at: Double?) {
        guard let i = state.job?.open?.firstIndex(where: { $0.id == id }) else { return }
        let r = e - a >= 2 && b.p[a] == 34 ? a..<e : nil
        var exit: Int?
        if let r {
            let head = b.start(a, e, most: 400) ?? ""
            for line in head.split(whereSeparator: \.isNewline) {
                if line.hasPrefix("Output:") { break }
                if let m = line.wholeMatch(of: #/Process running with session ID ([0-9]+)/#), let session = Int(m.1) {
                    state.job?.open?[i].session = session; state.job?.open?[i].partial = true; return
                }
                if let m = line.wholeMatch(of: #/(?:Process exited with code |Exit code: )(-?[0-9]+)/#) { exit = Int(m.1); break }
            }
            if head.hasPrefix("{"), let m = b.jobPart(r, last: true).firstMatch(of: #/"exit_code":\s*(-?[0-9]+)/#) { exit = Int(m.1) }
        }
        guard let call = removeJob(id) else { return }
        answer(call, b, r, at, exit: exit, interrupted: false)
    }

    private mutating func answer(_ call: JobState.Open, _ b: UsageBytes, _ r: Range<Int>?, _ at: Double?, exit: Int?, interrupted: Bool) {
        let cut = (r?.count ?? 0) > JobTests.limit + 2
        let stopped = exit.map { !(0...128).contains($0) || [124, 126, 127].contains($0) } ?? true
        func has(_ mark: StaticString) -> Bool {
            guard let r else { return false }
            return b.hasJob(mark, r.suffix(JobTests.limit)) || cut && b.hasJob(mark, r.prefix(512))
        }
        let unfinished = interrupted || stopped || has("[Request interrupted by user") || has("running in background with ID")
            || has("Command timed out after") || has("did not complete within its") || has("moved to the background")
        let tail = unfinished && call.what & 2 == 0 ? "" : r.map { b.jobPart($0, last: true) } ?? ""
        if call.what & 2 != 0 {
            let before = job.commits.count
            if cut, let r { job.committed(b.jobPart(r, last: false), at) }
            job.committed(tail, at)
            if before == job.commits.count, exit == 0 || unfinished { job.flags.insert(.lostCommit) }
        }
        guard call.what & 1 != 0 else { return }
        let family = JobCard.Family(rawValue: call.family) ?? .other
        var test: JobEvidence.Test
        if unfinished {
            job.flags.insert(.lostTest); test = .init(call: 0, at: at, family: family, result: .unknown)
        } else {
            let proves = call.proof == .both || call.proof == .success && exit == 0
            let whole = !cut && call.piped == false && call.partial != true && !has("tokens truncated") && !has("lines omitted")
            guard let read = JobTests.read(tail, family: family, failed: proves ? exit != 0 : nil, commands: call.commands ?? 1, whole: whole) else { return }
            test = read
            if cut, test.family == .cargo { job.flags.insert(.lostTest) }
        }
        // A copy and an append after an older helper dropped the mark must agree on the same answer.
        let last = state.job?.calls
        if let at, let ms = Int(exactly: (at * 1000).rounded(.down)), (Int.min / 8...Int.max / 8).contains(ms) {
            let base = ms * 8
            if let last, (base...base + 7).contains(last) {
                guard last < base + 7 else { job.flags.insert(.lostTest); return }
                test.call = last + 1
            } else { test.call = base }
        } else {
            guard last != Int.max else { job.flags.insert(.lostTest); return }
            test.call = (last ?? -1) + 1
        }
        test.at = at
        if state.job == nil { state.job = JobState() }
        state.job?.calls = test.call; job.tests.append(test)
    }
}

private extension JobEvidence {
    mutating func committed(_ output: String, _ at: Double?) {
        let lines = output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (i, line) in lines.enumerated() {
            guard let m = line.prefixMatch(of: #/\[[^\]\n]{1,300} ([0-9a-fA-F]{7,40})\] /#) else { continue }
            let sha = m.1.lowercased()
            guard !commits.contains(where: { $0.sha == sha }) else { continue }
            var c = Commit(sha: sha, at: at)
            for next in lines.dropFirst(i + 1).prefix(2) {
                guard let counts = next.wholeMatch(of: #/\s*([0-9]{1,12}) files? changed(?:, ([0-9]{1,12}) insertions?\(\+\))?(?:, ([0-9]{1,12}) deletions?\(-\))?\s*/#) else { continue }
                c.files = Int(counts.1); c.added = counts.2.flatMap { Int($0) } ?? 0; c.removed = counts.3.flatMap { Int($0) } ?? 0; break
            }
            commits.append(c)
        }
    }
}
