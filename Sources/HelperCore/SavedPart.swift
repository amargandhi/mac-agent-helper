import Foundation

/// What is written down besides the chats. Each has its own switch and is on until somebody turns it off. Off keeps what is there and adds nothing.
public enum SavedPart: String, CaseIterable, Sendable {
    /// Which chat started which, when one waited or was started again, the chats of Cowork, the words of AGENTS.md and CLAUDE.md,
    /// those of memories and skills, what a provider's status page said, every reset of a limit, and the commits of the projects chats ran in.
    case starts, waits, cowork, rules, guides, outages, resets, git
    public var field: String { "history." + rawValue }
    public func isOn(_ v: [String: JSONValue]) -> Bool { v[field]?.bool ?? true }
    /// Asked in the write itself, so what is on its way when the switch is turned is not saved.
    public func isOn(_ db: isolated Database) throws -> Bool {
        guard try !db.run("SELECT 1 x FROM sqlite_master WHERE name='setup_choice'").isEmpty else { return true }
        return try db.run("SELECT value FROM setup_choice WHERE field=?", [.text(field)]).first?["value"]?.string != "false"
    }
}
