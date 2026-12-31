import Foundation
import HelperCore

/// One factory per provider, in the order used for account checks.
struct ProviderProbes {
    struct Tools {
        var find: (String) -> String? = Shell.find
        var google: (ProxyConfig) -> GoogleProbe = { GoogleProbe(proxy: $0) }
        /// What T3 Code read for its accounts, shared by the probes of Muse Code, OpenCode and GitHub Copilot.
        var t3: T3Limits = .local
        /// Muse Code's own `muse usage --json`, given the command's path.
        var muse: (String) -> @Sendable (Date) -> Data? = ToolCommand.muse
    }

    static let all = ProviderSpec.all.map(ProviderProbes.init)

    let provider: Provider
    let make: (SignInFolders, Config, Tools) -> [any UsageProbe]

    private init(_ spec: ProviderSpec) {
        provider = spec.provider
        switch spec.provider {
        case .claude:
            make = { folders, config, tools in
                let tool = tools.find(spec.id)
                return folders.claude.map { ClaudeProbe(configDir: $0, tool: tool, proxy: config.proxy) }
            }
        case .codex:
            make = { folders, config, tools in
                let tool = tools.find(spec.id)
                return folders.codex.map { CodexProbe(home: $0, tool: tool, proxy: config.proxy) }
            }
        case .antigravity:
            make = { _, config, tools in [tools.google(config.proxy)] }
        case .grok:
            make = { _, config, tools in [GrokProbe(tool: tools.find(spec.id), proxy: config.proxy)] }
        case .gemini:
            // Only files are read, so no command is looked for.
            make = { folders, _, _ in folders.gemini.map { [GeminiProbe(home: $0)] } ?? [] }
        case .opencode, .copilot, .muse:
            make = { _, _, tools in
                ToolLimitsProbe.probes(spec.provider, t3: tools.t3, muse: spec.provider == .muse ? tools.find(spec.id).map(tools.muse) : nil)
            }
        }
    }

    static func probes(_ folders: SignInFolders, _ config: Config, tools: Tools = Tools()) -> [any UsageProbe] {
        all.flatMap { $0.make(folders, config, tools) }
    }
}
