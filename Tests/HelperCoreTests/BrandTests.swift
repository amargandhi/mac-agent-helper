import Foundation
import Testing
@testable import HelperCore

@Suite struct BrandTests {
    @Test func everyOneIsNamedOnceAndHasALetter() {
        #expect(Set(Brand.all.map(\.id)).count == Brand.all.count); #expect(Set(Brand.apps.map { $0.title.lowercased() }).count == Brand.apps.count)
        for b in Brand.all { #expect(!b.initial.isEmpty && !b.title.isEmpty && !b.maker.isEmpty, "\(b.id)"); #expect(b.kind == .provider ? Brand.providers.contains(b) : Brand.apps.contains(b)) }
        for b in Brand.all { if let l = b.like { #expect(Brand[l] != nil && Brand[l]?.like == nil && Brand[l]?.maker == b.maker, "\(b.id) borrows from its own maker") } }
        // A provider's colours and pictures are keyed by its id. Gemini CLI and Grok Build share theirs with their maker's models ("gemini-3.5-pro" is Gemini's,
        // "grok-5-code" Grok's), so that brand has the models' name. Their own product is still known under the provider's name, from the same maker.
        let family: [Provider: String] = [.gemini: "gemini-cli", .grok: "grok-build"]
        for p in Provider.allCases {
            let b = Brand.of(p); #expect(b.id == p.rawValue && b.kind == .provider, "\(p)")
            if let own = family[p] { #expect(Brand[own]?.title == p.title && Brand[own]?.maker == b.maker, "\(p)") } else { #expect(b.title == p.title, "\(p)") }
        }
        #expect(Provider.first.allSatisfy { family[$0] == nil })
        // The file it is kept in is made from its id.
        #expect(Brand.all.allSatisfy { $0.id.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") } })
    }
    @Test func productsOfOneMakerStayApart() {
        for (a, b) in [("gemini", "antigravity"), ("grok-build", "grok-bot"), ("openai", "codex")] { #expect(ProductIcon.cached(Brand[a]!) != ProductIcon.cached(Brand[b]!)); #expect(Brand[a]!.like == nil && Brand[b]!.like == nil) }
    }
    @Test func namesFromChatsMacsAndToolsFindTheirProduct() {
        for (name, id) in ["T3 Code": "t3-code", "t3code": "t3-code", "Claude Code": "claude-code", "cli": "claude-code", "Claude": "claude-app", "claude-desktop": "claude-app", "codex_cli_rs": "codex-cli", "Codex app": "codex-app", "Antigravity": "antigravity-app",
                           "Cursor": "grok-build", "Grok Bot": "grok-bot", "com.openai.codex": "codex-app", "com.google.antigravity": "antigravity-app", "com.exafunction.windsurf": "devin-app", "co.anomaly.opencode": "opencode-app", "claude-vscode": "vscode", "Claude Code in VS Code": "vscode", "ChatGPT": "chatgpt"] { #expect(Brand.app(name)?.id == id, "\(name)") }
        for name in ["", "node", "tmux", "Terminal", "Ghostty", "unknown", "SSH"] { #expect(Brand.app(name) == nil, "\(name)") }
        // Every app this helper looks for on a Mac is known here as well.
        for a in AgentTools.apps { #expect(Brand.app(a.id) != nil, "\(a.title)") }
    }
    @Test func aModelSaysWhoMadeIt() {
        for (m, id) in ["claude-opus-5-6": "claude", "us.anthropic.claude-sonnet-5-v1:0": "claude", "gpt-6.3-astra": "openai", "o4-mini": "openai", "gemini-3.5-pro": "gemini", "grok-5-code": "grok", "mistral-large-4": "mistral", "devstral-3": "mistral", "deepseek-r2-distill-qwen-32b": "deepseek", "qwen3-coder": "qwen", "Qwen/QwQ-32B": "qwen",
                        "moonshotai/kimi-k3": "kimi", "glm-5.2": "glm", "zai-org/GLM-5": "glm", "minimax-m3": "minimax", "doubao-seed-2": "doubao", "hunyuan-t2": "hunyuan", "hy3": "hunyuan", "step-4": "stepfun", "ernie-5": "ernie", "mimo-v3": "mimo", "plamo-3": "plamo", "muse-spark": "meta", "command-a": "cohere"] { #expect(Brand.maker(ofModel: m)?.id == id, "\(m)") }
        for m in ["", "auto", "my-own-model", "<synthetic>", "k3"] { #expect(Brand.maker(ofModel: m) == nil, "\(m)") }
    }
    @Test func aChatShowsItsAppAndAnotherMakersModel() {
        func words(_ app: String?, _ p: Provider, _ m: String?) -> String { ChatBrands(app: app, provider: p, model: m).title }
        #expect(words("T3 Code", .claude, "claude-opus-5-5") == "T3 Code, Claude"); #expect(words("T3 Code", .codex, "gpt-6.3") == "T3 Code, Codex")
        #expect(words("Claude Code", .claude, "claude-opus-5-5") == "Claude Code"); #expect(words("Codex app", .codex, "gpt-6.3") == "Codex app"); #expect(words("Antigravity", .antigravity, "gemini-3.5-pro") == "Antigravity")
        #expect(words("Antigravity", .antigravity, "claude-sonnet-5") == "Antigravity, Claude"); #expect(words("Claude Code", .claude, "kimi-k3") == "Claude Code, Kimi")
        #expect(words(nil, .codex, "gpt-6.3") == "Codex"); #expect(words("", .claude, nil) == "Claude")
        let new = ChatBrands(app: "Some new tool", provider: .codex, model: nil); #expect(new.title == "Some new tool, Codex" && !new.app.isKnown && new.app.initial == "S")
    }
    @Test func anAgentAtWorkShowsTheToolAndNotTheTerminal() {
        func id(_ t: String, _ h: String) -> String { let b = ChatBrands(tool: t, host: h); return [b.app.id, b.owner?.id].compactMap(\.self).joined(separator: "+") }
        #expect(id("claude", "T3 Code") == "t3-code+claude"); #expect(id("claude", "Terminal") == "claude-code"); #expect(id("claude", "Warp") == "claude-code"); #expect(id("codex", "ChatGPT") == "codex-app"); #expect(id("codex", "SSH") == "codex-cli")
        #expect(id("grok", "Grok Build") == "grok-build"); #expect(id("claude", "Grok Build") == "grok-build+claude"); #expect(id("devin", "unknown") == "devin-cli"); #expect(id("newtool", "tmux") == "?newtool")
    }
    @Test func theOneAppWithTwoIconsGivesEachProductItsOwn() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "brands-\(UUID().uuidString)"); defer { try? FileManager.default.removeItem(at: root) }
        func app(_ name: String, _ id: String, icon: String, _ files: [String]) throws -> URL {
            let u = root.appending(path: name), r = u.appending(path: "Contents/Resources"); try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleIconFile": icon], format: .xml, options: 0).write(to: u.appending(path: "Contents/Info.plist")); for f in files { try Data("x".utf8).write(to: r.appending(path: f)) }; return u
        }
        func got(_ b: String, _ a: URL, dark: Bool = false) -> String? { ProductIcon.installed(Brand[b]!, dark: dark) { $0 == "com.openai.codex" || $0 == "com.google.GeminiMacOS" ? [a] : [] }?.lastPathComponent }
        let both = try app("ChatGPT.app", "com.openai.codex", icon: "electron.icns", ["electron.icns", "icon-codex-light.png", "icon-codex-dark-color.png"])
        #expect(got("codex", both) == "icon-codex-light.png" && got("codex", both, dark: true) == "icon-codex-dark-color.png" && got("openai", both) == "electron.icns")
        let old = try app("Codex.app", "com.openai.codex", icon: "electron.icns", ["electron.icns"]); #expect(got("codex", old) == "electron.icns" && got("openai", old) == nil)
        let gemini = try app("Gemini.app", "com.google.GeminiMacOS", icon: "AppIcon", ["AppIcon.icns"]); #expect(got("gemini", gemini) == "AppIcon.icns" && got("antigravity", gemini) == nil)
        let odd = try app("Odd.app", "com.google.GeminiMacOS", icon: "../../../secret", []); #expect(got("gemini", odd) == nil)
        let gone = try app("Gone.app", "com.google.GeminiMacOS", icon: "AppIcon", []); #expect(got("gemini", gone) == nil)
    }
}
