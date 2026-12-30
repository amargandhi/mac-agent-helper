import CryptoKit
import Foundation
import HelperCore

/// As the JSON reader made it. As a Swift dictionary every name and value of a line would be taken over, for the few that are looked at.
private typealias Object = NSDictionary

struct TranscriptParser {
    var state: Checkpoint
    let file: TranscriptFile
    var batch = Batch(), places = UsagePlaces()

    /// A line with half a pictogram, as JavaScript writes one where it cut a text to length, or with bytes that are no text, is no JSON to macOS. The same line
    /// with the sign for something unreadable in those places. nil: nothing of that kind is wrong with it.
    static func mended(_ data: Data) -> Data? {
        var b = Array(String(decoding: data, as: UTF8.self).utf8), i = 0, isMended = !b.elementsEqual(data)
        func unit(_ at: Int) -> UInt16? { at + 6 <= b.count && b[at] == 92 && b[at + 1] == 117 ? UInt16(String(decoding: b[at + 2..<at + 6], as: UTF8.self), radix: 16) : nil }
        while i < b.count {
            guard b[i] == 92 else { i += 1; continue }
            guard let u = unit(i), (0xD800...0xDFFF).contains(u) else { i += 2; continue }
            if u < 0xDC00, let v = unit(i + 6), (0xDC00...0xDFFF).contains(v) { i += 12; continue }
            b.replaceSubrange(i + 2..<i + 6, with: Array("fffd".utf8)); isMended = true; i += 6
        }
        return isMended ? Data(b) : nil
    }

