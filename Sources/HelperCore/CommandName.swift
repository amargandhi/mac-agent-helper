import Foundation

/// The names of our command. Both run the same program. People and agents read and type `now`. `earlier` goes on working for notes and scripts that were written before.
/// Names of data keep the earlier word, because Macs of different versions and other people's scripts read them: `agentbar/1`, the folder of the start hook, the signing identifier.
public enum CommandName {
    public static let now = "MacAgentHelper", earlier = "agentbar", all = [now, earlier]
    /// The command in this folder, by the name people see. An app from before has only the earlier one.
    public static func inside(_ folder: URL) -> String? { all.map { folder.appending(path: $0).path }.first(where: FileManager.default.isExecutableFile) }
    /// Whether a line is a command of ours, under either name. `rest`: how it goes on, with a space first.
    public static func starts(_ s: String, _ rest: String = " ") -> Bool { all.contains { s.hasPrefix($0 + rest) } }
    /// Whether a text has this command of ours in it, under either name.
    public static func has(_ s: String, _ rest: String) -> Bool { all.contains { s.contains($0 + rest) } }
}
