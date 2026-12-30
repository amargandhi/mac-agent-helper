import Darwin
import Foundation
import HelperCore

extension HistoryEngine: ChatMadeReading {
    /// Only lines about a git or gh command are looked into, and of what they say only a commit's number and a pull request's address are kept.
    public func made(since: Date, runs: Set<String>?, seconds: Double) async -> (chats: [ChatMade], unread: Int) {
        try? await prepare(); let end = ProcessInfo.processInfo.systemUptime + seconds
        guard let rows = try? await context.db.run("SELECT path,size,modified,json_extract(CAST(mark AS TEXT),'$.state.run') run,json_extract(CAST(mark AS TEXT),'$.state.cwd') cwd FROM usage_file WHERE modified>=? AND iif(json_valid(CAST(mark AS TEXT)),1,0)=1 ORDER BY modified DESC", [.real(since.timeIntervalSince1970)]) else { return ([], 0) }
        return await Task.detached(priority: .utility) {
            var out: [ChatMade] = [], positions: [String: Int] = [:], unread = 0
            for r in rows {
                guard let path = r["path"]?.string, let run = r["run"]?.string, runs == nil || runs!.contains(run) else { continue }
                guard path.hasSuffix(".jsonl") || path.hasSuffix(".jsonl.zst"), !path.contains("/.system_generated/"), r["size"]?.int ?? 0 <= 400_000_000, ProcessInfo.processInfo.systemUptime < end, !Task.isCancelled, var c = MadeReader.read(path, run, end: end) else { unread += 1; continue }
                if c.folders.isEmpty, let f = r["cwd"]?.string { c.folders = [f] }
                if let i = positions[run] {
                    if let at = c.started { out[i].started = min(out[i].started ?? at, at) }
                    for f in c.folders where out[i].folders.count < 8 && !out[i].folders.contains(f) { out[i].folders.append(f) }
                    for hash in c.commits where out[i].commits.count < 2000 && !out[i].commits.contains(hash) { out[i].commits.append(hash) }
                    for span in c.quiet where out[i].quiet.count < 500 && !out[i].quiet.contains(span) { out[i].quiet.append(span) }
                    for pr in c.pulls where out[i].pulls.count < 200 && !out[i].pulls.contains(where: { $0.id == pr.id }) { out[i].pulls.append(pr) }
                } else { positions[run] = out.count; out.append(c) }
            }
            return (out, unread)
        }.value
    }
}

