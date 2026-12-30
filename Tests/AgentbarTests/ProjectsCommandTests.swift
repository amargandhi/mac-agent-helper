@testable import agentbar
import Foundation
import HelperCore
import Testing

@Suite struct ProjectsCommandTests {
    private func ask(_ w: String..., input: String = "") throws -> Request { try Command.parse(w, environment: [:]) { Data(input.utf8) }.request }

    @Test func aProjectIsAskedForAndChanged() throws {
        #expect(try ask("projects").verb == "projects" && ask("projects", "--range", "90d", "--mac", "air").args == ["what": "list", "range": "90d", "mac": "air"])
        #expect(try ask("projects", "unsorted", "--limit", "20", "--after", "12_3").args == ["what": "unsorted", "limit": 20, "after": "12_3"])
        let m = try ask("projects", "make", "Green", "Garden", "--folders", "Park,Lake", "--colour", "blue", "--why", "one repository"); #expect(m.verb == "organise" && m.args == ["action": "make", "name": "Green Garden", "folders": .array(["Park", "Lake"]), "colour": "blue", "why": "one repository"])
        #expect(try ask("projects", "put", "-", "--into", "Garden", input: "chat-aaaa\nchat-bbbb, chat-cccc\n").args["chats"] == .array(["chat-aaaa", "chat-bbbb", "chat-cccc"]))
        #expect(try ask("projects", "put", "chat-aaaa", "--out").args == ["action": "put", "chats": .array(["chat-aaaa"]), "into": ""])
        let dry = try ask("projects", "rule", "title", "green roof", "--into", "Garden", "--dry-run"); #expect(dry.verb == "projects" && dry.args["what"] == "preview" && dry.args["action"] == "rule" && dry.args["text"] == "green roof")
        #expect(try ask("projects", "join", "A", "B", "--into", "C").args["projects"] == .array(["A", "B"])); #expect(try ask("projects", "restore", "A").args == ["action": "archive", "project": "A", "archived": false] && ask("projects", "undo").args["id"] == nil)
        for bad in [["projects", "put", "chat-aaaa"], ["projects", "put", "chat-aaaa", "--into", "A", "--out"], ["projects", "make"], ["projects", "join", "--into", "A"], ["projects", "rule", "moon", "x", "--into", "A"], ["projects", "fly"], ["projects", "undo", ""], ["projects", "make", "x", "--why", "sk-ant-api03-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"]] { #expect(throws: Failure.self, "\(bad)") { try Command.parse(bad, environment: [:]) } }
    }
    @Test func aNameIsGivenToAnything() throws {
        #expect(try ask("name", "account", "a@x.com", "Studio").args == ["action": "name", "kind": "account", "id": "a@x.com", "name": "Studio"]); #expect(try ask("name", "drive", "Shuttle", "--first").args["name"] == "")
        #expect(throws: Failure.self) { try ask("name", "planet", "x", "y") }; #expect(throws: Failure.self) { try ask("name", "mac", "x") }
        #expect(AccessTable.need("organise", ["action": "put"]) == .agent(.tasks) && AccessTable.need("organise", ["action": "name", "kind": "drive"]) == .agent(.today) && AccessTable.need("organise", ["action": "name", "kind": "account"]) == .agent(.manage) && AccessTable.need("organise", ["action": "name", "kind": "project"]) == .agent(.tasks))
    }
    /// The page that says which command does what in the app names only commands that are understood.
    @Test func theCommandsOfTheListOfFunctionsAreUnderstood() throws {
        for w in ["projects chats Garden", "usage --by project", "show limits", "limits --periods", "show capacity", "setup set accounts.check_every_min=20", "setup set accounts.terminal=auto", "catalogue show", "catalogue undo", "catalogue auto on", "changes", "setup scan", "switch", "show fleet", "show macs", "show apps", "fit --disk 10GB",
                  "peer-remove air", "sync", "setup set macs.share_chats=on", "setup set drives.keep_free_gb=20", "speed test internet", "find roof", "backup --all", "backup --pause", "setup set history.on=on", "storage plan claude --to original",
                  "hold --for 1h --reason build", "release h_1", "setup set awake.display=on", "vpn on", "setup set vpn.apps=codex", "setup set menubar.size=compact", "show needs", "clear-need n_1", "snooze-need n_1 30", "review", "reviews", "setup undo", "setup set notify.on=on --ask", "projects log"] {
            #expect(throws: Never.self, "\(w)") { try Command.parse(w.components(separatedBy: " "), environment: [:]) { Data() } }
        }
    }
}
