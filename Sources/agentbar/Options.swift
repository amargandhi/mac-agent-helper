import Foundation
import HelperCore

struct Options {
    var words: ArraySlice<String> = []
    private var options = [String: String]()
    private static let flags: Set<String> = [
        "owner", "all", "force", "require-live", "json", "block-if-down", "sync-chats", "dry-run", "each", "ask", "test-only", "until-stopped", "saved", "pause", "resume", "one-click", "help", "version",
        "app", "continue", "here", "try",
        "import-old", "periods", "facts", "include-shared", "local", "open", "replace-newer", "settings-too", "all-macs", "no-titles", "subagents", "schema", "hotspot",
        "plan", "now", "last-ones", "everything", "words-too", "out", "first", "off", "check", "sensors", "no-mascot"
    ]
    private static let several: Set<String> = ["when"]      // may be given more than once

    init(_ argv: [String]) throws {
        var remaining = argv[...]; let opens = argv.first { !$0.hasPrefix("--") } == "open"      // there --app stands alone; everywhere else it is an app's name
        while let token = remaining.popFirst() {
            guard token.hasPrefix("--") else { words.append(token); continue }
            let pair = token.dropFirst(2).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = pair.first.map(String.init), !key.isEmpty, options[key] == nil || Self.several.contains(key) else {
                throw usage("Empty or repeated option.")
            }
            let value: String
            if pair.count == 2 {
                value = String(pair[1])
            } else if ["sync-chats", "block-if-down"].contains(key),
                      let next = remaining.first, Bool(next) != nil {
                value = next
                remaining.removeFirst()
            } else if key == "window", remaining.first?.hasPrefix("--") ?? true {
                value = "true"           // for open it stands alone; for usage it is a limit's name
            } else if Self.flags.contains(key), key != "app" || opens {
                value = "true"
            } else {
                guard let arg = remaining.popFirst(), !arg.hasPrefix("--") else {
                    throw usage("Missing option value.")
                }
                value = arg
            }
            guard !Text.safe(value).isEmpty else { throw usage("Empty option value.") }
            options[key] = options[key].map { $0 + "\n" + value } ?? value
        }
    }

    var peek: String? { words.first }
    func has(_ key: String) -> Bool { options[key] != nil }
    mutating func pop() -> String? { words.popFirst() }
    mutating func take(_ key: String) -> String? { options.removeValue(forKey: key) }

    mutating func takeAll(_ key: String) -> [String]? { take(key)?.components(separatedBy: "\n") }

    mutating func flag(_ key: String) throws -> Bool {
        guard let value = take(key) else { return false }
        guard value == "true" else { throw usage("Use --\(key) on its own.") }
        return true
    }

    mutating func required(_ key: String, positional: Bool = false) throws -> String {
        if let s = take(key) ?? (positional ? pop() : nil), !Text.safe(s).isEmpty { return s }
        throw usage(positional ? "Missing \(key)." : "Missing --\(key).")
    }

    /// Words that belong together, with or without quotation marks.
    mutating func sentence(_ key: String) throws -> String {
        let first = try required(key, positional: true); defer { words = [] }
        return ([first] + words).joined(separator: " ")
    }

    mutating func choice(_ key: String, _ allowed: [String], positional: Bool = true) throws -> String {
        let value = try required(key, positional: positional)
        guard allowed.contains(value) else {
            throw usage("Unknown \(key).", "Choose \(allowed.joined(separator: ", ")).")
        }
        return value
    }

    mutating func list(_ key: String) throws -> JSONValue? {
        guard let raw = take(key) else { return nil }
        let items = raw.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !items.contains("") else { throw usage("Empty item in --\(key).") }
        return .array(items.map(JSONValue.string))
    }

    func finish() throws {
        guard words.isEmpty, options.isEmpty else { throw usage("Unexpected argument or option.") }
    }
}

func callerFrom(_ environment: [String: String]) -> Caller {
    func field(_ name: String) -> String? {
        guard let s = environment[name], !s.isEmpty else { return nil }
        return s
    }
    let session = field("CLAUDE_CODE_SESSION_ID")
    let pid = field("CLAUDE_PID").flatMap(Int32.init)
    let thread = field("CODEX_THREAD_ID")
    let claude = session != nil || pid != nil || field("CLAUDECODE") != nil
    let name = claude ? "claude" : thread != nil ? "codex" : "unknown"
    // Both: one tool was started by the other, and it is not known which. Neither run is claimed.
    return Caller(agent: name, run: claude && thread != nil ? nil : claude ? session ?? pid.map(String.init) : thread,
                  pid: ProcessInfo.processInfo.processIdentifier, proof: name == "unknown" ? "unknown" : "claimed",
                  cwd: FileManager.default.currentDirectoryPath)
}
