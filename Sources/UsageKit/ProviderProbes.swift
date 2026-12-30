import HelperCore

/// One factory per provider, in the order used for account checks.
struct ProviderProbes {
    struct Tools {
        var find: (String) -> String? = Shell.find
        var google: (ProxyConfig) -> GoogleProbe = { GoogleProbe(proxy: $0) }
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
        }
    }

    static func probes(_ folders: SignInFolders, _ config: Config, tools: Tools = Tools()) -> [any UsageProbe] {
        all.flatMap { $0.make(folders, config, tools) }
    }
}
