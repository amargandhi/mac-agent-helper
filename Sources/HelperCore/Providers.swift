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
        ]),
        // Grok Build's terminal program keeps one folder per chat: ~/.grok/sessions/<url-encoded cwd>/<uuid>/ (summary.json, usage.json, ...).
        ProviderSpec(provider: .grok, chatFolders: [ChatFolder(id: "grok-sessions", path: "~/.grok/sessions")]),
        // One folder for each project under tmp, its chats in `chats`. A run in Gemini CLI's own sandbox keeps them under ~/.cache instead.
        ProviderSpec(provider: .gemini, chatFolders: [
            ChatFolder(id: "gemini-tmp", path: "~/.gemini/tmp"),
            ChatFolder(id: "gemini-sandbox-tmp", path: "~/.cache/.gemini/tmp")
        ]),
        // `~/.local/share/opencode/opencode.db`, one database for all chats, which HistoryKit reads for tokens (OpenCodeUsage) and
        // BackupKit saves. It is not shared between Macs as a folder: a copy of a database in use is torn, and the folder holds its snapshots too.
        ProviderSpec(provider: .opencode, chatFolders: []),
        // Copilot CLI: `<id>.jsonl`, or `<id>/events.jsonl` in newer versions (CopilotUsage).
        ProviderSpec(provider: .copilot, chatFolders: [ChatFolder(id: "copilot-sessions", path: "~/.copilot/session-state")]),
        // Where Muse Code keeps its chats is not known yet. Its limits are asked for all the same.
        ProviderSpec(provider: .muse, chatFolders: [])
    ]

    /// Older Macs recognise a folder by the start of its id, even without a hyphen.
    public static let storePrefixes = all.map(\.id)
}
