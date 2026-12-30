import Foundation
import HelperCore

enum StartupHook {
    /// What the two start entries run. The word after it says which tool that entry is for. Without one, nothing is known of who asks.
    static func isAsked(_ argv: [String]) -> Bool { argv.starts(with: ["show", "--hook"]) && (argv.count == 2 || argv.count == 3 && ["claude", "codex", "none"].contains(argv[2])) }
    static func tool(_ argv: [String]) -> Provider? { argv.count == 3 ? Provider(rawValue: argv[2]) : nil }
    static func run(_ tool: Provider?) {
        // Started inside a Claude session, Codex has that session's settings too. They say nothing about Codex.
        let session = session(of: tool)
        let request = Request(verb: "snapshot", args: ["scope": "me"].merging(session) { a, _ in a },
                              caller: callerFrom(ProcessInfo.processInfo.environment))
        guard let answer = try? Transport().send(request, as: MacSnapshot.self, timeout: 1), answer.answer.error == nil,
              let mac = answer.data ?? answer.answer.data.flatMap({ try? Wire.decode(MacSnapshot.self, from: $0) }),
              let text = line(mac, account: session["session_account"]?.string, now: Date()) else { return }
        print(CalledAs.isEarlier() ? CalledAs.earlier(text) : text)       // a hook from before checks the line for the earlier name
    }

    /// Which account this Claude session says it uses, so its tokens can go to the right one: the desktop app has a sign-in of
    /// its own. Four settings are read, each by its exact name. The email stays in this process; only the account's id,
    /// a short hash, is sent. The names are not documented, so a missing one means not known and nothing is said about it.
    static func session(of tool: Provider?, _ read: (String) -> String? = { getenv($0).map { String(cString: $0) } }) -> Arguments { tool == .claude ? session(read) : [:] }
    static func session(_ read: (String) -> String? = { getenv($0).map { String(cString: $0) } }) -> Arguments {
        guard let id = read("CLAUDE_CODE_SESSION_ID"), safeID(id), let email = read("CLAUDE_CODE_USER_EMAIL"), email.contains("@"),
              let organisation = read("CLAUDE_CODE_ORGANIZATION_UUID"), !organisation.isEmpty else { return [:] }
        var a: Arguments = ["session": .string(id), "session_account": .string("claude/" + Text.shortHash("\(email)|\(organisation)"))]
        if let entry = read("CLAUDE_CODE_ENTRYPOINT").map({ Text.safe($0, max: 40) }), !entry.isEmpty { a["session_entry"] = .string(entry) }
        return a
    }

    // Fixed words only: hook.sh checks the whole line against the same list. An ordinary day says nothing.
    static func line(_ mac: MacSnapshot, account: String? = nil, now: Date) -> String? {
        guard mac.state == .live, abs(now.timeIntervalSince(mac.takenAt)) <= 90 else { return nil }
        var parts = [String]()
        if (mac.drives.startupDisk?.knownSpare ?? 1) <= 0 { parts.append("low disk space") }
        if let word = stop(mac) { parts.append(word) }
        if mac.proxy?.state == .failed { parts.append("VPN failed") }
        // Only this session's own account. Another one, or not knowing which, is not a reason to interrupt.
        let limit = mac.accounts.contains { $0.id == account && atRisk($0, now) }
        guard !parts.isEmpty else { return limit ? "Mac Agent Helper · check account limits · MacAgentHelper show usage" : nil }
        return "Mac Agent Helper · " + ((limit ? ["check account limits"] : []) + parts).joined(separator: " · ") + " · run MacAgentHelper show"
    }
    /// What makes the answer no, by its own name. The disk has a word of its own above.
    private static func stop(_ mac: MacSnapshot) -> String? {
        if mac.host?.isOverloaded == true { return "Mac overloaded" }
        let ready = mac.readiness; guard ready.answer == .no else { return nil }
        for r in ready.reasons where r.what != "disk_space" {
            switch r.what { case "offline": return "Mac offline"; case "heat": return "Mac too hot"; case "battery": return "low battery"; case "limits": return "macOS limits near"; default: continue }
        }
        // From a version whose reason has no word here: no is still told.
        return ready.reasons.contains { $0.what != "disk_space" } ? "Mac unavailable" : nil
    }
    private static func atRisk(_ a: AccountUsage, _ now: Date) -> Bool {
        guard a.limits.state == .live else { return false }
        return a.ordinaryUsageAllowed == false || (a.limits.value ?? []).contains { w in
            guard !w.resetPassed(at: now) else { return false }
            let ends = a.forecasts.filter { $0.windowID == w.id }.compactMap(\.earliest).min()
            return (w.usedPercent ?? 0) >= 95 || ends.map { $0 > now && $0 < w.resetsAt ?? .distantFuture } == true
        }
    }
}
