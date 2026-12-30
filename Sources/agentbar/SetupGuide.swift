import Darwin
import Foundation
import HelperCore

/// Where this Mac is before the helper can answer: what an agent finds when it has just downloaded the app, or when the app is open on its first screen.
enum SetupStart {
    enum Place: Equatable {
        case here                        // installed, and nothing is known that holds it back
        case held                        // installed, and macOS waits for the owner to allow the helper
        case new(isOpen: Bool)           // not installed. Is a copy open, on the screen that offers to install it?
    }
    static func place() -> Place {
        guard ProcessInfo.processInfo.environment["AGENTHELPER_HOME"] == nil else { return .here }
        let job = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents/com.agenthelper.helper.plist").path
        return place(installed: InstallCommand.places.contains { FileManager.default.fileExists(atPath: $0.path) } && FileManager.default.fileExists(atPath: job), item: InstallCommand.loginItem, open: isOpen)
    }
    static func place(installed: Bool, item: () -> String, open: () -> Bool) -> Place { installed ? item() == "held" ? .held : .here : .new(isOpen: open()) }

    /// A copy that is not the installed one only ever shows its first screen, so a running one is on it.
    private static func isOpen() -> Bool {
        let n = proc_listallpids(nil, 0); guard n > 0 else { return false }
        var pids = [Int32](repeating: 0, count: Int(n) + 256); let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.stride))
        return pids.prefix(max(0, Int(got))).contains { pid in
            var b = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN)); return pid > 0 && proc_pidpath(pid, &b, UInt32(b.count)) > 0 && String(cString: b).hasSuffix(".app/Contents/MacOS/AgentHelperApp")
        }
    }

    /// This very command, as the agent has to type it: only the installed one is found by its name.
    static func command(_ app: URL?) -> String { app.map { "\"\($0.path)/Contents/MacOS/MacAgentHelper\"" } ?? "MacAgentHelper" }
    static let allow = "System Settings, General, Login Items & Extensions, App Background Activity: turn on Mac Agent Helper, and it starts by itself"
    /// What a set-up command says instead of “no reply”.
    static func why(_ p: Place, app: URL? = InstallCommand.ownApp()) -> Failure? {
        switch p {
        case .here: nil
        case .held: Failure(.appDown, "Mac Agent Helper is installed. macOS waits for the owner to let its helper start. Nothing was changed.", fix: "Ask the owner: \(allow).", retry: "safe")
        case .new(let isOpen): Failure(.appDown, "Mac Agent Helper is not installed on this Mac.\(isOpen ? " It is open on its first screen, which asks whether to install it." : "") Nothing was changed.", fix: "If the owner asked for it: \(command(app)) install --owner-said \"THEIR WORDS\"", retry: "safe")
        }
    }
}

/// `MacAgentHelper setup guide`: everything an agent that has never heard of the app needs, before it touches anything.
enum SetupGuideText {
    /// What each main choice needs. `asks`: a question only the person can answer. Without one the agent may choose, from what it finds on the Mac.
    struct Part { var field: String, asks: String?, look: String }
    static let parts: [Part] = [
        Part(field: "history.place", asks: "Should copies of your agents' chats be kept, and where: on each Mac separately, or all in one place on a NAS? Claude Code can delete a chat 30 days after its last use", look: "MacAgentHelper setup shows how many chats exist and since when; MacAgentHelper setup history.place shows where they can go. Say how much space is free. If yes, also set history.on=on. One place for every Mac is a network drive. A drive on one Mac takes copies from the other Macs only through MacAgentHelper carry. Each Mac has its own choice, so ask on each: MacAgentHelper setup set history.on=on history.place=PLACE --ask --on MAC, and the owner says yes once on that Mac"),
        Part(field: "macs.others", asks: "Do you work on other Macs that should show here too?", look: "MacAgentHelper peer-discover --owner-said \"THEIR WORDS\", then MacAgentHelper setup macs. The app has to be on the other Mac too: the owner puts it there from the set-up window"),
        Part(field: "history.every_h", asks: "How often: every hour, every 6 hours (as it is), once a day, or only when you ask?", look: "history.every_h=1, 6, 24, or 0 for only when asked. With 0, tell them a chat can be gone after 30 days unless they save before then"),
        Part(field: "notify.on", asks: "Should this Mac tell you when an agent waits for you?", look: "suggest it with MacAgentHelper setup set notify.on=on --ask. The owner says yes in the app, then macOS asks once"),
        Part(field: "history.data", asks: nil, look: "every chat is chosen already, and the file history, pictures and plans that Claude Code deletes after 30 days"),
        Part(field: "accounts.names", asks: nil, look: "MacAgentHelper setup accounts. Name them only if two look alike"),
        Part(field: "drives.watch", asks: nil, look: "MacAgentHelper setup drives. Keep all, unless a drive is plainly not theirs"),
        Part(field: "menubar.sections", asks: nil, look: "leave out what this Mac has none of"),
        Part(field: "prices.auto", asks: nil, look: "on reads two public price lists once a day"),
    ]
    /// What the app is for, in the order that matters, with the commands that go with it.
    static let purpose = [
        "Mac Agent Helper saves the agent history on the owner's Macs so you and they can review it later, alongside how it was used: which account, model, project and Mac, and how much room there was. It only carries information. It never runs or directs agents by itself.",
        "  History: MacAgentHelper find \"WORDS\" looks in chats, with --saved in the saved ones. MacAgentHelper usage --by account, model, project or mac. Nothing is saved until the owner chooses a place.",
        "  Macs: MacAgentHelper show, from any Mac, says how all of them are: load, space, network and which agents are at work.",
        "  Accounts: MacAgentHelper show usage says how much of each Claude, Codex and Antigravity limit is used, and when it resets.",
    ]
    /// Checked against Apple's documentation: nothing can do these for the person, and no setting of this app gets round them.
    static let macOS: [(when: String, click: String)] = [
        ("The helper is not allowed to run in the background", SetupStart.allow),
        ("The helper first looks for other Macs or a network drive", "Allow, in the question macOS shows. Later: System Settings, Privacy & Security, Local Network"),
        ("The helper first uses an external drive, a network drive, Desktop or Documents", "Allow, in the question macOS shows. Later: System Settings, Privacy & Security, Files & Folders"),
        ("Notifications are turned on", "Allow, in the question macOS shows. Later: System Settings, Notifications, Mac Agent Helper"),
        ("A choice names a Wi-Fi network or a Bluetooth device", "Allow, in the question macOS shows. Later: System Settings, Privacy & Security, Location Services or Bluetooth"),
        ("Another Mac does not let ssh in", "On that Mac: System Settings, General, Sharing, Remote Login"),
    ]
    static let undone = "MacAgentHelper setup undo puts the last change back, and MacAgentHelper setup history lists them. After setup done, the owner undoes them in Settings, Agents. Everything can also be chosen again in Settings, General, Set up again."
    static let notUndone = "Chats already saved stay where they are, and an app put on another Mac stays there: both have to be removed by hand. Deleting old versions or originals is for good, so only the owner can choose it. A question macOS has asked is changed only in System Settings."

