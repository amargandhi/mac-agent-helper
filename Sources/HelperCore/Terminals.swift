import AppKit
import CoreServices
import Foundation
import Synchronization
import UniformTypeIdentifiers

public struct TerminalApp: Codable, Sendable, Hashable, Identifiable {
    public var id: String            // bundle id
    public var word: String          // the value of the `terminal` setting: "ghostty", or the bundle id of one not listed here
    public var title: String, path: String
    public var days: Int             // days it was used in the last 60, from Spotlight
    public init(id: String, word: String, title: String, path: String, days: Int = 0) { self.id = id; self.word = word; self.title = title; self.path = path; self.days = days }
}

/// The terminals on this Mac, and how each is asked to run one file. None of these ways needs Automation permission.
public enum Terminals {
    static let known = ["com.apple.Terminal": "terminal", "com.mitchellh.ghostty": "ghostty", "com.googlecode.iterm2": "iterm", "dev.warp.Warp-Stable": "warp", "com.github.wez.wezterm": "wezterm", "net.kovidgoyal.kitty": "kitty"]
    public static let places = ["/System/Applications/Utilities", "/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications"]

    /// Every app that says it runs shell scripts or commands (role Shell), most used first. Takes some milliseconds: keep it off the main thread.
    public static func installed(in places: [String] = places, days: (String) -> Int = days) -> [TerminalApp] {
        var out: [String: TerminalApp] = [:]
        for d in places { for n in (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? [] where n.hasSuffix(".app") {
            let path = d + "/" + n
            guard let i = NSDictionary(contentsOfFile: path + "/Contents/Info.plist") as? [String: Any], let id = i["CFBundleIdentifier"] as? String, out[id] == nil, known[id] != nil || runsScripts(i), OpenAccount.isHost(id) else { continue }
            out[id] = TerminalApp(id: id, word: known[id] ?? id, title: Text.safe(String(n.dropLast(4)), max: 30), path: path, days: days(path))
        } }
        return out.values.sorted { ($0.days, $0.id == "com.apple.Terminal" ? 1 : 0, $1.title) > ($1.days, $1.id == "com.apple.Terminal" ? 1 : 0, $0.title) }
    }
    /// Keep the app named in the menu and the one we open in the same order.
    /// Look up only installed terminals, at most once a minute, off the main thread.
    public static func found() -> [TerminalApp] {
        kept.withLock { k in
            if let k, Date().timeIntervalSince(k.at) < 60 { return k.all }
            let all = installed()
            let handlers = [UTType(filenameExtension: "command"), .shellScript].compactMap { type -> String? in
                guard let type, let url = NSWorkspace.shared.urlForApplication(toOpen: type) else { return nil }
                return Bundle(url: url)?.bundleIdentifier
            }
            var running: [String: Date] = [:]
            for app in all {
                running[app.id] = NSRunningApplication.runningApplications(withBundleIdentifier: app.id)
                    .filter { !$0.isTerminated }.map { $0.launchDate ?? .distantFuture }.min()
            }
            let ordered = preferred(all, handlers: handlers, runningSince: running)
            k = (Date(), ordered)
            return ordered
        }
    }

    /// Terminal is macOS's built-in handler for .command even on Macs where
    /// it is never used. Only a different terminal signals a preference here.
    static func preferred(_ all: [TerminalApp], handlers: [String], runningSince: [String: Date]) -> [TerminalApp] {
        let handler = handlers.first { id in id != "com.apple.Terminal" && all.contains { $0.id == id } }
        // Stable order retains Spotlight days for ties and when nothing is running.
        return all.sorted { a, b in
            if let handler, a.id != b.id, a.id == handler || b.id == handler { return a.id == handler }
            guard let start = runningSince[a.id] else { return false }
            guard let other = runningSince[b.id] else { return true }
            return start < other
        }
    }
    private static let kept = Mutex<(at: Date, all: [TerminalApp])?>(nil)
    static func runsScripts(_ i: [String: Any]) -> Bool {
        (i["CFBundleDocumentTypes"] as? [[String: Any]] ?? []).contains { t in
            t["CFBundleTypeRole"] as? String == "Shell" && (!Set(t["LSItemContentTypes"] as? [String] ?? []).isDisjoint(with: ["com.apple.terminal.shell-script", "public.unix-executable", "public.shell-script"]) || (t["CFBundleTypeExtensions"] as? [String] ?? []).contains("command"))
        }
    }
    /// Days of use that Spotlight already keeps for each app. Nothing else is looked at.
    public static func days(_ path: String) -> Int {
        guard let m = MDItemCreate(nil, path as CFString), let d = MDItemCopyAttribute(m, "kMDItemUsedDates" as CFString) as? [Date] else { return 0 }
        let from = Date().addingTimeInterval(-60 * 86400); return d.filter { $0 > from }.count
    }
    /// A manual choice always wins over automatic ordering.
    public static func pick(_ choice: String?, from all: [TerminalApp]) -> TerminalApp? {
        all.first { $0.word == choice } ?? all.first
    }

    /// What to give /usr/bin/open.
    /// - Ghostty asks "Allow Ghostty to execute" for an opened file. Its documented way to pass a command is `open -na … --args -e`, which starts its own window and leaves when that closes.
    /// - WezTerm (`start -- PROG`) and kitty (`--single-instance PROG`) join a copy that is already running.
    /// - Terminal, iTerm, Warp and any other open a .command file. iTerm asks "OK to run" until told to remember the answer.
    public static func arguments(_ t: TerminalApp, file: String) -> [String] {
        switch t.word {
        case "ghostty": ["-n", "-a", t.path, "--args", "--window-save-state=never", "-e", file]
        case "wezterm": ["-n", "-a", t.path, "--args", "start", "--", file]
        case "kitty": ["-n", "-a", t.path, "--args", "--single-instance", file]
        default: ["-a", t.path, file]
        }
    }
}

/// The makers' own apps. Each keeps its own sign-in, so opening one never changes its account.
public struct AccountApp: Sendable, Hashable, Identifiable {
    public var id: String, title: String, path: String, note: Note?
    static let ids: [(id: String, word: String, title: String, for: Set<Provider>)] = [
        ("com.anthropic.claudefordesktop", "claude", "Claude", [.claude]), ("com.openai.codex", "codex", "Codex", [.codex]),
        ("com.google.antigravity", "antigravity", "Antigravity", [.antigravity]), ("com.t3tools.t3code", "t3", "T3 Code", [.claude, .codex])]

