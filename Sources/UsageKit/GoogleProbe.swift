import Foundation
import HelperCore

/// Antigravity's own command says who is signed in and how much is left. It is the only thing asked: where Antigravity and the Gemini command keep their sign-ins is not looked at.
struct GoogleProbe: UsageProbe {
    let tools: [String], app: Bool, proxy: ProxyConfig
    var provider: Provider { .antigravity }
    var slot: String { Self.slot }
    /// As often as its limits are usually asked for, which says who it is as well. Every five minutes it was the dearest thing this app started: 0.14 s of processor time, 288 times a day.
    var holds: TimeInterval { 870 }
    static let slot = "antigravity:default", source = "agy usage"
    static let askTool = "Antigravity usage unknown. Run agy usage in Terminal.", askApp = "Antigravity usage unknown. Check usage in Antigravity."
    static let signedOut = "Antigravity is signed out on this Mac.", noAnswer = "Antigravity did not answer in time."
    private static let unconfirmed = "Antigravity could not confirm the account. Run agy login --status in Terminal."
    /// The only two things this ever runs. The first says who is signed in and never starts a sign-in.
    static let isSignedIn = ["login", "--status"], usage = ["usage", "--json"]
    init(tool: String?, app: Bool? = nil, proxy: ProxyConfig) { self.init(tools: tool.map { [$0] } ?? [], app: app, proxy: proxy) }
    init(tools: [String] = Provider.antigravity.commands(), app: Bool? = nil, proxy: ProxyConfig) {
        self.tools = tools; self.proxy = proxy
        self.app = app ?? ["/Applications/Antigravity.app", NSHomeDirectory() + "/Applications/Antigravity.app"].contains { FileManager.default.fileExists(atPath: $0) }
    }

    func read(_ ask: Ask) async -> ProbeResult {
        guard !tools.isEmpty else { return .init(signIn: .signedOut(why: app ? Self.askApp : "Antigravity is not installed on this Mac.", worthShowing: app), limits: .notAsked) }
        return await Blocking.run {
            var best: ProbeResult?
            for t in tools {
                let r = readNow(t, ask); if case .account = r.signIn { return r }
                // One that gave figures without a name is worth more than one that gave neither.
                if case .read = r.limits { return r }; best = best ?? r
            }
            return best!
        }
    }
    private func readNow(_ tool: String, _ ask: Ask) -> ProbeResult {
        // A check must not start an update either.
        let env = ChildSettings.environment(["AGY_CLI_DISABLE_AUTO_UPDATE": "true"], app: .antigravity, proxy: proxy)
        return Self.readNow(ask) { args, timeout in
            try Capture.answer(tool, args, env: env, cwd: ChildSettings.folder, timeout: timeout)
        }
    }

    static func readNow(_ ask: Ask, answer: ([String], TimeInterval) throws -> (text: Data, code: Int32?)) -> ProbeResult {
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        let status: (text: Data, code: Int32?)
        do { status = try answer(isSignedIn, 10) }
        catch { return .init(signIn: .couldNotCheck(noAnswer), limits: .notAsked) }

        guard let code = status.code else { return .init(signIn: .couldNotCheck(noAnswer), limits: .notAsked) }
        guard let text = String(data: status.text, encoding: .utf8) else { return .init(signIn: .couldNotCheck(unconfirmed), limits: .notAsked) }
        if code != 0, text.contains("Signed in as ") { return .init(signIn: .couldNotCheck(unconfirmed), limits: .notAsked) }
        let signIn: SignIn
        switch code {
        case 0:
            if let address = email(text) { signIn = .account(Identity(provider: .antigravity, email: address)) }
            else if !text.contains("@"), text.hasPrefix("Signed in") { signIn = .unnamed(why: askTool) }
            else { return .init(signIn: .couldNotCheck(unconfirmed), limits: .notAsked) }
        case 1: return .init(signIn: .signedOut(why: signedOut, worthShowing: false), limits: .notAsked)
        case 2:
            // Before 1.5.28 the command refuses the question. Its figures stay with this Mac.
            signIn = .unnamed(why: askTool)
        default: return .init(signIn: .couldNotCheck(unconfirmed), limits: .notAsked)
        }
        let id = if case .account(let who) = signIn { who.id } else { slot }
        guard ask.due(id) else { return .init(signIn: signIn, limits: .notAsked) }

        let usageReply: (text: Data, code: Int32?)
        do { usageReply = try answer(usage, 20) }
        catch { return .init(signIn: signIn, limits: .failed(noAnswer)) }
        guard usageReply.code == 0 else { return .init(signIn: signIn, limits: .failed(usageReply.code == nil ? noAnswer : askTool)) }
        guard let reply = GoogleLimits.reply(usageReply.text) else { return .init(signIn: signIn, limits: .failed(askTool)) }
        var windows = reply.windows
        // Older versions also said nothing was left when they did not know.
        if code == 2 { for i in windows.indices where windows[i].usedPercent == 100 { windows[i].usedPercent = nil } }
        guard !windows.isEmpty, code != 2 || windows.contains(where: { $0.usedPercent != nil }) else {
            return .init(signIn: signIn, limits: .unavailable(askTool))
        }
        if case .account(let who) = signIn, let address = who.email {
            // A reply without an owner needs matching status on both sides. Share the original time budget.
            var owner = reply.email
            if owner == nil {
                let left = deadline - ProcessInfo.processInfo.systemUptime
                if left > 0, let check = try? answer(isSignedIn, min(left, 10)), check.code == 0,
                   let text = String(data: check.text, encoding: .utf8) { owner = email(text) }
            }
            guard owner?.lowercased() == address.lowercased() else {
                return .init(signIn: .couldNotCheck(unconfirmed), limits: .failed(askTool))
            }
        }
        return .init(signIn: signIn, limits: .read(windows, source: source))
    }

