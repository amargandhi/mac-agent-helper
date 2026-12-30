import Foundation
import Testing
@testable import HelperCore

struct ToolDifferencesTests {
    private func mac(_ id: String, _ tools: [ToolVersion]?, _ state: Freshness = .live) -> MacSnapshot { var m = MacSnapshot(id: id, title: id.capitalized, state: state); m.tools = tools; return m }
    private func app(_ v: String, _ build: String? = nil, id: String = "com.t3tools.t3code") -> ToolVersion { .init(id: id, title: "x", version: v, build: build, kind: .app) }
    private func xcode(_ v: String, _ build: String, _ selected: Bool, id: String = AgentTools.xcode) -> ToolVersion { .init(id: id, title: "Xcode", version: v, build: build, kind: .developer, selected: selected) }

    @Test func onlyWhatAMacSaidIsCompared() throws {
        // One Mac is away with an old version, one runs an older app. Neither is a difference, and neither is missing.
        let d = try #require(ToolDifferences.compare([mac("pro", [app("0.1.18")]), mac("mini", [app("0.1.18")]), mac("air", [app("0.1.2")], .lastKnown), mac("old", nil)]).first)
        #expect(d.result == .same && d.version == "0.1.18" && d.title == "T3 Code" && d.macs.map(\.state) == [.installed, .installed, .unknown, .unknown] && d.missing.isEmpty)
        #expect(d.macs[2].versions.map(\.version) == ["0.1.2"] && d.words(d.macs[2]) == "not known")
        #expect(ToolDifferences.compare([mac("pro", [app("1")]), mac("air", nil)])[0].result == .one)
        #expect(ToolDifferences.compare([mac("pro", nil), mac("air", [app("1")], .lastKnown)])[0].result == .unknown)
        #expect(ToolDifferences.compare([mac("pro", nil)]).isEmpty)
    }
    @Test func differentMissingAndUnreadAreThreeThings() throws {
        let all = ToolDifferences.compare([mac("pro", [app("1"), app("2", id: "ai.capy.desktop"), app("", id: "dev.zed.Zed"), app("5", id: "sh.paseo.desktop")]), mac("mini", [app("2"), app("3", id: "dev.zed.Zed"), app("5", id: "sh.paseo.desktop")])])
        #expect(all.map(\.id) == ["com.t3tools.t3code", "ai.capy.desktop", "sh.paseo.desktop", "dev.zed.Zed"] && all.map(\.result) == [.differs, .some, .same, .one])
        #expect(all[1].missing.map(\.mac) == ["mini"] && all[1].words(all[1].macs[1]) == "not installed" && all[1].version == "2" && all[0].version == nil); #expect(all[3].words(all[3].macs[0]) == "version not known")
    }
    @Test func theSelectedXcodeIsTheOneInUse() throws {
        let two = [xcode("27.3", "27C47", true), xcode("27.2", "27B52", false, id: AgentTools.xcode + "#27.2-27B52")]
        let d = try #require(ToolDifferences.compare([mac("air", two), mac("pro", [xcode("27.3", "27C47", true)])]).first); #expect(d.result == .same && d.version == "27.3 (27C47)" && d.macs[0].others.map(\.version) == ["27.2"])
        let e = try #require(ToolDifferences.compare([mac("air", two), mac("mini", [xcode("27.3", "27C40", true)])]).first); #expect(e.result == .differs && e.words(e.macs[1]) == "27.3 (27C40)")
        // Every simulator system counts, whichever order they came in.
        func sims(_ v: [String]) -> [ToolVersion] { v.enumerated().map { .init(id: AgentTools.simulator + ($0 == 0 ? "" : "#\($1)"), title: "", version: $1, kind: .developer) } }
        let s = ToolDifferences.compare([mac("a", sims(["27.1", "27.2"])), mac("b", sims(["27.2", "27.1"]))]); #expect(s.count == 1 && s[0].result == .same && s[0].version == "27.1 and 27.2")
    }
    @Test func aBuildCountsOnlyWhenEveryCopyHasOne() throws {
        let d = ToolDifferences.compare([mac("a", [app("1.2", "7")]), mac("b", [app("1.2", "8")])])[0]; #expect(d.result == .differs && d.words(d.macs[0]) == "1.2 (7)" && d.words(d.macs[1]) == "1.2 (8)")
        #expect(ToolDifferences.compare([mac("a", [app("1.2", "7")]), mac("b", [app("1.2")])])[0].result == .same)
    }
    @Test func anOlderListStillReads() throws {
        let t = try Wire.decoder().decode(ToolVersion.self, from: Data(#"{"id":"node","title":"Node","version":"24.1.0","kind":"command"}"#.utf8)); #expect(t.ssh == nil && t.product == "node")
        #expect(try Wire.decoder().decode(ToolOnMac.State.self, from: Data(#""later""#.utf8)) == .unknown)
    }
    @Test func aVersionIsToldByWhereTheProgramIs() throws {
        #expect(ToolPath.version(of: "/x/.local/share/claude/versions/2.1.358", command: "claude") == "2.1.358")
        #expect(ToolPath.version(of: "/x/claude/versions/bundles/2.1.358@2e91.35/claude.app/Contents/MacOS/claude", command: "claude") == "2.1.358")
        #expect(ToolPath.version(of: "/opt/homebrew/Cellar/node/26.13.1_4/bin/node", command: "node") == "26.13.1" && ToolPath.version(of: "/opt/homebrew/Cellar/tmux/3.5a/bin/tmux", command: "tmux") == "3.5a")
        #expect(ToolPath.version(of: "/x/.local/node-v24.22.2-darwin-arm64/bin/node", command: "node") == "24.22.2" && ToolPath.version(of: "/x/.nvm/versions/node/v24.1.0/bin/node", command: "node") == "24.1.0")
        #expect(ToolPath.version(of: "/nowhere/python-3.12.1/bin/node", command: "node") == nil && ToolPath.version(of: "/nowhere/bin/gh", command: "gh") == nil)
        // A package file further up belongs to something else unless it carries the tool's name.
        let base = "/private/tmp/tp-" + UUID().uuidString.prefix(8); defer { try? FileManager.default.removeItem(atPath: base) }; try FileManager.default.createDirectory(atPath: base + "/codex/bin", withIntermediateDirectories: true)
        try Data(#"{"name":"my-site","version":"9.9.9"}"#.utf8).write(to: URL(fileURLWithPath: base + "/package.json")); #expect(ToolPath.version(of: base + "/codex/bin/codex.js", command: "codex") == nil)
        try Data(#"{"name":"@openai/codex","version":"0.180.0"}"#.utf8).write(to: URL(fileURLWithPath: base + "/codex/package.json")); #expect(ToolPath.version(of: base + "/codex/bin/codex.js", command: "codex") == "0.180.0")
        try Data(#"{"name":"@openai/codex","version":"contact@example.invalid"}"#.utf8).write(to: URL(fileURLWithPath: base + "/codex/package.json")); #expect(ToolPath.version(of: base + "/codex/bin/codex.js", command: "codex") == nil)
    }
    @Test func aShellStartedAsSSHDoesSaysWhatItFinds() throws {
        let home = "/private/tmp/sf-" + UUID().uuidString.prefix(8); defer { try? FileManager.default.removeItem(atPath: home) }; try FileManager.default.createDirectory(atPath: home + "/.local/bin", withIntermediateDirectories: true)
        let c = home + "/.local/bin/claude"; try Data("#!/bin/sh\ntouch \(home)/started\n".utf8).write(to: URL(fileURLWithPath: c)); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: c)
        func look(_ w: SSHFinds.Way) -> [String: String]? { SSHFinds.look(w, shell: "/bin/zsh", home: home, limit: 20, commands: ["claude", "sh"]) }
        #expect(look(.plain) == ["sh": "/bin/sh"])
        try Data("echo hello\nexport PATH=$HOME/.local/bin:$PATH\n".utf8).write(to: URL(fileURLWithPath: home + "/.zprofile")); #expect(look(.plain) == ["sh": "/bin/sh"] && look(.login) == ["claude": c, "sh": "/bin/sh"] && look(.sh) == ["sh": "/bin/sh"])
        try Data("export PATH=$HOME/.local/bin:$PATH\n".utf8).write(to: URL(fileURLWithPath: home + "/.zshenv")); #expect(look(.plain)?["claude"] == c)
        #expect(!FileManager.default.fileExists(atPath: home + "/started"))      // found, never started
        // A shell that hangs or stops early says nothing about what is there.
        try Data("exit 3\n".utf8).write(to: URL(fileURLWithPath: home + "/.zshenv")); #expect(look(.plain) == nil); #expect(SSHFinds.read("@claude@\n/x/claude\n") == nil)
        #expect(SSHFinds.shell().hasPrefix("/"))
    }
}
