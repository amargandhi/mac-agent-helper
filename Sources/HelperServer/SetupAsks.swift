import Foundation
import HelperCore

/// One yes from a person for the exact choices of an agent whose level is too low. The level stays as it is.
extension Router {
    static let stale = Failure(.notMet, "Settings changed elsewhere. Nothing was changed.", fix: "Look at the choices again: MacAgentHelper setup status", retry: "safe")
    static func now(_ f: SetupChange.Part, _ p: SetupPicture) -> JSONValue? { SetupFields.byID[f.field].flatMap { part(p.value($0), of: $0, like: f.after) } }
    static func mayAsk(_ s: SetupSpec, _ p: SetupPicture, _ v: JSONValue) throws {
        guard s.id != "access.level" else { throw Failure(.ownerOnly, "What agents may do cannot be asked for. Nothing was sent.", fix: "Ask for the choices themselves: MacAgentHelper setup set FIELD=VALUE … --ask") }
        try onlyAPerson(s, p, v)
    }

    /// Changes them now if this caller may. Otherwise they wait for one yes.
    func ask(_ args: Args, _ who: Who) async throws -> Answer {
        guard case .object(let v)? = args["values"], !v.isEmpty else { throw Failure(.usage, "Name at least one field and its value. Nothing was sent.", fix: "MacAgentHelper setup --help") }
        let dry = try args.flag("dry_run") ?? false, each = try args.flag("each") ?? false, seen = try args.text("if_revision", max: 20), said = try args.text("owner_said")
        if let a = try? await changeSetup(v, who, said: said, dry: true, seen: seen) { return dry ? a : each ? try await setupEach(v, who, said: said, seen: seen) : try await changeSetup(v, who, said: said, dry: false, seen: seen) }
        let r = try await changing(v, who, said: nil, dry: true, seen: seen, asking: true)
        // A person is asked only about what would be different.
        let fields = r.parts.filter { $0.before != $0.after }, same = r.same + r.parts.filter { $0.before == $0.after }
        guard !fields.isEmpty else { return Answer(req: "", text: "Nothing was different, so nobody was asked.") }
        if dry { var a = r.answer; a.text += "\nWithout --dry-run the owner is asked."; return a }
        // From the app on another Mac: a person chose it there. No agent is at work on this set-up, so none is shown.
        let from = who.agent == "owner" ? who.viaPeer : nil, a = SetupRequest(by: who.author, run: who.run, fields: fields, same: same, each: each, from: from)
        try await hub.setupStore.save(a, who: who.key); if from == nil { await hub.desk.note(agent: who.author, run: who.run) }; await refreshSetup()
        await hub.log("setting", "\(Say.tool(who.author)) asks the owner for \(Say.n(a.fields.count, "choice")): \(a.fields.map(\.field).joined(separator: ", ")).")
        return Answer(req: "", outcome: .partial, text: "Waiting for the owner. Nothing was changed yet.\n" + Self.lines(a), data: Wire.value(a), next: ["MacAgentHelper setup status"])
    }

