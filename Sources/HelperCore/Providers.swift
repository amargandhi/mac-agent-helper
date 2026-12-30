/// The order here is also the order of probes, shared folders and prefix matches.
public struct ProviderSpec: Sendable {
    public struct ChatFolder: Sendable {
        public let id: String
        public let path: String
    }

    public let provider: Provider
    public var id: String { provider.rawValue }
    public let chatFolders: [ChatFolder]

    public static let claudeProjects = ChatFolder(id: "claude-projects", path: "~/.claude/projects")
    public static let transcripts = "antigravity-transcripts"

    public static let all: [ProviderSpec] = [
        ProviderSpec(provider: .claude, chatFolders: [claudeProjects]),
        ProviderSpec(provider: .codex, chatFolders: [
            ChatFolder(id: "codex-sessions", path: "~/.codex/sessions"),
            ChatFolder(id: "codex-archive", path: "~/.codex/archived_sessions")
        ]),
        ProviderSpec(provider: .antigravity, chatFolders: [
            ChatFolder(id: "antigravity-conversations", path: "~/.gemini/antigravity/conversations"),
            ChatFolder(id: transcripts, path: "~/.gemini/antigravity/brain"),
            ChatFolder(id: transcripts + "-cli", path: "~/.gemini/antigravity-cli/brain"),
            ChatFolder(id: transcripts + "-ide", path: "~/.gemini/antigravity-ide/brain")
        ])
    ]

    /// Older Macs recognise a folder by the start of its id, even without a hyphen.
    public static let storePrefixes = all.map(\.id)
}
