import Foundation
import HelperCore

let setupHelp = """
MacAgentHelper setup guide    start here if this app is new to you: what it does, what to look up, what to ask the owner, how each choice is undone
MacAgentHelper setup    what is chosen, what is not, what needs the owner, and the next step. --json for everything
MacAgentHelper setup FIELD|GROUP    values for this Mac: \(SetupFields.groups.map(\.id).joined(separator: ", "))
MacAgentHelper setup set FIELD=VALUE … [--dry-run] [--each] [--ask]    all are checked first, then all are changed or none. --dry-run changes nothing and keeps none of the owner's words. --each saves groups separately
MacAgentHelper setup set … --ask    if this level is too low, the owner is asked once for exactly these choices. The level stays the same. See the answer with MacAgentHelper setup status
MacAgentHelper setup withdraw    takes that back
MacAgentHelper setup apply FILE|- [--dry-run] [--each] [--ask]    the same from JSON: {"history.place": "ssd", "drives.names": {"ID": "Name"}}
MacAgentHelper setup set … --if-revision REVISION    nothing is changed if somebody has made a change since that setup --json
MacAgentHelper setup retry    tries again only the groups that failed
MacAgentHelper setup undo [CHANGE]    history    status (also which question is on the screen)    step "WHAT YOU ARE DOING"    done
MacAgentHelper access [read|tasks|manage]    what agents may do here. An agent can only lower it
MacAgentHelper activity    undo [CHANGE]    short for setup history and setup undo
Lists take commas. Use none to clear. Other Macs and the place for history also need --owner-said "THEIR WORDS".
Add --on MAC for another Mac. MacAgentHelper setup scan is for a new model: MacAgentHelper changes --help
"""

extension Options {
    static let setupVerbs: Set = ["setup", "access", "activity", "undo"]

    /// Turns the short forms into `setup` or `setup-set`. Nil: `setup scan`, which belongs to New model.
    mutating func setupCommand(_ verb: String, _ input: () throws -> Data) throws -> (verb: String, args: Arguments)? {
        var word = verb == "setup" ? pop() : verb == "activity" ? "history" : verb
        if verb == "access" {
            guard let to = pop(), to != "show" else { return ("setup", ["field": "access.level"]) }
            return ("setup-set", ["action": "set", "values": .object(["access.level": .string(to)])])
        }
        if word == nil { return ("setup", [:]) }
        defer { word = nil }
        switch word! {
        case "scan": return nil
        case "status": return ("setup", ["status": true])
        case "set", "apply":
            let values = word == "set" ? try pairs() : try file(input)
            var a: Arguments = ["action": try flag("ask") ? "ask" : "set", "values": .object(values), "timeout_s": .number(values.keys.contains { $0.hasPrefix("macs.others") } ? 120 : 30)]
            if try flag("dry-run") { a["dry_run"] = true }; if try flag("each") { a["each"] = true }
            a["if_revision"] = take("if-revision").map(JSONValue.string)
            a["owner_said"] = take("owner-said").map(JSONValue.string)
            return ("setup-set", a)
        case "undo":
            var a: Arguments = ["action": "undo", "timeout_s": 30]; a["id"] = try changeID().map(JSONValue.string); return ("setup-set", a)
        case "withdraw", "decline": var a: Arguments = ["action": "decline"]; a["id"] = pop().map(JSONValue.string); return ("setup-set", a)
        case "approve": return ("setup-set", ["action": "approve", "id": .string(try required("id", positional: true)), "timeout_s": 120])
        case "retry":
            var a: Arguments = ["action": "retry", "timeout_s": 120]; a["owner_said"] = take("owner-said").map(JSONValue.string); return ("setup-set", a)
        case "history", "done", "stop": return ("setup-set", ["action": .string(word!)])
        case "step": return ("setup-set", ["action": "step", "text": .string(try required("text", positional: true))])
        case let w:
            guard SetupFields.resolve(w) != nil || SetupFields.groups.contains(where: { $0.id == w }) else {
                throw usage("There is no set-up field or command called \"\(Text.safe(w, max: 40))\".", "Did you mean MacAgentHelper setup \(nearest(w, in: SetupFields.all.map(\.id) + SetupFields.groups.map(\.id) + ["guide", "set", "apply", "undo", "history", "status", "retry", "withdraw", "done", "scan"]))?")
            }
            return ("setup", ["field": .string(SetupFields.resolve(w)?.spec.id ?? w)])
        }
    }
    private mutating func pairs() throws -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        while let w = pop() {
            guard let i = w.firstIndex(of: "="), i != w.startIndex else { throw usage("Expected FIELD=VALUE, not \"\(Text.safe(w, max: 40))\". Nothing was changed.", "MacAgentHelper setup --help") }
            let k = String(w[..<i]); guard out[k] == nil else { throw usage("\"\(Text.safe(k, max: 40))\" is there twice. Nothing was changed.") }
            let v = String(w[w.index(after: i)...]); out[k] = k == "history.wifi" && v.isEmpty ? .null : .string(v)       // any name counts there, so only an empty one clears it
        }
        guard !out.isEmpty else { throw usage("Name at least one field and its value.", "MacAgentHelper setup") }
        return out
    }
    private mutating func file(_ input: () throws -> Data) throws -> [String: JSONValue] {
        let from = try required("file", positional: true), data: Data
        if from == "-" { data = try input() } else {
            guard let d = try? Data(contentsOf: URL(fileURLWithPath: (from as NSString).expandingTildeInPath)) else { throw usage("That file could not be read. Nothing was changed.") }; data = d
        }
        guard data.count <= 256_000, case .object(let o)? = try? Wire.decoder().decode(JSONValue.self, from: data), !o.isEmpty else { throw usage("Expected one JSON object of fields and values. Nothing was changed.", "MacAgentHelper setup --help") }
        return o
    }
}
