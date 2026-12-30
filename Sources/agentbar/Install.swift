import Darwin
import Foundation
import HelperCore
import ServiceManagement

let installHelp = """
MacAgentHelper install --on NAME [--open] [--replace-newer] [--json]
MacAgentHelper install --owner-said "THEIR WORDS"    from a copy that was downloaded: installs that copy on this Mac, when none is installed. APP/Contents/MacOS/MacAgentHelper is the command in the copy
MacAgentHelper install [--json]    checks the app installed on this Mac and repairs its login job and command link. Nothing is restarted if all is well
In your own Terminal, add --owner. Sends the app installed on this Mac to another Mac and installs or updates it there. NAME is a Mac on the list or an SSH name.
It uses the SSH access you already have: ssh NAME must work without a password, and somebody must be signed in on that Mac.
  --open             also open the menu there. Without it, an update leaves the menu as it was
  --replace-newer    replace a newer version. Without it nothing newer is ever replaced
  --json             one line for each stage, see "Installing" in docs/CONTRACT.md
If installing fails, that Mac is put back as it was. Once installed, it is added to the list with chat sharing off.
If only adding it fails, the app stays installed and the command exits with an error. Run the same command again to add the Mac without reinstalling.
An agent needs Manage access and the owner's words: --owner-said "THEIR WORDS"
"""

/// `MacAgentHelper install`. The helper says whether this caller may, and the installer in the app does the work and tells what happens.
struct InstallCommand {
    struct Asked: Equatable { var on: String?, open = false, newer = false, json = false, said: String?, owner = false }
    typealias Ask = (String, Arguments) -> Answer

    static func parse(_ argv: [String]) throws -> Asked {
        var o = try Options(argv); _ = o.pop(); var a = Asked()
        a.json = try o.flag("json"); a.open = try o.flag("open"); a.newer = try o.flag("replace-newer"); a.owner = try o.flag("owner"); a.said = o.take("owner-said")
        a.on = o.take("on"); try o.finish()
        guard let on = a.on else {
            guard !a.newer else { throw usage("Name the other Mac. Nothing was done.", "MacAgentHelper install --on NAME") }
            try refuseSecrets(a.said); return a
        }
        guard on.wholeMatch(of: #/[A-Za-z0-9_][A-Za-z0-9_.@-]*/#) != nil, on.utf8.count <= 128 else { throw usage("That is not an SSH name. Nothing was sent.", "Use the name you type after ssh.") }
        try refuseSecrets(a.said); return a
    }

    /// The exit code, once everything has been said on standard output. Throws what the helper refused before anything was sent.
    static func run(_ argv: [String], app: URL? = ownApp(), installed: [URL] = places, ask: Ask? = nil, start: ([String]) throws -> Int32 = Self.start) throws -> Int32 {
        let a = try parse(argv)
        guard let app, FileManager.default.isReadableFile(atPath: app.appending(path: script).path) else { throw Failure(.notMet, "This MacAgentHelper is not inside an app that can be sent. Nothing was sent.", fix: "Use ~/.local/bin/MacAgentHelper, or update Mac Agent Helper first.") }
        guard let on = a.on else {
            // Only the installed copy, which replaces nothing. A person installs another one by opening it.
            if !installed.contains(where: { $0.resolvingSymlinksInPath().path == app.path }) {
                // Replacing an installed app is asked of its helper, and that needs --on. A first install has no helper to ask: the owner's words are the reason, and nobody here could check the owner flag.
                guard !installed.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) else { throw Failure(.ownerOnly, "Mac Agent Helper is installed on this Mac already, and this is another copy. Nothing was changed.", fix: "To update it, ask the owner to open this copy.") }
                guard let said = a.said, !Text.safe(said).isEmpty else { throw Failure(.ownerOnly, "This copy is not installed yet. Nothing was changed.", fix: "If the owner asked for it, add --owner-said with their words. Or they open the app and choose Install.") }
                return try start([app.appending(path: "Contents/Resources/install/deploy.sh").path, app.path, "yes"] + (a.json ? ["--json"] : []))
            }
            return try start([app.appending(path: "Contents/Resources/install/deploy.sh").path, app.path, a.open ? "yes" : "no"] + (a.json ? ["--json"] : []))
        }
        // What is installed here goes, never a build that somebody runs from elsewhere.
        guard installed.contains(where: { $0.resolvingSymlinksInPath().path == app.path }) else { throw Failure(.notMet, "This copy of MacAgentHelper is not in the installed app. Nothing was sent.", fix: "Use ~/.local/bin/MacAgentHelper, or update Mac Agent Helper first.") }
        let ask = try ask ?? asker(owner: a.owner)
        var args: Arguments = ["on": .string(on)]; args["owner_said"] = a.said.map(JSONValue.string); if a.newer { args["replace_newer"] = true }
        let may = ask("install", args)
        if let e = may.error { throw e }
        guard may.data?["allowed"]?.bool == true else { throw Failure(.failed, "The helper did not say that this is allowed. Nothing was sent.", fix: "Update Mac Agent Helper on this Mac first.") }

        // A Mac on the list can have several SSH names, best first.
        let config = ask("config", [:]).data, hosts = names(of: on, in: config)
        let code = try start([app.appending(path: script).path, app.path, hosts[0], a.open ? "yes" : "auto", "--mac", on] + hosts.dropFirst().flatMap { ["--also", $0] } + (uuid(of: on, in: config).map { ["--id", $0] } ?? [])
                             + (a.json ? ["--json"] : []) + (a.newer ? ["--replace-newer"] : []))
        guard code == 0 else { return code }
        args["installed"] = true; args["replace_newer"] = nil
        let added = ask("install", args)
        if !a.json { say(added.error.map { "The app is installed on \(on), but it was not added to the list. \($0.message)" + ($0.fix.map { "\nFix: \($0)" } ?? "") } ?? added.human) }
        else if let e = added.error { say(line(on, e)) }
        return added.error == nil ? 0 : ErrorCode.peerDown.exit
    }
    static let script = "Contents/Resources/install/send.sh"