    public static func all(for p: Provider, on place: OpenPlace?, find: (String) -> String? = path) -> [AccountApp] {
        ids.filter { $0.for.contains(p) }.compactMap { a in find(a.id).map { AccountApp(id: a.word, title: a.title, path: $0, note: note(a.word, place)) } }
    }
    public static func path(_ id: String) -> String? { (LSCopyApplicationURLsForBundleIdentifier(id as CFString, nil)?.takeRetainedValue() as? [URL])?.first?.path }

    /// What is worth saying beside the app. The words are the caller's, in its own language.
    public enum Note: String, Sendable { case otherAccount }
    /// Nothing where nothing useful is known, and nothing when it is the same account.
    static func note(_ app: String, _ p: OpenPlace?) -> Note? {
        switch app {
        case "codex": p.map { $0.host == nil && $0.folder == nil } == true ? nil : .otherAccount
        case "t3": .otherAccount
        default: nil
        }
    }
    /// The same in full for a command's answer, which is in English everywhere: what is known about the account in the app, and never more.
    public func said(_ p: OpenPlace?) -> String {
        switch id {
        case "codex":      // OpenAI documents one saved login for ~/.codex; which account the app shows is still its own business.
            if let p, p.host == nil, p.folder == nil { return "Normally the same account as this" }
            if let n = p?.normal { return "Normally on “\(Text.safe(n, max: 40))”, not this account" }
            return "Keeps its own sign-in. This account may not be the one in it"
        case "t3": return "Has its own accounts. Choose this one there"
        default: return "Keeps its own sign-in. Its account is not known here"
        }
    }
    /// The app of this short name on this Mac.
    public static func here(_ word: String) -> AccountApp? { ids.first { $0.word == word }.flatMap { a in path(a.id).map { AccountApp(id: a.word, title: a.title, path: $0, note: nil) } } }
    public func open() async throws {
        let r = await Shell.run("/usr/bin/open", ["-a", path], timeout: 20)
        guard r.ok else { throw Failure(.failed, "\(title) did not open: “\(Text.safe(r.err, max: 120))”.") }
    }
}
