import Foundation

/// Everything this app can show a picture for. A provider is whose account or model it is. An app is where a chat ran. The two are kept apart:
/// Antigravity can run a Claude model, and T3 Code runs Claude Code and Codex.
///
/// The one table of names and IDs. `id` of a provider that has accounts is `Provider.rawValue`, so colours and pictures share a key.
/// Names are the makers' own and are never translated. Checked on 27 December 2026:
/// a bundle identifier marked `cask` is from Homebrew's page of the app, one marked `read` from the app itself, and `?` could not be confirmed.
public struct Brand: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable { case provider, app }
    public let id: String, title: String, kind: Kind
    public let maker: String            // the company, so that Codex in ChatGPT needs no second icon
    let bundles: [String]               // its own Mac app. Empty: it has none, or that app has another icon
    let words: [String]                 // for an app: commands and other names. For a provider: how names of its models begin
    let like: String?                   // the same product under another name, whose picture is right for this one as well

    init(_ id: String, _ title: String, _ kind: Kind, _ maker: String, _ bundles: [String] = [], _ words: [String] = [], like: String? = nil) {
        self.id = id; self.title = title; self.kind = kind; self.maker = maker; self.bundles = bundles; self.words = words; self.like = like }
    public static func == (a: Brand, b: Brand) -> Bool { a.id == b.id && a.title == b.title }
    public func hash(into h: inout Hasher) { h.combine(id) }

    /// What stands in when there is no picture: the first letter or character of the name.
    public var initial: String { title.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "" }
    public var isKnown: Bool { Self.byID[id] != nil }
    /// One that no table knows, under the name it gave itself.
    public static func unknown(_ name: String, _ kind: Kind = .app) -> Brand { let n = Text.safe(name, max: 40); return Brand("?" + n, n, kind, "?" + n) }
    public static subscript(id: String) -> Brand? { byID[id] }
    public static let all = providers + apps
    private static let byID = Dictionary(all.map { ($0.id, $0) }) { a, _ in a }

    // MARK: Providers. After each: its brand page, and what that page lets others do with the logo.
    public static let providers: [Brand] = [
        // anthropic.com/legal/trademark-guidelines: only with permission
        Brand("claude", "Claude", .provider, "anthropic", ["com.anthropic.claudefordesktop"], ["claude", "anthropic"]),                 // read
        // openai.com/brand: only for OpenAI's own services, unchanged, and with permission
        Brand("codex", "Codex", .provider, "openai", ["com.openai.codex"]),                                                              // read
        Brand("openai", "ChatGPT", .provider, "openai", ["com.openai.codex", "com.openai.chat"], ["gpt", "chatgpt", "codex", "openai", "davinci"]),   // read
        // partnermarketinghub.withgoogle.com: Google's approved artwork, no sign of a partnership. Whether an icon needs permission is not said
        Brand("antigravity", "Antigravity", .provider, "google", ["com.google.antigravity"]),                                            // read
        Brand("gemini", "Gemini", .provider, "google", ["com.google.GeminiMacOS"], ["gemini", "gemma", "google"]),                       // read
        // x.ai/legal/brand-guidelines: only to refer to the company or its services
        Brand("grok", "Grok", .provider, "xai", [], ["grok", "xai", "composer"]),
        // brand.github.com: to show that something works with GitHub, less prominent than one's own. Otherwise with permission
        Brand("copilot", "GitHub Copilot", .provider, "github", ["com.github.githubapp"]),                                               // cask, from its caches only
        // devin.ai/brand: a kit, and no rules for others that could be read
        Brand("devin", "Devin", .provider, "cognition", ["com.exafunction.windsurf"], ["devin", "swe", "windsurf"]),                     // cask
        // opencode.ai/brand: unchanged, 16 by 20 points at least, no sign of endorsement
        Brand("opencode", "OpenCode", .provider, "opencode", ["ai.opencode.desktop", "co.anomaly.opencode"]),                            // read, cask
        Brand("amp", "Amp", .provider, "amp"),                                                                                           // ampcode.com/press-kit: a kit, no rules
        Brand("factory", "Factory", .provider, "factory", ["ai.factory.desktop"], ["droid"]),                                            // cask. No brand page found
        Brand("kiro", "Kiro", .provider, "amazon", ["dev.kiro.desktop"]),                                                                // cask. aws.amazon.com/trademark-guidelines: written permission
        Brand("warp", "Warp", .provider, "warp", ["dev.warp.Warp-Stable"]),                                                              // cask. warp.dev/brand: rules not read
        Brand("zed", "Zed", .provider, "zed", ["dev.zed.Zed"]),                                                                          // cask. zed.dev/brand: in its own colours, no sign of endorsement
        Brand("perplexity", "Perplexity", .provider, "perplexity", ["ai.perplexity.macv3"], ["sonar", "perplexity"]),                    // cask
        Brand("jetbrains", "JetBrains", .provider, "jetbrains", ["com.jetbrains.toolbox"]),                                              // cask
        Brand("notion", "Notion", .provider, "notion", ["notion.id"]),                                                                   // cask
        Brand("augment", "Augment", .provider, "augment"), Brand("openrouter", "OpenRouter", .provider, "openrouter"),
        Brand("ollama", "Ollama", .provider, "ollama", ["com.electron.ollama"]),                                                         // read

        // Makers of models, Chinese and Japanese ones as much as the others.
        Brand("mistral", "Mistral", .provider, "mistral", [], ["mistral", "devstral", "codestral", "magistral", "ministral", "mixtral", "pixtral"]),     // mistral.ai/brand: responsibly, unchanged
        Brand("deepseek", "DeepSeek", .provider, "deepseek", [], ["deepseek"]),                                                          // no official rules found
        Brand("qwen", "Qwen", .provider, "alibaba", ["com.alibaba.tongyi"], ["qwen", "qwq", "qvq", "tongyi"]),                           // cask, as Qianwen. No official rules found
        Brand("kimi", "Kimi", .provider, "moonshot", ["com.moonshot.kimichat"], ["kimi", "moonshot", "moonshotai"]),                     // cask. kimi.com/policies/logo-usage-terms: press and non-commercial display, unchanged
        Brand("glm", "Z.ai", .provider, "zai", ["dev.zcode.app"], ["glm", "zai", "zhipu", "chatglm", "codegeex"]),                       // cask, as ZCode. No official rules found
        Brand("minimax", "MiniMax", .provider, "minimax", [], ["minimax", "abab"]),
        Brand("doubao", "Doubao", .provider, "bytedance", ["com.bot.pc.doubao"], ["doubao", "seed", "bytedance"]),                       // cask
        Brand("hunyuan", "Hunyuan", .provider, "tencent", [], ["hunyuan", "hy", "tencent"]),
        Brand("ernie", "ERNIE", .provider, "baidu", [], ["ernie", "baidu"]),
        Brand("stepfun", "StepFun", .provider, "stepfun", [], ["step", "stepfun"]),
        Brand("mimo", "Xiaomi MiMo", .provider, "xiaomi", [], ["mimo", "xiaomi", "xiaomimimo"]),
        Brand("longcat", "LongCat", .provider, "meituan", [], ["longcat", "meituan"]),
        Brand("sakana", "Sakana AI", .provider, "sakana", [], ["sakana", "sakanaai"]),
        Brand("plamo", "PLaMo", .provider, "pfn", [], ["plamo", "pfnet"]),
        Brand("meta", "Meta", .provider, "meta", [], ["llama", "muse", "meta"]),
        // Muse Code has accounts here (`Provider.muse`), so it needs a brand of its own under that id. Its models are still Meta's.
        Brand("muse", "Muse Code", .provider, "meta", like: "muse-code"),
        Brand("nova", "Amazon Nova", .provider, "amazon", [], ["nova", "amazon"]),
        Brand("nemotron", "NVIDIA", .provider, "nvidia", [], ["nemotron", "nvidia"]),
        Brand("microsoft", "Microsoft", .provider, "microsoft", [], ["phi", "mai", "microsoft"]),
        Brand("cohere", "Cohere", .provider, "cohere", [], ["command", "cohere", "aya", "coherelabs"]),
    ]

    // MARK: Apps and commands. The words are the names other programs give them, in small letters.
    public static let apps: [Brand] = [
        Brand("claude-app", "Claude app", .app, "anthropic", [], ["claude", "claude-desktop", "claude_desktop", "claude desktop"], like: "claude"),
        Brand("claude-code", "Claude Code", .app, "anthropic", [], ["cli", "claude-code", "sdk-cli", "sdk-ts", "sdk-py", "claude code sdk"], like: "claude"),
        Brand("chatgpt", "ChatGPT", .app, "openai", [], ["chatgpt app", "chatgpt classic"], like: "openai"),
        Brand("codex-app", "Codex app", .app, "openai", [], ["codex desktop", "codex-desktop", "codex_desktop"], like: "codex"),
        Brand("codex-cli", "Codex CLI", .app, "openai", [], ["codex", "codex command", "codex exec", "codex_exec", "codex_cli_rs", "codex-tui", "codex_tui", "codex-cli"], like: "codex"),
        Brand("antigravity-app", "Antigravity", .app, "google", [], ["antigravity command", "antigravity cli", "agy"], like: "antigravity"),
        Brand("antigravity-ide", "Antigravity IDE", .app, "google", ["com.google.antigravity-ide"], like: "antigravity"),                // cask
        Brand("gemini-app", "Gemini app", .app, "google", [], ["gemini"], like: "gemini"),
        Brand("gemini-cli", "Gemini CLI", .app, "google", [], ["gemini-cli"], like: "gemini"),
        Brand("grok-build", "Grok Build", .app, "xai", ["com.todesktop.230313mzl4w4u92"], ["grok", "grok command", "cursor", "cursor-agent", "agent-host"]),   // read. It was Cursor until 30 November 2026
        Brand("grok-bot", "Grok Bot", .app, "xai", ["com.anysphere.sand"]),                                                              // read
        Brand("devin-app", "Devin", .app, "cognition", [], ["devin desktop", "windsurf"], like: "devin"),
        Brand("devin-cli", "Devin CLI", .app, "cognition", [], ["devin command"], like: "devin"),
        Brand("copilot-app", "GitHub Copilot", .app, "github", [], ["copilot", "github copilot app"], like: "copilot"),
        Brand("copilot-cli", "GitHub Copilot CLI", .app, "github", [], ["copilot-cli"], like: "copilot"),
        Brand("github-cli", "GitHub CLI", .app, "github", [], ["gh", "github command"]),
        Brand("opencode-app", "OpenCode", .app, "opencode", [], ["opencode desktop"], like: "opencode"),
        Brand("t3-code", "T3 Code", .app, "t3", ["com.t3tools.t3code"], ["t3", "t3code", "t3-code", "t3_code", "t3code_desktop", "t3 code command", "t3 code (beta)"]),   // read
        Brand("capy", "Capy", .app, "capy", ["ai.capy.desktop"]),                                                                        // cask
        Brand("conductor", "Conductor", .app, "conductor", ["com.conductor.app"]),                                                       // read
        Brand("amp-cli", "Amp CLI", .app, "amp", [], ["amp"], like: "amp"),
        Brand("factory-app", "Factory app", .app, "factory", [], ["factory"], like: "factory"), Brand("droid", "Droid", .app, "factory", like: "factory"),
        Brand("kiro-app", "Kiro app", .app, "amazon", [], ["kiro"], like: "kiro"), Brand("kiro-cli", "Kiro CLI", .app, "amazon", like: "kiro"),
        Brand("warp-app", "Warp app", .app, "warp", [], ["warp"], like: "warp"), Brand("zed-app", "Zed app", .app, "zed", [], ["zed"], like: "zed"),
        Brand("vscode", "VS Code", .app, "microsoft", ["com.microsoft.VSCode"], ["vscode", "claude-vscode", "codex_vscode", "visual studio code"]),      // cask. code.visualstudio.com/brand: not to stand for one's own product
        Brand("xcode", "Xcode", .app, "apple", ["com.apple.dt.Xcode"]),                                                                  // read
        Brand("jetbrains-air", "JetBrains Air", .app, "jetbrains", ["com.jetbrains.air"], ["air"]),                                      // cask
        Brand("muse-code", "Muse Code", .app, "meta", [], ["muse"]), Brand("mistral-vibe", "Mistral Vibe", .app, "mistral", [], ["vibe"], like: "mistral"),
        Brand("qwen-code", "Qwen Code", .app, "alibaba", [], [], like: "qwen"), Brand("kimi-code", "Kimi Code", .app, "moonshot", [], ["kimi", "kimi cli"], like: "kimi"),
        Brand("zcode", "ZCode", .app, "zai", [], [], like: "glm"),
        Brand("trae", "Trae", .app, "bytedance", ["com.trae.app"]), Brand("trae-cn", "Trae CN", .app, "bytedance", ["cn.trae.app"]),     // cask
        Brand("qoder", "Qoder", .app, "alibaba", ["com.qoder.app"]),                                                                     // cask
        Brand("codebuddy", "CodeBuddy", .app, "tencent", ["com.tencent.codebuddy", "com.tencent.codebuddycn"], ["codebuddy cn"]),        // cask
        Brand("cherry-studio", "Cherry Studio", .app, "cherry", ["com.kangfenmao.CherryStudio"]),                                        // cask
        Brand("chatbox", "Chatbox", .app, "chatbox", ["xyz.chatboxapp.app"]), Brand("lobehub", "LobeHub", .app, "lobehub", ["com.lobehub.lobehub-desktop"]),   // cask
        Brand("lm-studio", "LM Studio", .app, "lmstudio", ["ai.elementlabs.lmstudio"]), Brand("raycast", "Raycast", .app, "raycast", ["com.raycast.macos"]),   // cask, read
        Brand("goose", "Goose", .app, "block", ["com.electron.goose"]), Brand("pi", "Pi", .app, "pi"),                                   // cask
        Brand("cline", "Cline", .app, "cline"), Brand("kilo", "Kilo Code", .app, "kilo", [], ["kilo", "kilocode"]),
        Brand("emdash", "Emdash", .app, "emdash", ["com.emdash.stable"]), Brand("supacode", "Supacode", .app, "supacode", ["app.supabit.supacode"]),           // cask
        Brand("nimbalyst", "Nimbalyst", .app, "nimbalyst", ["com.stravu.crystal", "com.nimbalyst.electron"]), Brand("paseo", "Paseo", .app, "paseo", ["sh.paseo.desktop"]),   // cask
        Brand("cmux", "cmux", .app, "cmux", ["com.cmuxterm.app"]),                                                                       // cask
    ]

    // MARK: Finding one
    /// An app by the name a chat, a Mac or a tool gives it, by its command or by its bundle identifier.
    public static func app(_ name: String) -> Brand? { byWord[name.lowercased()] ?? (name.lowercased().hasSuffix(" in vs code") ? byWord["vscode"] : nil) }
    private static let byWord: [String: Brand] = {
        var o: [String: Brand] = [:]
        for a in apps { for w in [a.id, a.title] + a.words + a.bundles where o[w.lowercased()] == nil { o[w.lowercased()] = a } }
        // The names that belong to an app itself win over one that only mentions it.
        for a in apps { o[a.title.lowercased()] = a }
        // A bundle identifier of a provider's own app stands for the app.
        for a in apps { if let p = a.like.flatMap({ byID[$0] }) { for b in p.bundles where o[b.lowercased()] == nil { o[b.lowercased()] = a } } }
        o["com.openai.codex"] = byID["codex-app"]; o["com.openai.chat"] = byID["chatgpt"]
        return o
    }()
    public static func of(_ p: Provider) -> Brand { byID[p.rawValue]! }
    /// Who made a model, from its name alone: "claude-opus-5-6", "us.anthropic.claude-sonnet-5", "moonshotai/kimi-k3", "qwen3-coder".
    public static func maker(ofModel name: String) -> Brand? {
        for part in name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(8) {
            let letters = String(part.prefix(while: \.isLetter))
            if let b = byModel[String(part)] ?? byModel[letters] { return b }
            if letters == "o", part.count > 1 { return byID["openai"] }      // o3, o4
        }
        return nil
    }
    private static let byModel = Dictionary(providers.flatMap { p in p.words.map { ($0, p) } }) { a, _ in a }
}