enum MadeReader {
    private static let words = ["commit", "gh pr", "pr-link"].map { Array($0.utf8) }
    static func read(_ path: String, _ run: String, end: Double = .infinity) -> ChatMade? {
        var c = ChatMade(run: run), open: [String: (at: Date?, commits: Bool, pulls: Bool)] = [:]
        func scan(_ all: UnsafeRawBufferPointer) {
            guard let base = all.baseAddress else { return }; var at = 0
            func has(_ w: [UInt8], _ from: Int, _ n: Int) -> Bool { w.withUnsafeBytes { memmem(base + from, n, $0.baseAddress!, w.count) != nil } }
            while at < all.count {
                let n = (memchr(base + at, 10, all.count - at).map { UnsafeRawPointer($0) - (base + at) }) ?? all.count - at; defer { at += n + 1 }
                guard n > 20, n < 20_000_000, words.contains(where: { has($0, at, n) }) || open.keys.contains(where: { has(Array($0.utf8), at, n) }) else { continue }
                autoreleasepool { if let o = try? JSONDepth.safeObject(with: Data(bytes: base + at, count: n)) as? [String: Any] { line(o, &c, &open) } }
            }
        }
        do { try TranscriptReader.scan(path, end: end, scan) } catch { return nil }
        return c
    }
    private static func line(_ o: [String: Any], _ c: inout ChatMade, _ open: inout [String: (at: Date?, commits: Bool, pulls: Bool)]) {
        let at = (o["timestamp"] as? String).flatMap(date)
        func asked(_ id: String, _ cmd: String) {
            // Each option fits in one way only. With two, a command with many of them would be looked at for ever.
            let commits = cmd.contains(#/(?:^|[\s;&|("'])git(?:\s+-[cC]\s*\S+|\s+-(?![cC])[\w-]+(?:=\S+)?)*\s+commit(?![\w-])/#), pulls = cmd.contains(#/(?:^|[\s;&|("'])gh\s+pr\s+create\b/#); guard commits || pulls, open.count < 64 else { return }
            open[id] = (at, commits, pulls); if c.started == nil { c.started = at }
            for f in ([o["cwd"] as? String] + cmd.matches(of: #/(?:\bcd\s+|\bgit\s+-C\s+)["']?((?:/|~/)[^\s"';&|\\]+)/#).map { String($0.1) }).compactMap({ $0 }) where c.folders.count < 8 && !c.folders.contains(f) && Clean.allowed(f) { c.folders.append(f) }
        }
        func answered(_ id: String, _ text: String) {
            guard let x = open.removeValue(forKey: id) else { return }
            if x.commits {
                let found = text.matches(of: #/(?m)^\[[^\]\n]{1,300} ([0-9a-f]{7,40})\] /#).map { String($0.1) }
                for s in found where !c.commits.contains(s) && c.commits.count < 2000 { c.commits.append(s) }
                if found.isEmpty, let a = x.at, let b = at, b >= a, c.quiet.count < 500 { c.quiet.append(.init(from: a, to: b)) }
            }
            // `gh pr create` answers with the address on a line of its own. One in the middle of a line is something else, such as a search that found the words.
            if x.pulls { for m in text.matches(of: #/(?m)^https:\/\/([A-Za-z0-9.-]+)\/([\w.-]+\/[\w.-]+)\/pull\/([0-9]{1,9})\s*$/#).suffix(1) { pull(String(m.1), String(m.2), Int(m.3)) } }
        }
        func pull(_ host: String, _ repo: String, _ n: Int?) {
            guard let n, let r = GitHubName.remote("https://\(host)/\(repo)", hosts: [host.lowercased()]) else { return }; let p = WorkPull(host: r.host, repo: r.name, number: n); if !c.pulls.contains(where: { $0.id == p.id }), c.pulls.count < 200 { c.pulls.append(p) }
        }
        func text(_ v: Any?) -> String { if let s = v as? String { return s }; if let l = v as? [[String: Any]] { return l.compactMap { $0["text"] as? String }.joined(separator: "\n") }; if let d = v as? [String: Any] { return text(d["content"] ?? d["output"]) }; return "" }
        if o["type"] as? String == "pr-link", let u = o["prUrl"] as? String { if let m = u.wholeMatch(of: #/https:\/\/([A-Za-z0-9.-]+)\/([\w.-]+\/[\w.-]+)\/pull\/([0-9]{1,9})\/?/#) { pull(String(m.1), String(m.2), Int(m.3)) }; return }
        if let l = (o["message"] as? [String: Any])?["content"] as? [[String: Any]] {
            for x in l {
                if x["type"] as? String == "tool_use", let id = x["id"] as? String, let cmd = (x["input"] as? [String: Any])?["command"] as? String { asked(id, cmd) }
                else if x["type"] as? String == "tool_result", let id = x["tool_use_id"] as? String { answered(id, text(x["content"])) }
            }
        } else if let p = o["payload"] as? [String: Any], let id = p["call_id"] as? String, let t = p["type"] as? String {
            if ["function_call", "custom_tool_call"].contains(t) { asked(id, plain(p["arguments"] ?? p["input"])) } else if ["function_call_output", "custom_tool_call_output"].contains(t) { answered(id, text(p["output"])) }
        }
    }
    /// What Codex passes to its shell is JSON in a text, or a short script.
    private static func plain(_ v: Any?) -> String {
        guard let s = v as? String else { return "" }
        if let o = (try? JSONDepth.safeObject(with: Data(s.utf8))) as? [String: Any] { return (o["cmd"] as? String) ?? (o["command"] as? String) ?? (o["command"] as? [String])?.joined(separator: " ") ?? "" }; return s
    }
    static func date(_ s: String) -> Date? { (try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date(s, strategy: .iso8601)) }
}