    /// Only a single sign-in statement can name an account.
    static func email(_ s: String) -> String? {
        let line = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.utf8.count <= 512 else { return nil }
        return line.wholeMatch(of: #/Signed in as ([a-zA-Z0-9._%+\-]{1,100}@[a-zA-Z0-9\-]+(?:\.[a-zA-Z0-9\-]+)+)(?: \([^@()\r\n]+\))?\.?/#).map { String($0.1) }
    }
}

/// The maker names the two amounts (what is left, as a share or as a count) and says each is left out when not known. The other names are not documented,
/// so only the amounts are relied on, and a limit whose own name is not found is numbered.
enum GoogleLimits {
    static func windows(_ data: Data) -> [LimitWindow] {
        reply(data)?.windows ?? []
    }

    /// Only look inside the usage payload. An error or a different command can also contain amounts.
    static func reply(_ data: Data) -> (windows: [LimitWindow], email: String?)? {
        guard let top = try? JSONSerialization.jsonObject(with: data) else { return nil }
        var payload = top, owner: String?
        if let root = top as? [String: Any] {
            var fields = [root]
            if let command = root["command"] {
                guard let command = command as? [String: Any], command["name"] as? String == "usage",
                      let body = command["data"] as? [String: Any] else { return nil }
                fields += [command, body]; payload = body
            }
            for box in fields {
                guard successful(box) else { return nil }
                let account = box["account"] as? [String: Any]
                let address = account == nil ? box["account"] : account?["email"]
                for field in [box["email"], box["account_email"], address].compactMap({ $0 }) {
                    guard let email = field as? String, !email.isEmpty, owner == nil || owner == email.lowercased() else { return nil }
                    owner = email.lowercased()
                }
            }
            if let groups = (payload as? [String: Any])?["groups"] {
                guard let groups = groups as? [[String: Any]] else { return nil }
                if groups.contains(where: { $0["buckets"] != nil }) {
                    guard let windows = pools(groups) else { return nil }
                    return (windows, owner)
                }
                payload = groups
            }
        }
        var out: [LimitWindow] = []; walk(payload, group: nil, depth: 0, &out); return (out, owner)
    }
    private static func successful(_ box: [String: Any]) -> Bool {
        (box["error"] == nil || box["error"] is NSNull) &&
        (box["status"] == nil || box["status"] as? String == "SUCCESS") &&
        (box["success"] == nil || box["success"] as? Bool == true)
    }