    /// Only the transcript reader has no use for inline picture bytes. Keep the
    /// structure, all text blocks and the original record for the other readers.
    /// Accept only literal, unescaped ASCII in Codex's two picture fields. Escaped
    /// quotes in a prompt cannot match the literal key and its closing quote.
    static func withoutPictures(_ data: Data) -> Data? {
        guard data.count >= 16 << 10 else { return nil }
        return data.withUnsafeBytes { raw -> Data? in
            guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            let n = raw.count, front = min(n, 256)
            guard UsageBytes.find(#""type":"response_item""#, p, front) != nil ||
                  UsageBytes.find(#""type":"event_msg""#, p, front) != nil else { return nil }

            func pictureEnd(_ start: Int) -> Int? {
                guard UsageBytes.at(#""data:image/"#, p, start, n),
                      let q = memchr(p + start + 1, 34, n - start - 1) else { return nil }
                let end = UnsafeRawPointer(p).distance(to: UnsafeRawPointer(q))
                // Never turn an invalid escape, control byte or broken UTF-8 into valid JSON.
                var i = start + 1
                guard memchr(p + i, 92, end - i) == nil else { return nil }
                // The high bit flags non-ASCII, subtracting a space flags controls,
                // and adding one flags DEL. Any carry or borrow already means a bad byte.
                while i + 8 <= end {
                    let v = LineSigns.word(p + i)
                    let high = v | (v &- 0x2020202020202020) | (v &+ 0x0101010101010101)
                    if high & 0x8080808080808080 != 0 { return nil }
                    i += 8
                }
                while i < end { if p[i] < 32 || p[i] > 126 || p[i] == 92 { return nil }; i += 1 }
                return end
            }
            let url: StaticString = #""image_url":"#, list: StaticString = #""images":["#
            var i = 0, removed = 0, spans: [Range<Int>] = []
            while let offset = UsageBytes.find(#""image"#, p + i, n - i) {
                let key = i + offset
                i = key + 1
                guard key > 0, p[key - 1] != 92 else { continue }
                let array = UsageBytes.at(list, p, key, n)
                guard array || UsageBytes.at(url, p, key, n) else { continue }
                i = key + (array ? list : url).utf8CodeUnitCount
                while let end = pictureEnd(i) {
                    let span = i + 1..<end
                    if span.count >= 4096 { spans.append(span); removed += span.count }
                    i = end + 1
                    guard array, i < n, p[i] == 44 else { break }
                    i += 1
                }
            }
            // Do not copy a large message to save a small attachment.
            guard removed >= n / 2 else { return nil }
            var result = Data(capacity: n - removed), from = 0
            for span in spans {
                result.append(p + from, count: span.lowerBound - from)
                from = span.upperBound
            }
            result.append(p + from, count: n - from)
            return result
        }
    }

    /// `ended`: the line had its line break. Without one it may be half written, so no short cut is taken.
    mutating func consume(_ data: Data, ended: Bool = true) -> Bool {
        if ended, let at = skippable(data) { if let at { meet(at); state.last = max(state.last ?? at, at) }; return true }
        let row: Object
        let compact = ended && state.tool == "codex" ? Self.withoutPictures(data) : nil
        do { guard let r = try JSONDepth.safeObject(with: compact ?? data) as? Object else { return false }; row = r }
        catch is JSONDepth.TooDeep { if ended { state.deep = (state.deep ?? 0) + 1 }; return false }
        catch { guard ended, let other = Self.mended(data), let r = (try? JSONDepth.safeObject(with: other)) as? Object else { return false }; row = r }
        guard let type = row["type"] as? String else { return true }
        if let fork = row["forkedFrom"] as? Object, let parent = Clean.id(fork["sessionId"] as? String),
           parent != row["sessionId"] as? String, row["isSidechain"] as? Bool != true, !file.url.pathComponents.contains("subagents") { return true }
        if let from = state.ownFrom, let n = row["ordinal"] as? Int, n < from { return true }        // its parent's line
        let date = Self.time(row["timestamp"] ?? row["created_at"] ?? (row["payload"] as? Object)?["timestamp"])
        if let date { meet(date); if let gone = state.gone, date <= gone, !state.isPast { return true } }          // an old line among the new ones
        // Without a time, what stands before the first line that is new is as old as what was cleared.
        let at = date ?? state.last ?? state.gone ?? file.modified
        switch type {
        case "session_meta", "response_item", "event_msg", "turn_context":
            guard let payload = row["payload"] as? Object else { return true }
            let session = type == "session_meta" ? (payload["id"] ?? payload["session_id"]) as? String : nil
            identify("codex", session, date: date)
            codex(type, payload, at: at)
        case "user", "assistant":
            guard let message = row["message"] as? Object else { return true }
            let side = row["isSidechain"] as? Bool == true || file.url.pathComponents.contains("subagents")
            identify("claude", claudeID(row, side: side), date: date)
            claude(type, row, message, side: side, at: at)
        case "attachment":
            // A prompt typed while the agent was working is only written here, as is each notice it was sent.
            guard let a = row["attachment"] as? Object, a["type"] as? String == "queued_command", a["commandMode"] as? String == "prompt", a["isMeta"] as? Bool != true else { return true }
            let text = a["prompt"] as? String ?? Self.content(["role": "user", "content": a["prompt"] ?? ""]), side = row["isSidechain"] as? Bool == true || file.url.pathComponents.contains("subagents")
            guard let author = Self.author(entry: row["entrypoint"] as? String, source: "prompt", kind: Self.kind(a["origin"]), side: side) else { return true }
            identify("claude", claudeID(row, side: side), date: date)
            addText(text, id: row["uuid"], author: author, at: at, source: type)
        case "custom-title": state.named = Clean.label(row["customTitle"] as? String)
        case "summary":
            // Older versions put the summaries of other chats at the front too. Only one about a line of this file is its name.
            guard let leaf = row["leafUuid"] as? String, let name = Clean.label(row["summary"] as? String) else { break }
            if state.lines?.contains(messageID(leaf)) == true { state.suggested = name } else { var w = state.waiting ?? [:]; if w.count < 50 { w[messageID(leaf)] = name }; state.waiting = w }
        case "ai-title": state.suggested = Clean.label(row["aiTitle"] as? String) ?? state.suggested
        case "USER_INPUT", "PLANNER_RESPONSE":
            let folder = file.url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let session = file.url.pathComponents.contains(".system_generated") ? folder.lastPathComponent : nil
            identify("antigravity", session, date: date)
            antigravity(type, row, at: at)
        default: break
        }
        return true
    }

    /// The first line that is newer than what was cleared: the title and the rest of what came before are not taken along.
    private mutating func meet(_ date: Double) { if state.isPast, let gone = state.gone, date > gone { state.forget() } }

    /// The start of a line that is too long to read. Nearly always it is a picture or what a tool gave back, and none of what was said.
    func isOutput(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
            let front = min(raw.count, 1024); func has(_ t: StaticString, _ n: Int) -> Bool { UsageBytes.find(t, p, n) != nil }
            if has(#""type":"compacted""#, front) || has(#""type":"response_item""#, front) && !has(#""payload":{"type":"message""#, front) { return true }
            if has(#""type":"event_msg""#, front) { return !has(#""type":"user_message""#, front) && !has(#""type":"agent_message""#, front) && !has(#""type":"task_complete""#, front) && !has(#""type":"UserMessage""#, front) && !has(#""type":"AgentMessage""#, front) }
            return has(#""type":"tool_result""#, raw.count) || has(#""type":"tool_use""#, raw.count) || has(#""toolUseResult""#, raw.count)
        }
    }

    /// Tool calls and their results are most of a chat and none of its text. They are known by their markers, and only
    /// their time is read. A marker inside someone's words has its quotes escaped, so it is never taken for one.
    private func skippable(_ data: Data) -> Double?? {
        guard state.id != nil, state.model != nil, data.count > 512 else { return nil }
        return data.withUnsafeBytes { raw -> Double?? in
            guard let p = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            let n = raw.count
            if state.tool == "codex" {
                let front = min(n, 256); func has(_ t: StaticString) -> Bool { UsageBytes.find(t, p, front) != nil }
                if has(#""type":"response_item""#) { guard has(#""payload":{"type":""#), !has(#""payload":{"type":"message""#) else { return nil } }
                else if has(#""type":"event_msg""#) {
                    guard has(#""payload":{"type":""#), !has(#""type":"task_started""#), !has(#""type":"task_complete""#), !has(#""type":"user_message""#), !has(#""type":"agent_message""#) else { return nil }
                    if has(#""type":"item_completed""#) {
                        // With a picture before the item type, look past the header.
                        // A tool result with reordered fields still needs no JSON object.
                        let typeFirst = UsageBytes.find(#""item":{"type":""#, p, min(n, 700)) != nil
                        let through = typeFirst ? min(n, 700 + 16) : n
                        if UsageBytes.find(#""UserMessage""#, p, through) != nil ||
                           UsageBytes.find(#""AgentMessage""#, p, through) != nil { return nil }
                    }
                } else if !has(#""type":"compacted""#) { return nil }
            } else if state.tool == "claude" {
                guard UsageBytes.find(#""type":""#, p, n) != nil else { return nil }          // written with other spacing: read it in full
                if UsageBytes.find(#""type":"user""#, p, n) == nil, UsageBytes.find(#""type":"assistant""#, p, n) == nil {
                    return UsageBytes.find(#""queued_command""#, p, n) != nil || UsageBytes.find(#"-title""#, p, n) != nil ? nil : .some(nil)
                }
                guard UsageBytes.find(#""type":"tool_result""#, p, n) != nil || UsageBytes.find(#""type":"tool_use""#, p, n) != nil else { return nil }
            } else { return nil }
            let line = UsageBytes(p: p, end: n)
            var at: Double?
            return line.each(0, { key, v, end in if key == "timestamp" { at = line.time(v, end) } }) ? .some(at) : nil
        }
    }

    private static func time(_ value: Any?) -> Double? {
        if let s = value as? String { return UsageBytes.time(s) }
        guard let n = value as? Double, n > 0, n < 1e14 else { return nil }
        return n > 1e11 ? n / 1000 : n
    }

    /// A chat that goes on from another one starts with that one's lines, under its old id. Claude names the file after the new one.
    private func claudeID(_ row: Object, side: Bool) -> String? {
        if side { return row["agentId"] as? String }
        let name = file.url.lastPathComponent.split(separator: ".").first.map(String.init) ?? ""
        return UUID(uuidString: name) == nil ? row["sessionId"] as? String : name
    }
    private mutating func identify(_ tool: String, _ id: String?, date: Double?) {
        if state.id == nil {
            state.id = Clean.id(id) ?? tool + "-" + Text.shortHash(file.url.path)
            state.tool = tool
        }
        if let date {
            state.started = min(state.started ?? date, date)
            state.last = max(state.last ?? date, date)
        }
    }

    private mutating func metadata(_ row: Object) {
        if state.project == nil, let path = (row["cwd"] ?? row["project"]) as? String, Clean.allowed(path) {
            state.project = places.look(path).project
        }
        if let m = Clean.label(row["model"] as? String), m != "<synthetic>" { state.model = m }     // Claude Code's own notes, not a model
        state.effort = Clean.label((row["effort"] ?? row["reasoning_effort"]) as? String) ?? state.effort
    }

    private mutating func claude(_ type: String, _ row: Object, _ msg: Object, side: Bool, at: Double) {
        metadata(row)
        if let id = row["uuid"] as? String { let l = messageID(id); state.lines = (state.lines ?? []).suffix(5) + [l]; if let name = state.waiting?[l] { state.suggested = name; state.waiting?[l] = nil } }
        let blocks = msg["content"] as? [Object] ?? []
        if type == "user" {
            guard row["isMeta"] as? Bool != true, row["isCompactSummary"] as? Bool != true,
                  row["toolUseResult"] == nil, !blocks.contains(where: { $0["type"] as? String == "tool_result" })
            else { return }
            let source = row["turnOrigin"] as? String ?? row["promptSource"] as? String ?? row["promptBy"] as? String
            let entry = row["entrypoint"] as? String
            guard let author = Self.author(entry: entry, source: source, kind: Self.kind(row["origin"]), side: side) else { return }
            addText(Self.content(msg), id: row["uuid"], author: author, at: at, source: type)
        } else {
            metadata(msg)
            let id = msg["id"] ?? row["uuid"]
            let stop = msg["stop_reason"] as? String
            // What Claude Code writes itself, such as "you are out of usage", ends the turn but is nobody's answer.
            if row["isApiErrorMessage"] as? Bool == true || msg["model"] as? String == "<synthetic>" { state.ended = at; return }
            guard stop == nil || ["end_turn", "stop_sequence", "max_tokens"].contains(stop),
                  !blocks.contains(where: { $0["type"] as? String == "tool_use" }) else { return }
            addText(Self.content(msg), id: id, at: at)
            if stop != nil { state.ended = at }
        }
    }

    /// `origin` says who sent it when that was not simply the person at the keyboard.
    private static func kind(_ origin: Any?) -> String? { (origin as? Object)?["kind"] as? String ?? origin as? String }
    /// nil for a notice from the tool itself, which is nobody's prompt.
    private static func author(entry: String?, source: String?, kind: String?, side: Bool) -> String? {
        if kind == "task-notification" || source == "task_notification" { return nil }
        if side || kind.map({ $0 != "human" }) ?? false || ["agent", "subagent", "automation", "peer", "coordinator", "scheduled", "host_synthetic"].contains(source) { return "agent" }
        if t3(entry) || t3(source) { return "t3" }
        if kind == "human" || ["human", "user", "owner", "interactive", "prompt"].contains(source) || source == nil && ["cli", "claude-desktop"].contains(entry) { return "owner" }
        return "unknown"
    }

    private static func t3(_ name: String?) -> Bool {
        ["t3", "t3code", "t3-code", "t3_code", "t3 code"].contains(name?.lowercased())
    }

    private mutating func codex(_ type: String, _ p: Object, at: Double) {
        let kind = p["type"] as? String
        let id = p["message_id"] ?? p["id"]
        switch type {
        case "session_meta":
            // The first one is this file's. A second is copied from the parent, and would make a helper look like its owner.
            guard state.origin == nil else { return }
            // A helper is named by the agent that started it: /root/check_the_dates.
            if let name = (p["agent_path"] as? String)?.split(separator: "/").last, name != "root" { state.suggested = Clean.label(name.replacingOccurrences(of: "_", with: " ")) }
            metadata(p); state.ownFrom = p["subagent_history_start_ordinal"] as? Int
            let source = p["source"] as? String
            if (p["source"] as? Object)?["subagent"] != nil || ["subagent", "agent"].contains(source)
                || p["thread_source"] as? String == "subagent" {
                state.origin = "agent"
            } else if Self.t3(source) || Self.t3(p["originator"] as? String) {
                state.origin = "t3"
            } else if ["cli", "vscode", "user", "interactive"].contains(source) {
                state.origin = "owner"
            } else { state.origin = "unknown" }
        case "turn_context": metadata(p)
        case "response_item" where kind == "message":
            if p["role"] as? String == "user" {
                addText(Self.content(p), id: id, author: state.origin ?? "unknown", at: at, source: type)
            } else if p["role"] as? String == "assistant",
                      p["phase"] == nil || p["phase"] as? String == "final_answer" {
                addText(Self.content(p), id: id, at: at, source: type)
            }
        case "event_msg":
            switch kind {
            case "task_started":
                state.ended = nil
                state.answerSeen = false
            case "task_complete":
                if state.answerSeen != true {
                    addText(p["last_agent_message"] as? String, id: id, at: at, source: type)
                }
                state.ended = at
            case "user_message":
                addText(p["message"] as? String, id: id, author: state.origin ?? "unknown", at: at, source: type)
            case "agent_message" where p["phase"] as? String == "final_answer":
                addText(p["message"] as? String, id: id, at: at, source: type)
            case "item_completed":
                // The same words may also be in a response_item. In some chats only this form is there.
                guard let i = p["item"] as? Object else { return }
                if i["type"] as? String == "UserMessage" { addText(Self.content(["role": "user", "content": i["content"] ?? ""]), id: i["id"], author: state.origin ?? "unknown", at: at, source: "item") }
                else if i["type"] as? String == "AgentMessage", i["phase"] as? String ?? "final_answer" == "final_answer" { addText(Self.content(i), id: i["id"], at: at, source: "item") }
            default: break
            }
        default: break
        }
    }

    private mutating func antigravity(_ type: String, _ row: Object, at: Double) {
        metadata(row)
        let id = (row["step_index"] as? Int).map(String.init)
        if state.project == nil || row["model"] == nil, let c = places.gravity.chat(file.url.path) {
            if state.project == nil, let f = c.folder, Clean.allowed(f) { state.project = places.look(f).project }
            if row["model"] == nil, let m = c.model(row["step_index"] as? Int ?? 0)?.name { state.model = m }
        }
        if type == "USER_INPUT" {
            let author = row["source"] as? String == "USER_EXPLICIT" ? "owner" : "unknown"
            addText((row["content"] as? String).flatMap(Self.request), id: id, author: author, at: at)
        } else {
            if (row["tool_calls"] as? [Any] ?? []).isEmpty {
                addText(row["content"] as? String, id: id, at: at)
            }
        }
    }

    func messageID(_ id: Any?) -> String {
        if let id = id as? String, !id.isEmpty { return Self.fingerprint(id) }
        return "line-\(state.offset)"
    }

    /// Same bytes as kind + text, without building a second message and then a Data copy.
    private static func fingerprint(_ text: String, kind: String? = nil) -> String {
        var hash = SHA256(), text = text
        if var kind { kind.withUTF8 { hash.update(bufferPointer: UnsafeRawBufferPointer($0)) } }
        text.withUTF8 { hash.update(bufferPointer: UnsafeRawBufferPointer($0)) }
        return Data(hash.finalize().prefix(16)).base64EncodedString()
    }

    private static let contextPrefixes = [
        "# AGENTS.md instructions", "<environment_context>", "<INSTRUCTIONS>", "<system-reminder>",
        "<local-command-", "<command-name>", "<task-notification>", "<turn_aborted>", "<subagent_notification>",
        "<recommended_plugins>", "<codex_internal_context", "<external_codex_apps_", "<image>", "<image name=", "</image>"
    ]
    /// The tool's own notes can stand in front of someone's words in the same text. nil when nothing else is there.
    private static func words(_ text: String) -> String? {
        var t = Substring(text).drop { $0.isWhitespace }
        while t.hasPrefix("<system-reminder>"), let end = t.range(of: "</system-reminder>") { t = t[end.upperBound...].drop { $0.isWhitespace } }
        return t.isEmpty || contextPrefixes.contains(where: t.hasPrefix) ? nil : String(t)
    }
    /// Antigravity wraps a prompt and puts the time, the open files and its settings after it.
    private static func request(_ text: String) -> String? {
        var t = Substring(text).drop { $0.isWhitespace }; guard t.hasPrefix("<USER_REQUEST>") else { return text }
        t = t.dropFirst(14); let end = ["</USER_REQUEST>", "<ADDITIONAL_METADATA>", "<USER_SETTINGS_CHANGE>"].compactMap { t.range(of: $0)?.lowerBound }.min()
        return String(t[..<(end ?? t.endIndex)])
    }

    /// What the JSON reader gives is still its own kind of text, and every look at it goes letter by letter. Its own copying does not.
    private static func own(_ s: String) -> String {
        if s.utf8.withContiguousStorageIfAvailable({ _ in }) != nil { return s }
        if let d = (s as NSString).data(using: String.Encoding.utf8.rawValue) { return String(decoding: d, as: UTF8.self) }
        var s = s; s.makeContiguousUTF8(); return s              // half a letter, which UTF-8 cannot say
    }
    private static func content(_ message: Object) -> String? {
        let user = message["role"] as? String == "user"
        if let text = (message["content"] as? String).map(own) { return user ? words(text) : text }
        let blocks = message["content"] as? [Object] ?? []
        func part(_ block: Object) -> String? {
            guard ["text", "input_text", "output_text"].contains((block["type"] as? String)?.lowercased()) else { return nil }
            guard let text = (block["text"] as? String).map(own) else { return nil }
            return user ? words(text) : text
        }
        if blocks.count == 1 { return part(blocks[0]) ?? "" }
        return blocks.compactMap(part).joined(separator: "\n")
    }

    private mutating func addText(_ raw: String?, id: Any?, author: String? = nil, at: Double, source: String? = nil) {
        guard let raw = raw.map(Self.own) else { return }
        guard let first = raw.utf8.first, let last = raw.utf8.last else { return }
        let text = (33...126).contains(first) && (33...126).contains(last)
            ? raw : raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let kind = author == nil ? "answer" : "prompt"
        if author != nil, Self.contextPrefixes.contains(where: text.hasPrefix) { return }
        if let source {
            // One message is written in up to three forms, one after the other. The same words in a form already seen are said again.
            let fingerprint = Self.fingerprint(text, kind: kind)
            if state.mirror == fingerprint {
                let forms = state.mirrorKind?.split(separator: ",").map(String.init) ?? []
                if !forms.contains(source) { state.mirrorKind = (forms + [source]).joined(separator: ","); return }
            }
            state.mirror = fingerprint; state.mirrorKind = source
        }
        if let author {
            state.answerSeen = false
            state.ended = nil
            if state.author == nil { state.author = author }
            if author == "owner", state.title == nil {
                state.title = RunTitles.line(text) ?? Clean.label(text) ?? "Redacted prompt"
                state.author = author
            }
        } else {
            state.answerSeen = true
        }
        let body = Clean.masked(text)          // only what could be a key is left out, never the message
        batch.bytes += body.utf8.count
        batch.messages.append(.init(id: messageID(id), kind: kind, author: author ?? "agent", at: at, body: body))
    }
}
