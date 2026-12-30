import Foundation
import HelperCore
import Testing
@testable import agentbar

/// The command is called MacAgentHelper. `agentbar`, its first name, goes on working, and no text shows it any more.
struct CommandNamesTests {
    private final class Here {}
    private static let tool = Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appending(path: "agentbar")
    private func out(_ tool: URL, _ args: [String], input: String? = nil) throws -> (text: String, code: Int32) {
        let p = Process(), out = Pipe(), given = Pipe(); p.executableURL = tool; p.arguments = args; p.standardOutput = out; p.standardError = out; p.standardInput = given
        p.environment = ["HOME": NSTemporaryDirectory(), "AGENTHELPER_HOME": NSTemporaryDirectory() + "MacAgentHelper-test-\(UUID().uuidString)", "PATH": "/usr/bin:/bin"]
        try p.run(); try given.fileHandleForWriting.write(contentsOf: Data((input ?? "").utf8)); try given.fileHandleForWriting.close()
        let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return (String(decoding: d, as: UTF8.self), p.terminationStatus)
    }
    private func links(_ body: ([URL]) throws -> Void) throws {
        let fm = FileManager.default, folder = fm.temporaryDirectory.appending(path: UUID().uuidString); defer { try? fm.removeItem(at: folder) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try body(try CommandName.all.map { let u = folder.appending(path: $0); try fm.createSymbolicLink(at: u, withDestinationURL: Self.tool); return u })
    }

    @Test func bothNamesRunTheSameProgram() throws {
        try links { both in
            for words in [["--help"], ["--help", "all"], ["--version"], ["show", "--help"], ["shwo"], ["--owner", "--help"], ["show"]] {
                let a = try out(both[0], words), b = try out(both[1], words); #expect(a.text == b.text && a.code == b.code && !a.text.isEmpty, "\(words)")
            }
        }
    }
    /// `agentbar/1` is the name of the format, which stays.
    @Test func noHelpShowsTheEarlierName() throws {
        let verbs = Set(verbHelp.keys).union(Set(try out(Self.tool, ["--help", "all"]).text.split(separator: "\n").flatMap { $0.split(separator: "    ") }.compactMap { $0.split(separator: " ").first.map(String.init) }).filter { $0.allSatisfy { $0.isLowercase || $0 == "-" } })
        #expect(verbs.count > 30)
        for words in [["--help"], ["--help", "all"], ["--owner", "--help"], ["setup", "guide"], ["guide"], ["shwo"], ["show", "drvies"]] + verbs.sorted().map({ [$0, "--help"] }) {
            let t = try out(Self.tool, words).text.replacingOccurrences(of: #"agentbar(-export|-install)?/1"#, with: "", options: .regularExpression)
            #expect(!t.contains("agentbar"), "\(words): \(t)")
        }
    }
    /// A Mac that has not been updated knows only the earlier name, and adds --on to nothing else.
    @Test func aMacFromBeforeHearsTheNameItKnows() {
        let a = Answer(req: "r", text: "Later. MacAgentHelper show sync says how far it is.", data: .object(["undo": .string("MacAgentHelper setup undo s_1"), "rows": .array([.object(["next": .string("MacAgentHelper setup power")])]), "title": .string("MacAgentHelper x")]),
                       next: ["MacAgentHelper show sync"], error: Failure(.notMet, "No. MacAgentHelper vpn on first.", fix: "MacAgentHelper vpn on"))
        let old = CalledAs.heard(a, by: "pro", verb: "setup-set", asEarlier: true)
        #expect(old.text == "Later. agentbar show sync says how far it is." && old.next == ["agentbar show sync"] && old.error?.fix == "agentbar vpn on" && old.error?.message == "No. agentbar vpn on first.")
        #expect(old.data?["undo"]?.string == "agentbar setup undo s_1" && old.data?["rows"] == .array([.object(["next": .string("agentbar setup power")])]) && old.data?["title"]?.string == "MacAgentHelper x")
        // What a chat or a figure says is passed on as it is. So is everything for a person or an agent here, and for a Mac that asked by the present name.
        #expect(CalledAs.heard(a, by: "pro", verb: "find", asEarlier: true).data == a.data)
        for (peer, earlier) in [(nil, true), ("pro", false), (nil, false)] as [(String?, Bool)] { let b = CalledAs.heard(a, by: peer, verb: "setup-set", asEarlier: earlier); #expect(b.text == a.text && b.next == a.next && b.data == a.data) }
        #expect(CalledAs.isEarlier("/Users/a/.local/bin/agentbar") && CalledAs.isEarlier("agentbar") && !CalledAs.isEarlier("/Users/a/.local/bin/MacAgentHelper"))
    }
}