    /// The person's yes. It makes these changes as the owner would, and only if everything is still as it was shown.
    func approve(_ id: String, _ who: Who) async throws -> Answer {
        let store = hub.setupStore
        guard who.owner else { throw Failure(.ownerOnly, "Only the owner can say yes. Nothing was changed.", fix: "Ask the owner to look in Mac Agent Helper.") }
        guard let (a, whose) = try await store.asked(id) else { throw Failure(.notFound, "There is no request with that ID. Nothing was changed.") }
        guard try await store.turn(id, from: .waiting, to: .saving) else { throw Failure(.notMet, "\(Self.ended(a.state)) Nothing was changed.", fix: "MacAgentHelper setup status") }
        let old = try await setupPicture(), fresh = a.fields.map { SetupChange.Part($0.field, before: Self.now($0, old), after: $0.after) }
        // What was so already counts too: copies are not switched on for a folder that was chosen since.
        let same = a.same ?? [], moved = same.map { SetupChange.Part($0.field, before: Self.now($0, old), after: $0.after) }.filter { $0.before != $0.after }
        if fresh != a.fields || !moved.isEmpty {
            // Some of it was changed meanwhile. What is left is shown again, under a new ID.
            let rest = fresh.filter { $0.before != $0.after } + moved
            guard !rest.isEmpty else { _ = try await store.turn(id, from: .saving, to: .approved); await refreshSetup(); return Answer(req: "", text: "All of this was chosen already. Nothing was changed.") }
            try await store.save(a.again(rest, same: same.filter { p in !moved.contains { $0.field == p.field } } + fresh.filter { $0.before == $0.after }), who: whose, replacing: id); await refreshSetup(); throw Self.stale
        }
        if a.from == nil { await hub.desk.note(agent: a.by, run: a.run) }       // what comes of it is on that agent's list
        let values = Dictionary(uniqueKeysWithValues: a.fields.map { ($0.field, $0.after ?? .null) }); var out: Answer
        do { out = a.each ? try await setupEach(values, who, said: nil, again: true, asked: a) : try await changeSetup(values, who, said: nil, dry: false, again: true, asked: a) }
        catch { _ = try await store.turn(id, from: .saving, to: .waiting); await refreshSetup(); throw error }
        guard out.error == nil else { _ = try await store.turn(id, from: .saving, to: .waiting); await refreshSetup(); return out }
        let changes = [out.data?["id"]?.string].compactMap { $0 } + Self.macs(out.data?["changes"]).compactMap(\.string)
        let stopped = !Self.macs(out.data?["skipped"]).isEmpty; _ = try await store.turn(id, from: .saving, to: stopped ? .stopped : .approved, changes: changes)
        let failed = Self.macs(out.data?["failed"]).compactMap { $0["field"]?.string } + Self.macs(out.data?["skipped"]).compactMap(\.string)
        if a.from == nil { await hub.desk.note(agent: a.by, run: a.run, done: a.fields.map(\.field).filter { !failed.contains($0) }) }
        // That was this Mac's part of a set-up made on another one. The yes ends it, so nobody goes through the same questions here again.
        else if failed.isEmpty, !stopped, try await !setupPicture().config.setupDone { _ = try await changeSetup(["setup.done": true], who, said: nil, dry: false) }
        await refreshSetup()
        out.text += "\nAgent access stays the same."; return out
    }
    /// The owner says no, or the agent takes it back.
    func decline(_ id: String?, _ who: Who) async throws -> Answer {
        guard let (a, whose) = try await hub.setupStore.asked(id), who.owner || whose == who.key else { throw Failure(.notFound, "No such request is waiting. Nothing was changed.") }
        guard try await hub.setupStore.turn(a.id, from: .waiting, to: who.owner ? .declined : .withdrawn) else { throw Failure(.notMet, "\(Self.ended(a.state)) Nothing was changed.") }
        await hub.log("setting", "\(who.owner ? "The owner said no to" : "\(Say.tool(who.author)) took back") \(Say.n(a.fields.count, "choice"))\(who.owner ? " from \(Say.tool(a.by))" : "").")
        await refreshSetup(); return Answer(req: "", text: "\(who.owner ? "Declined" : "Taken back"). Nothing was changed.")
    }

    static func ended(_ s: SetupRequest.State) -> String {
        switch s {
        case .waiting: "These choices wait for the owner."
        case .saving: "These choices are being saved."
        case .approved: "The owner said yes to these choices."
        case .declined: "The owner said no to these choices."
        case .withdrawn: "The agent took this request back."
        case .stopped: "The owner stopped this set-up."
        case .expired: "Nobody answered in time."
        case .replaced: "Newer choices took the place of these."
        }
    }
    private static func lines(_ a: SetupRequest) -> String { a.fields.map { "  " + line($0, was: ", now ") }.joined(separator: "\n") }
    static func words(_ a: SetupRequest) -> String {
        "\(a.isOpen ? "Request \(a.id) from \(Say.tool(a.by)) waits for the owner until \(Say.clock(a.until))." : "Last request, \(a.id) from \(Say.tool(a.by)): \(ended(a.state))\(a.changes.isEmpty ? "" : " Change \(a.changes.joined(separator: ", ")).")")\n" + lines(a)
    }
}
