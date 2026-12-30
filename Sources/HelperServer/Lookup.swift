import Foundation
import HelperCore

/// Which Mac was meant, and what became of a request. Both decide whose files change, so neither ever guesses.
extension Router {
    // MARK: Which Mac
    /// The words as given. Absent is nil; an empty name is a mistake, never "this Mac".
    static func macName(_ args: Args, _ k: String) throws -> String? {
        guard let v = args[k], v != .null else { return nil }
        if case .array = v { return "all" }        // some of them: `macList` says which. Only for an act that can be for all
        guard let s = v.string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { throw Failure(.usage, "\(k) must name a Mac. Nothing was done.", fix: "MacAgentHelper show macs --json lists the IDs.") }
        return s
    }
    /// An exact ID first, then the one Mac with that title or SSH name, then the one whose title contains the words.
    func resolveMac(_ name: String) async throws -> String {
        let cfg = await ctx.config.value, low = name.lowercased()
        var macs: [(id: String, titles: Set<String>, hosts: [String])] = [(hub.macID, [cfg.macTitle.lowercased()], [])] + cfg.peers.map { ($0.id, [$0.title.lowercased()], $0.hosts) }
        for m in await hub.fleet().macs { if let i = macs.firstIndex(where: { $0.id == m.id }) { macs[i].titles.insert(m.title.lowercased()) } else { macs.append((m.id, [m.title.lowercased()], [])) } }
        if macs.contains(where: { $0.id == name }) { return name }
        for near in [macs.filter { $0.titles.contains(low) || $0.hosts.contains(name) }, macs.filter { $0.titles.contains { $0.contains(low) } }] {
            if near.count == 1 { return near[0].id }
            if near.count > 1 { throw Failure(.ambiguous, "More than one Mac matches \(Say.quote(name, max: 30)). Nothing was done.", fix: "Use a Mac ID from MacAgentHelper show macs --json.") }
        }
        throw Failure(.notFound, "No Mac called \(Say.quote(name, max: 30)) is set up. Nothing was done.", fix: "MacAgentHelper show macs")
    }
    /// Another Mac, never this one.
    func peerID(_ name: String) async throws -> String {
        let id = try await resolveMac(name)
        guard id != hub.macID else { throw Failure(.notFound, "\(Say.quote(name, max: 30)) is this Mac. Nothing was done.", fix: "Name another Mac: MacAgentHelper show macs") }
        return id
    }

    // MARK: What became of a request
    func request(_ args: Args, _ who: Who) async throws -> Answer {
        guard let id = args["id"]?.string, Request.isID(id) else { throw RequestLog.badID }
        if args["check"]?.string == "owner" {
            guard let m = await hub.vouched(id) else { throw Failure(.notFound, "The owner did not ask for \(id) from this Mac.") }
            return Answer(req: "", text: "The owner asked for this.", facts: [Fact(what: "owner-request", id: id, state: .live, ageSeconds: 0, src: "helper", values: ["mark": .string(m)])])
        }
        guard let r = try await hub.requests.find(id) else { throw Failure(.notFound, "No matching request \(id) on this Mac. It may still have run: records last 24 hours.", fix: "Look on the Mac it was sent from.") }
        let what = Self.what(id, r.verb, r.at)
        func settled(_ a: Answer) -> Answer {
            var b = Self.receipt(id, r.verb, r.at, a, on: r.peer.flatMap { $0 == "all" || $0 == hub.macID ? nil : $0 })
            // Two Macs can have a request of the same name. The asking Mac's own number shows which one this is.
            if args["receipt"]?.bool == true, let n = r.sender { b.facts.append(Fact(what: "receipt", id: id, state: .live, ageSeconds: 0, src: "helper", values: ["attempt": .string(n)])) }
            return b
        }
        if let a = r.answer, a.error?.code != .unconfirmed { return settled(a) }
        if r.peer == "all", let a = r.answer, let parts = Self.parts(a), who.viaPeer == nil {
            // Only the Macs that have not confirmed are asked again. Nothing is sent a second time.
            var new = parts
            for i in new.indices where new[i].answer.outcome == .unconfirmed && new[i].id != hub.macID { if case .told(let b) = await ask(new[i].id, about: id, r.attempt, who) { new[i].answer = b; new[i].result = nil } }
            let b = Self.together(id, new)
            if b.outcome != .unconfirmed { try await hub.requests.settle(id, b); return settled(b) }
            return b
        }
        if let p = r.peer, p != "all", p != hub.macID, who.viaPeer == nil {
            switch await ask(p, about: id, r.attempt, who) {
            case .told(let a): return a
            case .noRecord: return Self.unconfirmed(id, "\(what) was sent to \(p). No matching request there. It may still have run, so check the result on that Mac.")
            case .silent(let why): return Self.unconfirmed(id, "\(what) was sent to \(p). \(why)")
            }
        }
        if Date().timeIntervalSince(r.at) > 900, r.answer == nil { return Self.unconfirmed(id, "\(what) has no result. The helper may have restarted during it.") }
        return Self.unconfirmed(id, r.answer.map { "\(what) was not confirmed. " + Text.safe($0.text, max: 400) } ?? "\(what) is still running.")
    }
    private enum Told { case told(Answer), noRecord, silent(String) }
    static func what(_ id: String, _ verb: String, _ at: Date) -> String { "Request \(id) (\(verb), \(Say.age(at)))" }
    /// A stored answer, told as what it is: what was true then. What it says about now is not known, and a hold it names may have ended.
    static func receipt(_ id: String, _ verb: String, _ at: Date, _ a: Answer, on peer: String? = nil, now: Date = Date()) -> Answer {
        guard a.error?.code != .unconfirmed, a.outcome != .unconfirmed else { return a }
        var b = a; b.req = ""; b.at = now; b.next = a.next.filter { !$0.contains("show request") }; b.text = "\(what(id, verb, at)): " + (a.error == nil ? "" : "not done. ") + a.text
        let passed = Int(max(0, now.timeIntervalSince(a.at))), then = Say.clock(a.at, now: now)
        for i in b.facts.indices { b.facts[i].state = b.facts[i].state == .unknown ? .unknown : .lastKnown; b.facts[i].ageSeconds = b.facts[i].ageSeconds.map { $0 + passed } }
        guard a.error == nil, !a.facts.isEmpty || verb == "hold" || verb == "awake-set" else { return b }
        if b.facts.isEmpty { b.facts = [Fact(what: "request", id: id, state: .lastKnown, ageSeconds: passed, src: "helper")] }
        let on = peer.map { " --on \($0)" } ?? ""
        if verb == "hold", let h = a.data?["id"]?.string, Request.isID(h) {
            b.text = "\(what(id, verb, at)): Hold \(h) was accepted at \(then). Its current state is unknown."; b.next = ["MacAgentHelper show holds \(h)\(on)"]; return b
        }
        b.text += "\nThat was the answer at \(then). What is so now is unknown."
        if let look = ["hold": "MacAgentHelper show holds", "awake-set": "MacAgentHelper awake", "vpn": "MacAgentHelper show vpn"][verb] { b.next = [look + on] }
        return b
    }
    /// Only a finished result from that Mac counts, and only of the very request this Mac sent: the ID alone could be somebody else's there.
    private func ask(_ peer: String, about id: String, _ attempt: String?, _ who: Who) async -> Told {
        do {
            let a = try await s.sync.call(peer: peer, verb: "show", args: ["topic": "request", "id": .string(id), "receipt": true], caller: who.caller, timeout: 8)
            if a.text.hasPrefix("Request \(id) ("), a.error?.code != .unconfirmed {
                guard let attempt, a.facts.contains(where: { $0.what == "receipt" && $0.id == id && $0.values["attempt"]?.string == attempt }) else { return .silent("That Mac has a request with this ID, but nothing shows that it is this one.") }
                var b = try await fromFar(a, peer, who); b.facts.removeAll { $0.what == "receipt" }; return .told(b)
            }
            return a.error?.code == .notFound ? .noRecord : .silent(Text.safe(a.error?.message ?? a.text, max: 160))
        } catch { return .silent(Text.safe((error as? Failure)?.message ?? "It did not answer.", max: 160)) }
    }

