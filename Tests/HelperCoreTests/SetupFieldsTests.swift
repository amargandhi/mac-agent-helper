import Foundation
import Testing
@testable import HelperCore

@Suite struct SetupFieldsTests {
    @Test func theListIsSound() throws {
        #expect(Set(SetupFields.all.map(\.id)).count == SetupFields.all.count)
        for s in SetupFields.all {
            #expect(SetupFields.groups.contains { $0.id == s.group }, "\(s.id)"); #expect(s.inUse || s.note != nil, "\(s.id)")
            #expect((s.fallback != nil || s.canBeNone || [.choices, .choice, .text].contains(s.kind)), "\(s.id)")
            // A default is a value that could be chosen.
            if let f = s.fallback, s.kind != .map, s.kind != .macs { #expect(try SetupFields.tidy(f, for: s, found: s.choices ?? []) == f, "\(s.id)") }
        }
    }
    @Test func wordsFromACommandLine() throws {
        func tidy(_ id: String, _ v: JSONValue, _ found: [SetupChoice]? = nil) throws -> JSONValue? { let s = SetupFields.byID[id]!; return try SetupFields.tidy(v, for: s, found: found ?? s.choices ?? []) }
        #expect(try tidy("notify.on", "off") == false); #expect(try tidy("history.every_h", "12") == 12); #expect(try tidy("drives.keep_free_gb", "50GB") == 50); #expect(try tidy("history.max_gb", "none") == nil)
        #expect(try tidy("vpn.vendors", "OpenAI, anthropic") == .array(["openai", "anthropic"])); #expect(try tidy("history.data_codex", "same") == "same"); #expect(try tidy("history.from", "02:30") == "02:30")
        let two = [SetupChoice("a", "Work"), SetupChoice("b", "Work")]
        #expect(throws: Failure.self) { try tidy("drives.watch", "Work", two) }
        for (id, bad): (String, JSONValue) in [("notify.on", "maybe"), ("history.every_h", 1.5), ("history.every_h", 900), ("history.from", "25:00"), ("vpn.vendors", "openai,openai"), ("vpn.kind", "none,ssh"), ("history.place", "ssd"), ("macs.name", "a\nb")] { #expect(throws: Failure.self, "\(id)") { try tidy(id, bad) } }
    }
    @Test func eachVerbHasOneLevel() {
        #expect(AccessTable.need("vpn") == .agent(.read) && AccessTable.need("vpn", ["action": "on"]) == .agent(.today) && AccessTable.need("vpn", ["action": "configure", "block_if_down": "false"]) == .person && AccessTable.need("vpn", ["action": "configure", "block_if_down": true]) == .person)
        #expect(AccessTable.need("vpn", ["action": "choose"]) == .agent(.tasks)); for a in ["allow", "restore", " allow ", "restore\n"] { #expect(AccessTable.need("vpn", ["action": .string(a)]) == .person, "\(a)") }
        #expect(AccessTable.need("sync") == .agent(.tasks) && AccessTable.need("sync", ["force": true]) == .agent(.today)); #expect(AccessTable.need("set", ["libraryRootID": "x"]) == .words(.today))
        #expect(AccessTable.need("anything else") == nil); #expect(AgentAccess.allCases == [.read, .tasks, .today, .manage])
    }
}