    static func text(_ p: SetupStart.Place, app: URL? = InstallCommand.ownApp()) -> String {
        var l = purpose + [""]
        switch p {
        case .new(let isOpen):
            l += ["1. INSTALL. Not installed on this Mac yet.\(isOpen ? " It is open on its first screen, which offers to install it. This does the same, and that window then closes." : "")",
                  "   \(SetupStart.command(app)) install --owner-said \"THEIR WORDS\"",
                  "   The words are what the owner asked you, such as \"set this Mac up for me\". It copies the app to Applications, starts its helper and makes the command MacAgentHelper. No password is needed. If it fails, this Mac is as it was. Use ~/.local/bin/MacAgentHelper if your shell does not find it."]
        case .held: l += ["1. WAITING FOR THE OWNER. Installed, but macOS does not let the helper start yet.", "   Tell them: \(SetupStart.allow).", "   The app shows them one window with only that switch, and it goes on by itself once it is on. Never click it for them. MacAgentHelper setup answers as soon as the helper runs: until then, say that this waits for them, and look again."]
        case .here: l += ["1. INSTALLED."]
        }
        l += ["", "2. LOOK, before you ask. MacAgentHelper setup shows every choice, what was found on this Mac and what comes next. MacAgentHelper setup status says which question is open on the screen. Each step you name is shown to the owner: MacAgentHelper setup step \"Looking at the drives\"",
              "", "3. ASK the owner only these, all in one message, with what you found and what you would choose:"]
        l += parts.compactMap { p in p.asks.map { "   \(p.field)  \($0)\n      \(p.look)" } }
        l += ["", "4. CHOOSE the rest yourself. What is there already is fine unless this Mac says otherwise:"]
        l += parts.filter { $0.asks == nil }.map { "   \($0.field)  \($0.look)" }
        l += ["   Extras, only if the owner asks for them: MacAgentHelper setup awake keeps this Mac awake, MacAgentHelper setup vpn sends chosen sites through a VPN. Leave both as they are."]
        l += ["", "5. SAVE all of it at once: MacAgentHelper setup set FIELD=VALUE FIELD=VALUE --owner-said \"THEIR WORDS\"",
              "   Add --dry-run first to see what would change. One wrong value changes nothing. If this Mac refuses, use --ask in place of --owner-said: the owner sees the exact choices and says yes once.",
              "   Sharing chats between Macs is off until the owner turns it on, on each Mac. You cannot. If they ask for it, suggest it with --ask, and say first that chats are copied whole, with anything typed or pasted in them, and that turning it off leaves the copies already made. Over SSH, the owner's words do not count: run this on the Mac itself.",
              "", "6. UNDO. \(undone)", "   Cannot be undone: \(notUndone)",
              "", "7. ONLY THE OWNER, because macOS asks a person. When one is waiting, say which and where to click, and go on with the rest:"]
        l += macOS.map { "   \($0.when). \($0.click)." }
        l += ["   Also theirs: signing in to a tool, a VPN file, and what agents may do here (Settings, Agents). Full Disk Access is not needed.",
              "", "8. END with MacAgentHelper setup done. Then tell the owner in plain words, with no field names: what you chose and why, what you left as it was, what still waits for them and where to click, and that all of it can be changed in Settings, General, Set up again."]
        return l.joined(separator: "\n")
    }
    /// `MacAgentHelper setup guide`, with or without the app installed. Nil: another command.
    static func answer(_ argv: [String]) throws -> Answer? {
        guard var o = try? Options(argv), o.peek == "setup" else { return nil }
        _ = o.pop(); guard o.pop() == "guide" else { return nil }
        guard try !o.flag("help") else { return nil }; _ = try o.flag("json"); let id = o.take("id"); try o.finish()
        let p = SetupStart.place(); return Answer(req: id ?? "local", text: text(p))
    }
}
