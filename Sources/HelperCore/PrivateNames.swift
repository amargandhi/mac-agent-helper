/// Names of files that tools keep keys and sign-ins in, on top of the ones every list has. They are never opened, saved, copied or moved.
public enum PrivateNames {
    /// `.claude.json` holds the account and the servers' keys, and Claude Code leaves copies of it beside it.
    public static func has(_ name: String) -> Bool {
        let n = name.lowercased(); return n == ".audit-key" || n.hasPrefix(".claude.json") || n.hasPrefix("mcp-needs-auth-cache.") || n.hasSuffix(".enc")
    }
}