    // MARK: Several Macs, one answer
    struct Part { var id: String, title: String, answer: Answer; var result: FleetResult? = nil }
    /// Unconfirmed wins over failed, and failed over still going, so nothing that is not known is ever called done.
    static func together(_ id: String, _ parts: [Part]) -> Answer {
        func first(_ a: Answer) -> String { Text.safe(a.text.split(separator: "\n").first.map(String.init) ?? a.error?.message ?? "Done.", max: 240) }
        let lines = parts.map { p in "\(Text.safe(p.title, max: 30)): " + (p.answer.outcome == .unconfirmed ? "unconfirmed. " : p.answer.error != nil ? "not done. " : "") + first(p.answer) }
        let lost = parts.filter { $0.answer.outcome == .unconfirmed }, bad = parts.filter { $0.answer.outcome != .unconfirmed && $0.answer.error != nil }, all = lines.joined(separator: "\n")
        let data: JSONValue = .object(["macs": .array(parts.map { p in .object(["id": .string(p.id), "title": .string(p.title), "outcome": .string(p.answer.outcome.rawValue), "text": .string(first(p.answer)), "result": .string(Self.result(p).rawValue), "data": p.answer.data ?? .null, "error": p.answer.error.map { Wire.value($0) } ?? .null]) }), "again": .array(parts.filter { Self.result($0).isAway }.map { .string($0.id) })])
        var a = Answer(req: id, text: all, facts: parts.flatMap(\.answer.facts), data: data)
        if !lost.isEmpty {
            let look = "MacAgentHelper show request \(id)"        // here, never on the other Mac: only this one knows which request it sent
            a.outcome = .unconfirmed; a.next = [look]; a.error = Failure(.unconfirmed, lines.joined(separator: " "), fix: look, retry: "look_up_first")
        } else if bad.count == parts.count, let e = bad.first?.answer.error {
            a.outcome = .notDone; a.error = Failure(bad.allSatisfy { $0.answer.error?.code == e.code } ? e.code : .failed, lines.joined(separator: " "), fix: e.fix, retry: e.retry)
        } else { a.outcome = parts.allSatisfy { $0.answer.error == nil && $0.answer.outcome == .complete } ? .complete : .partial }
        return a
    }
    static func parts(_ a: Answer) -> [Part]? {
        guard case .array(let l)? = a.data?["macs"] else { return nil }
        return l.compactMap { v in
            guard let id = v["id"]?.string, let o = v["outcome"]?.string.flatMap(Outcome.init) else { return nil }
            let e = v["error"].flatMap { $0 == .null ? nil : try? Wire.decode(Failure.self, from: $0) }
            return Part(id: id, title: v["title"]?.string ?? id, answer: Answer(req: a.req, outcome: o, text: v["text"]?.string ?? "", data: v["data"] == .null ? nil : v["data"], error: e), result: v["result"]?.string.flatMap(FleetResult.init))
        }
    }
}