    /// A broken bucket must not fall through to the older, unnamed format.
    private static func pools(_ groups: [[String: Any]]) -> [LimitWindow]? {
        var out: [LimitWindow] = []
        guard groups.count <= 8 else { return nil }
        for g in groups {
            guard successful(g), let buckets = g["buckets"] as? [[String: Any]], !buckets.isEmpty, buckets.count <= 8 else { return nil }
            for b in buckets {
                guard successful(b), let span = b["window"] as? String, let (id, title, seconds) = ["weekly": ("week", "Week", 604_800.0), "5h": ("5h", "5 hours", 18_000)][span] else { return nil }
                let name = (g["name"] ?? g["display_name"]) as? String, isGoogle = (b["id"] as? String)?.hasPrefix("gemini-") ?? (name?.hasPrefix("Gemini") == true)
                var w = LimitWindow(id: id, title: title, usedPercent: b["disabled"] as? Bool == true ? nil : bucketShare(b["remaining_fraction"]).map { ((1 - $0) * 1000).rounded() / 10 },
                                    resetsAt: date(b["reset_time"]).flatMap { $0.timeIntervalSince1970 > 1_600_000_000 ? $0 : nil }, durationSeconds: seconds)
                if !isGoogle {
                    guard let n = name.map({ Text.safe($0.replacing(#/ [Mm]odels$/#, with: ""), max: 40) }), !n.isEmpty else { return nil }
                    w.id += "-" + (n.lowercased().contains("claude") ? "claude" : Text.shortHash(n)); w.title += ", " + n; w.extra = true
                }
                guard !out.contains(where: { $0.id == w.id }) else { return nil }; out.append(w)
            }
        }
        guard out.contains(where: { $0.usedPercent != nil }) else { return nil }
        // The shorter one first, Google's own before the others.
        return out.enumerated().sorted { ($0.element.extra == true ? 1 : 0, $0.element.durationSeconds!, $0.offset) < ($1.element.extra == true ? 1 : 0, $1.element.durationSeconds!, $1.offset) }.map(\.element)
    }
    private static func walk(_ v: Any, group: String?, depth: Int, _ out: inout [LimitWindow]) {
        guard depth < 8, out.count < 24 else { return }
        if let a = v as? [Any] { for x in a.prefix(100) { walk(x, group: group, depth: depth + 1, &out) }; return }
        guard let o = v as? [String: Any], successful(o), o["disabled"] as? Bool != true else { return }
        let name = ["display_name", "name", "title", "label", "limit", "window"].lazy.compactMap { o[$0] as? String }.map { Text.safe($0, max: 40) }.first { !$0.isEmpty }
        let left = share(o["remaining_fraction"]), count = number(o["remaining_amount"])
        if left != nil || count != nil {
            let own = ["model_group", "group"].lazy.compactMap { o[$0] as? String }.map { Text.safe($0, max: 40) }.first { !$0.isEmpty } ?? group
            var title = [own, name].compactMap { $0 }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ", ")
            if title.isEmpty { title = "Limit \(out.count + 1)" }
            var id = Text.shortHash(title); if out.contains(where: { $0.id == id }) { id += "-\(out.count + 1)" }
            // A count without its maximum is no percentage.
            if left == nil, let count { title += ": \(count.formatted(.number.locale(Locale(identifier: "en_GB")).precision(.fractionLength(0...1)))) left" }
            out.append(.init(id: id, title: title, usedPercent: left.map { ((1 - $0) * 1000).rounded() / 10 }, resetsAt: ["reset_time", "resets_at", "reset_at"].lazy.compactMap { date(o[$0]) }.first, durationSeconds: nil))
            return
        }
        for k in ["groups", "limits", "windows"] { if let child = o[k] { walk(child, group: name ?? group, depth: depth + 1, &out) } }
    }
    private static func number(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite, n.doubleValue >= 0 else { return nil }; return n.doubleValue
    }
    // agy can report slightly more than a full bucket (observed 1.00832).
    // Cap a small overfill at full. Still reject malformed values and unknown formats.
    private static func bucketShare(_ v: Any?) -> Double? {
        guard let remaining = number(v), remaining <= 1.01 else { return nil }
        return min(1, remaining)
    }
    private static func share(_ v: Any?) -> Double? { number(v).flatMap { $0 <= 1 ? $0 : nil } }
    private static func date(_ v: Any?) -> Date? {
        if let s = v as? String { return (try? Date(s, strategy: .iso8601)) ?? (try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) }
        return number(v).flatMap { $0 > 1_600_000_000 && $0 < 5_000_000_000 ? Date(timeIntervalSince1970: $0) : nil }
    }
}
