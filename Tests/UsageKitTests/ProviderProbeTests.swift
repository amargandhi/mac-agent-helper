import Foundation
import HelperCore
import Testing
@testable import UsageKit

struct ProviderProbeTests {
    @Test func everyProviderHasOneFactory() {
        let providers = ProviderProbes.all.map(\.provider)
        #expect(providers.count == Provider.allCases.count)
        #expect(Set(providers) == Set(Provider.allCases))
    }

    @Test func eachToolIsFoundOnceAcrossAllItsFolders() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        for name in ["first", "second", ".codex-work", ".codex-other"] {
            let folder = home.appending(path: name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if name.hasPrefix(".codex-") {
                try Data().write(to: folder.appending(path: "auth.json"))
            }
        }
        var config = Config(macID: "test", macTitle: "Test")
        config.extraClaudeConfigDirs = ["~/second", "~/first", "~/second"]
        let folders = SignInFolders(home: home.path, extraClaude: config.extraClaudeConfigDirs)
        #expect(folders.claude.count == 3)
        #expect(folders.codex.count == 3)
        var calls: [String] = []
        let tools = ProviderProbes.Tools(find: { name in
            calls.append(name)
            return FrozenProbes.Shell.find(name)
        }, google: { GoogleProbe(tools: [], app: false, proxy: $0) })
        let all = ProviderProbes.probes(folders, config, tools: tools)
        // Grok Build came after the frozen list: one probe, with the command that was found.
        let grok = all.compactMap { $0 as? GrokProbe }
        #expect(grok.count == 1 && grok.first?.tools == ["/made-up/grok"] && grok.first?.slot == "grok:default")
        // The frozen list has the first three providers. Those after them have their own tests (GrokProbeTests, GeminiProbeTests, ToolLimitsProbeTests).
        let first: Set<Provider> = [.claude, .codex, .antigravity]
        let actual = all.filter { first.contains($0.provider) }
        let expected = FrozenProbes.make(config, home: home.path)
        #expect(calls == ["claude", "codex", "grok", "muse"])
        #expect(actual.count == expected.probes.count)
        #expect(actual.map(\.slot) == expected.probes.map(\.slot))
        #expect(actual.map(\.provider) == expected.probes.map(\.provider))
        #expect(actual.compactMap { ($0 as? ClaudeProbe)?.tool } == expected.probes.compactMap { ($0 as? ClaudeProbe)?.tool })
        #expect(actual.compactMap { ($0 as? CodexProbe)?.tool } == expected.probes.compactMap { ($0 as? CodexProbe)?.tool })
        #expect(folders.samples == expected.samples)
    }
}

/// Only the home and tool discovery are replaced for the frozen probe list.
private enum FrozenProbes {
    enum Shell {
        static func find(_ name: String) -> String? { "/made-up/" + name }
    }

    static func make(_ c: Config, home: String) -> (probes: [any UsageProbe], samples: String?) {
        func SignInFolders(extraClaude: [String]) -> UsageKit.SignInFolders {
            UsageKit.SignInFolders(home: home, extraClaude: extraClaude)
        }
        func GoogleProbe(proxy: ProxyConfig) -> UsageKit.GoogleProbe {
            UsageKit.GoogleProbe(tools: [], app: false, proxy: proxy)
        }
        // Frozen from UsageKit/UsageEngine.swift at 30eda116.
        let folders = SignInFolders(extraClaude: c.extraClaudeConfigDirs)
        let claude = Shell.find("claude"), codex = Shell.find("codex")
        let probes: [any UsageProbe] = folders.claude.map { ClaudeProbe(configDir: $0, tool: claude, proxy: c.proxy) } + folders.codex.map { CodexProbe(home: $0, tool: codex, proxy: c.proxy) } + [GoogleProbe(proxy: c.proxy)]
        return (probes, folders.samples)
    }
}
