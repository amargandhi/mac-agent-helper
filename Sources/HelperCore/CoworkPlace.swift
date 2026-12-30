import Foundation

/// Where the Claude app keeps the chats of Cowork: ACCOUNT/ORGANISATION/[agent/]local_ID/.claude/projects/FOLDER/CHAT.jsonl.
/// What a person gave a session, and what it made, lies in the same folder. So only the way to its chats is ever followed.
public enum CoworkPlace {
    public static let app = "Library/Application Support/Claude", folder = "local-agent-mode-sessions"
    public static let path = app + "/" + folder
    /// A record the app keeps of itself, packed or not. It is no chat, wherever it lies.
    public static func isAudit(_ name: String) -> Bool { name == "audit.jsonl" || name == "audit.jsonl.zst" }

    /// `parts`: the names below that folder. True for a folder on the way to the chats, and for all that is among them.
    public static func allows(_ parts: [String], directory: Bool) -> Bool {
        guard !parts.contains(".."), !parts.contains(".") else { return false }
        switch split(parts) { case .chats(_, let inside): return directory || !inside.isEmpty; case .way: return directory; case .other: return false }
    }
    /// The session, and what comes after its `projects`. nil: not among the chats of one.
    public static func inside(_ parts: [String]) -> (session: String, parts: [String])? {
        if case .chats(let s, let p) = split(parts), !p.isEmpty { return (s, p) }; return nil
    }
    private enum Part { case way, chats(String, [String]), other }
    private static func split(_ parts: [String]) -> Part {
        var rest = parts.dropFirst(2); if rest.first == "agent" { rest = rest.dropFirst() }
        guard let local = rest.first else { return .way }; guard local.hasPrefix("local_") else { return .other }; rest = rest.dropFirst()
        for expected in [".claude", "projects"] { guard let name = rest.first else { return .way }; guard name == expected else { return .other }; rest = rest.dropFirst() }
        return .chats(local, Array(rest))
    }
}
