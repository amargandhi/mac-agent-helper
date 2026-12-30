import Foundation
import HelperCore
import Testing
@testable import AppUI

/// A made-up settings file that shows whether anybody has read it: macOS then moves on the time it was last read.
private struct Watched {
    let url: URL, old = 978_307_200
    init(_ u: URL) throws { url = u; try Data("{\"env\": {\"SAMPLE\": \"made up\"}}".utf8).write(to: u); close() }
    func close() { var t = [timeval(tv_sec: old, tv_usec: 0), timeval(tv_sec: old + 1000, tv_usec: 0)]; utimes(url.path(percentEncoded: false), &t) }
    var wasRead: Bool { var s = stat(); return stat(url.path(percentEncoded: false), &s) != 0 || s.st_atimespec.tv_sec != old }
}

extension SettingsTests {
    /// Claude's settings hold keys and servers beside its hooks. Looking, adding, taking out, a link and an "@path" line all leave them closed.
    @Test func nothingOpensClaudesSettings() throws {
        let f = FileManager.default, root = f.temporaryDirectory.appending(path: "ah-" + UUID().uuidString).resolvingSymlinksInPath(); defer { try? f.removeItem(at: root) }
        setenv("AGENTHELPER_HOME", root.appending(path: "data").path, 1)
        let home = root.appending(path: "home"), claude = home.appending(path: ".claude"), s = AgentSetup(home: home, source: fixtures, codexHome: home.appending(path: ".codex"))
        for d in [claude, home.appending(path: ".codex")] { try f.createDirectory(at: d, withIntermediateDirectories: true) }
        let watched = try Watched(claude.appending(path: "settings.json")), linked = claude.appending(path: "notes.md"); #expect(!watched.wasRead)
        let words = try String(contentsOf: watched.url, encoding: .utf8); #expect(watched.wasRead); watched.close()          // it does show
        try f.createSymbolicLink(at: linked, withDestinationURL: watched.url); try Data("@settings.json\n@notes.md\nHello.\n".utf8).write(to: claude.appending(path: "CLAUDE.md"))
        let first = try s.pieces(); #expect(!first.contains { $0.kind == .startHook && $0.tools.contains(.claude) } && first.contains { $0.kind == .startHook })
        for p in first { try s.install(p) }; for p in try s.pieces() { #expect(p.state == .installed); try s.remove(p) }
        // The whole rules file may itself be a link to it.
        try f.removeItem(at: claude.appending(path: "CLAUDE.md")); try f.createSymbolicLink(at: claude.appending(path: "CLAUDE.md"), withDestinationURL: watched.url)
        for p in try s.pieces() where p.kind == .rulesLine && p.tools == [.claude] { #expect(throws: AgentFileFault.self) { try s.install(p) } }
        #expect(!watched.wasRead); #expect(try String(contentsOf: watched.url, encoding: .utf8) == words)
        #expect(f.isExecutableFile(atPath: home.appending(path: AgentSetup.hookScript).path))                  // Claude may still use it
        #expect(try f.contentsOfDirectory(atPath: root.appending(path: "data/replaced").path).allSatisfy { !$0.contains("settings") })
    }
}