/// What stands beside a chat: the app it ran in and, where that is somebody else's, whose model did the work.
public struct ChatBrands: Sendable, Hashable {
    public let app: Brand, owner: Brand?
    public var title: String { [app.title, owner?.title].compactMap(\.self).joined(separator: ", ") }     // names only, for VoiceOver
    public init(app: Brand, owner: Brand? = nil) { self.app = app; self.owner = owner.flatMap { $0.maker == app.maker ? nil : $0 } }
    /// `provider`: whose tool wrote the chat. Its model can be another maker's, and then the model decides.
    public init(app name: String?, provider: Provider, model: String?) {
        let mine = Brand.of(provider), made = model.flatMap(Brand.maker(ofModel:)), owner = made.map { $0.maker == mine.maker ? mine : $0 } ?? mine
        guard let name, !name.isEmpty else { self.init(app: mine, owner: owner); return }     // where it ran is not known
        self.init(app: Brand.app(name) ?? .unknown(name), owner: owner)
    }
    private static let terminals: Set = ["Warp", "cmux"]     // they have a picture of their own, and are still only terminals here
    /// An agent at work now. A terminal, SSH or tmux only holds the tool, so the tool itself is shown.
    public init(tool: String, host: String) {
        let own = switch tool { case "claude": "claude-code"; case "codex": "codex-cli"; case "antigravity": "antigravity-app"; case "grok": "grok-build"; case "devin": "devin-cli"; default: "" }
        let run = Brand[own] ?? Brand.app(tool) ?? .unknown(tool), at = tool == "codex" && ["ChatGPT", "Codex"].contains(host) ? Brand["codex-app"] : Self.terminals.contains(host) ? nil : Brand.app(host)
        self.init(app: at ?? run, owner: Provider(rawValue: tool).map(Brand.of) ?? run)
    }
}
