import Darwin
import Foundation
import HelperCore

let removeHelp = """
MacAgentHelper uninstall [--settings-too] [--force]
Removes the app, its background helper, its login job and this command from this Mac. It asks once more before it does.
Your chats, your backups and your settings stay.
  --settings-too    put the settings and the history of this app in the Trash. Chats and backups still stay
  --force           also when chats were moved to another drive and are still there. They stay there
Only a person can do this, on that Mac itself: here in Terminal, iTerm or Ghostty, or in the app under Settings, General.
"""

/// `MacAgentHelper uninstall`. The helper says whether a person asks, and the remover in the app does the work.
enum RemoveCommand {
    static let script = "Contents/Resources/install/uninstall.sh", word = "remove"
    private static let person = Failure(.ownerOnly, "Only a person can remove Mac Agent Helper. Nothing was removed.", fix: "Ask the owner to do it in the app: Settings, General.")

    static func parse(_ argv: [String]) throws -> [String] {
        var o = try Options(argv); _ = o.pop(); _ = try o.flag("owner")
        let words = try ["force", "settings-too"].filter { try o.flag($0) }.map { "--" + $0 }
        guard o.take("on") == nil else { throw Failure(.ownerOnly, "An app is only removed on its own Mac. Nothing was removed.", fix: "Run this on that Mac.") }
        try o.finish(); return words
    }
    /// `become` takes the place of this program, so that the helper sees the person's own window right above the remover. It only comes back in tests.
    static func run(_ argv: [String], app: URL? = InstallCommand.ownApp(), installed: [URL] = InstallCommand.places, environment: [String: String] = ProcessInfo.processInfo.environment,
                    atWindow: Bool = isatty(0) == 1 && isatty(1) == 1, wasCutOff: () -> Bool = RemoveCommand.wasCutOff, ask: () -> Answer = askHelper, say: (String) -> Void = { print($0, terminator: ""); fflush(stdout) },
                    read: () -> String? = { readLine() }, become: ([String]) throws -> Void = { try startInPlace($0, [:]) }) throws {
        let words = try parse(argv)
        guard callerFrom(environment).agent == "unknown", atWindow else { throw person }
        guard let app, LocalRemoval.installed(app, in: installed, script: script) else {
            throw Failure(.notMet, "This copy of MacAgentHelper is not in the installed app. Nothing was removed.", fix: "Use ~/.local/bin/MacAgentHelper, or update Mac Agent Helper first.")
        }
        // A removal that was cut off has stopped the helper, so nobody can answer here. The remover starts it again and has it say who asks, before anything else.
        let may = ask(), goesOn = may.error?.code == .appDown && wasCutOff(); if let e = may.error, !goesOn { throw e }
        guard goesOn || may.data?["allowed"]?.bool == true else { throw Failure(.failed, "The helper did not say that this is allowed. Nothing was removed.", fix: "Update Mac Agent Helper first.") }
        say("""
        This removes Mac Agent Helper from this Mac: the app, its background helper, its login job and the MacAgentHelper command.
        Your chats and saved chats stay. \(words.contains("--settings-too") ? "Its settings and history go to the Trash." : "Its settings and history stay too.")
        If you added instructions for your agents, take them out first: Settings, Agents.
        Type \(word) to go on, or press Return to stop: 
        """)
        guard read()?.trimmingCharacters(in: .whitespaces).lowercased() == word else { return }
        try become(["/bin/zsh", "-f", app.appending(path: script).path] + words)
    }
    static func wasCutOff() -> Bool { LocalRemoval.wasCutOff() }
    static func askHelper() -> Answer {
        var caller = callerFrom(ProcessInfo.processInfo.environment)
        guard caller.agent == "unknown" else { return .failed("r_uninstall", person) }
        caller.agent = "owner"
        return Command(request: Request(verb: "uninstall", args: ["owner": true, "timeout_s": 10], caller: caller), json: false, requireLive: true).run()
    }
    /// For the remover: 0 when a person asks for this, else the code of the reason.
    static func check() -> Int32 { let a = askHelper(); return a.error?.code.exit ?? (a.data?["allowed"]?.bool == true ? 0 : ErrorCode.failed.exit) }

    static let mark = LocalRemoval.mark
    static func isWhole(_ app: URL) -> Bool { LocalRemoval.isWhole(app) }
    static func going(_ base: URL, isWhole: (URL) -> Bool) -> [String] { LocalRemoval.going(base, isWhole: isWhole) }
    static func clearSettings(app: URL? = InstallCommand.ownApp(), environment: [String: String] = ProcessInfo.processInfo.environment, base: URL? = nil, isWhole: (URL) -> Bool = RemoveCommand.isWhole, trash: (URL) throws -> Void = LocalRemoval.trash) -> Int32 {
        LocalRemoval.clearSettings(app: app, environment: environment, base: base, isWhole: isWhole, trash: trash)
    }
}
