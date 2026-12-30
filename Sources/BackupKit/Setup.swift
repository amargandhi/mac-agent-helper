import Foundation

enum Setup {
    static func excluded(_ name: String) -> Bool {
        let normal = name.lowercased().filter { $0.isLetter || $0.isNumber }
        return ["token", "secret", "credential", "auth", "login", "password", "passwd", "privatekey",
                "apikey", "accesskey", "bearer", "cookie", "sessionkey", "keychain", "idrs", "ided25519"]
            .contains(where: normal.contains) || name.hasPrefix(".")
    }

    static func accepts(_ path: String) -> Bool {
        let components = path.split(separator: "/")
        if components.count == 1 {
            // Settings can hold keys, so they are not even opened. Agent history keeps the fields that are safe.
            return ["AGENTS.md", "CLAUDE.md"].contains(path)
        }
        guard components.first == "skills" || components.first == "rules" else { return false }
        return ["md", "mdx", "mdc", "txt", "swift", "py", "js", "ts", "sh"].contains((path as NSString).pathExtension)
    }

    static func safeScalar(_ string: String) -> Bool {
        string.range(of: #"^[a-zA-Z0-9_.:-]{1,64}$"#, options: .regularExpression) != nil
            && !excluded(string) && !string.lowercased().hasPrefix("sk-")
            && string.range(of: #"[A-Za-z0-9]{24,}"#, options: .regularExpression) == nil
    }
}

extension Setup {
    static func copy(_ url: URL) throws -> Data {
        let data = try readFile(url, limit: 8 * 1024 * 1024)
        guard let text = String(data: data, encoding: .utf8) else { throw ArchiveError.unreadable }
        let sensitive = [
            #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
            #"(?i)(?:(?:api|access|private|client|secret)[_ -]?key|token|password|passwd|passphrase|secret|credential|authorization)\s*["']?\s*[:=]\s*["']?[^\s$]"#,
            #"(?i)\bbearer\s+\S{8,}"#,
            #"(?:sk-|ghp_|github_pat_|xox[baprs]-)[a-zA-Z0-9_-]{12,}"#,
            #"https?://[^\s/:]+:[^\s/]+@"#
        ]
        if sensitive.contains(where: { text.range(of: $0, options: .regularExpression) != nil }) {
            throw ArchiveError.sensitiveSetup
        }
        return data
    }
}