    static func names(of on: String, in config: JSONValue?) -> [String] {
        guard case .array(let peers)? = config?["peers"], let p = peers.first(where: { $0["id"]?.string == on }), case .array(let h)? = p["hosts"] else { return [on] }
        let all = h.compactMap(\.string); return all.isEmpty ? [on] : all
    }
    /// The Mac that was put on the list under this name. Its SSH names may lead to another one by now.
    static func uuid(of on: String, in config: JSONValue?) -> String? {
        guard case .array(let peers)? = config?["peers"] else { return nil }; return peers.first { $0["id"]?.string == on }?["uuid"]?.string
    }
    /// After a finished install, in the installer's own form.
    static func line(_ mac: String, _ e: Failure) -> String {
        let o: JSONValue = .object(["schema": "agentbar-install/1", "mac": .string(mac), "stage": "add", "state": "failed", "ms": 0, "text": "", "error": .string("Installed, but not added to the list. " + e.message), "fix": .string(e.fix ?? "MacAgentHelper setup"), "reason": "other"])
        return (try? String(decoding: Wire.encoder().encode(o), as: UTF8.self)) ?? ""
    }
    private static func say(_ s: String) { print(s); fflush(stdout) }
    private static func asker(owner: Bool) throws -> Ask {
        var caller = callerFrom(ProcessInfo.processInfo.environment)
        if owner {
            guard caller.agent == "unknown" else { throw Failure(.ownerOnly, "The owner flag is for the owner's terminal. Nothing was sent.", fix: "Ask the owner to run this.") }
            caller.agent = "owner"
        }
        return { verb, args in
            var a = args; a["timeout_s"] = 30; if owner { a["owner"] = true }
            return Command(request: Request(verb: verb, args: a, caller: caller), json: false, requireLive: true).run()
        }
    }
    static let places = [URL(fileURLWithPath: "/Applications"), FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications")]
        .flatMap { f in ["Mac Agent Helper.app", "Agent Helper.app"].map { f.appending(path: $0) } }
    /// The app this very command belongs to, through the link in ~/.local/bin.
    static func ownApp() -> URL? {
        guard let me = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let app = me.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return app.pathExtension == "app" ? app : nil
    }
    /// The installer writes its own lines straight to where this command writes.
    static func start(_ words: [String]) throws -> Int32 {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-f"] + words; p.standardInput = FileHandle.nullDevice
        let end = ProgramEnd(p); try p.run(); return end.code().flatMap { $0 < 0 ? nil : $0 } ?? ErrorCode.failed.exit
    }

    /// For the installer: what macOS says about the login job that is there now. It only asks.
    static func loginItem() -> String {
        let plist = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents/com.agenthelper.helper.plist")
        switch SMAppService.statusForLegacyPlist(at: plist) { case .enabled: return "on"; case .requiresApproval: return "held"; default: return "off" }
    }
}
