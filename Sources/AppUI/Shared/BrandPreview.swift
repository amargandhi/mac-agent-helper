import SwiftUI
import HelperCore

/// `--render <folder> --brands`: every icon at every size, and the made-up data with many products in it. Never used by the running app.
@MainActor public enum BrandPreview {
    static let isOn = CommandLine.arguments.contains("--brands")
    static let sizes: [CGFloat] = [12, 16, 20, 32, 64]
    public static var sheet: some View { BrandSheet() }
    public static let pages = ["overview", "history", "history-run", "macs", "accounts", "accounts-tokens-app"], panels = ["by-account", "mac-open", "waiting"]

    static let hosts = [("claude", "T3 Code"), ("codex", "ChatGPT"), ("grok", "Grok Build"), ("claude", "Conductor"), ("antigravity", "Antigravity"), ("devin", "Terminal"), ("claude", "Grok Build"), ("opencode", "OpenCode"), ("kimi", "Terminal")]
    static func mix(_ f: FleetSnapshot) -> FleetSnapshot {
        guard isOn else { return f }; var f = f, n = 0
        for m in f.macs.indices where !f.macs[m].agents.isEmpty {
            var all: [AgentRun] = []
            for i in 0..<(m == 0 ? 6 : 3) { let h = hosts[n % hosts.count]; var r = f.macs[m].agents[i % f.macs[m].agents.count]; r.id = "\(m)\(i)"; r.tool = h.0; r.host = h.1; r.product = ["claude": "Claude Code", "codex": h.1 == "ChatGPT" ? "Codex app" : "Codex CLI", "antigravity": "Antigravity", "grok": "Grok Build", "devin": "Devin CLI"][h.0]; all.append(r); n += 1 }
            f.macs[m].agents = all
        }
        for (id, t) in [("com.google.GeminiMacOS", "Gemini"), ("com.todesktop.230313mzl4w4u92", "Grok Build"), ("com.anysphere.sand", "Grok Bot"), ("ai.opencode.desktop", "OpenCode"), ("dev.zed.Zed", "Zed"), ("com.conductor.app", "Conductor")] where f.macs[0].tools != nil { f.macs[0].tools!.append(.init(id: id, title: t, version: "1.0", kind: .app)) }
        return f
    }
    static let chats: [(app: String, provider: Provider, model: String)] = [
        ("Claude Code", .claude, "claude-opus-5-5"), ("T3 Code", .codex, "gpt-6.3-astra"), ("T3 Code", .claude, "claude-opus-5-5"), ("Antigravity", .antigravity, "gemini-3.5-pro"), ("Antigravity", .antigravity, "claude-sonnet-5"),
        ("Codex app", .codex, "gpt-6.3-astra"), ("Grok Build", .claude, "grok-5-code"), ("Conductor", .claude, "claude-sonnet-5"), ("OpenCode", .claude, "qwen4-coder"), ("OpenCode", .claude, "kimi-k3"), ("OpenCode", .claude, "deepseek-v4"),
        ("claude-vscode", .claude, "claude-sonnet-5"), ("Claude app", .claude, "claude-opus-5-5"), ("Cherry Studio", .claude, "glm-5.2"), ("Some new tool", .codex, "gpt-6.3-astra")]
    static func mix(_ all: [RunFact]) -> [RunFact] {
        guard isOn else { return all }
        return all.enumerated().map { i, f in let c = chats[i % chats.count]; var x = f; x.app = c.app; x.provider = c.provider; x.models = [RunModel(id: c.model, requests: 40, tokens: f.models.first?.tokens ?? 0)]; x.chosenModel = nil; return x }
    }
}
private struct BrandSheet: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            part(Brand.providers); Divider(); part(Brand.apps + [.unknown("Some new tool"), .unknown("新しい道具")])
            Divider()
            HStack(spacing: 24) { ForEach(Array(BrandPreview.chats.enumerated()), id: \.offset) { _, c in let b = ChatBrands(app: c.app, provider: c.provider, model: c.model); VStack(spacing: 10) { ForEach([14.0, 18, 22, 26, 40], id: \.self) { ChatIcon(brands: b, size: $0) } } } }
        }
        .padding(24).fixedSize()
    }
    private func part(_ all: [Brand]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(296), spacing: 14, alignment: .leading), count: 5), alignment: .leading, spacing: 12) {
            ForEach(all) { b in HStack(alignment: .center, spacing: 9) { ForEach(BrandPreview.sizes, id: \.self) { BrandIcon(brand: b, size: $0) }; Text(verbatim: b.title).font(.system(size: 11)).lineLimit(2) } }
        }
    }
}
