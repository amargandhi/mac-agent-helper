import Foundation
import HelperCore

/// One signed-in Claude Code. configDir nil is the normal ~/.claude sign-in.
struct ClaudeProbe: UsageProbe {
    let configDir: String?
    let tool: String?
    let proxy: ProxyConfig
    var provider: Provider { .claude }
    var slot: String { "claude:" + (configDir ?? "default") }

    private var environment: [String: String] { ChildSettings.environment(configDir.map { ["CLAUDE_CONFIG_DIR": $0] } ?? [:], app: .claude, proxy: proxy) }
    private static let quiet = ["--output-format", "stream-json", "--verbose", "--no-session-persistence", "--strict-mcp-config", "--setting-sources", ""]

    /// Claude Code notes the account it is signed in to in this file, next to its settings. Only the date is looked at.
    var mark: String? { "\(tool ?? "") \(Self.date((configDir ?? NSHomeDirectory()) + "/.claude.json"))" }

    func read(_ ask: Ask) async -> ProbeResult {
        guard let tool else { return .init(signIn: .signedOut(why: "Claude Code is not installed on this Mac.", worthShowing: false), limits: .notAsked) }
        let me = self
        return await Blocking.run { me.readNow(tool, ask) }
    }

    private func readNow(_ tool: String, _ ask: Ask) -> ProbeResult {
        // Only who is signed in: the short command costs less than half as much.
        if let last = ask.last, !ask.due(last) {
            let signIn = signedIn(tool)
            guard case .account(let who) = signIn, who.id != last, ask.due(who.id) else { return .init(signIn: signIn, limits: .notAsked) }
        }
        return limits(tool, ask)
    }

    private func signedIn(_ tool: String) -> SignIn {
        do {
            // Printed over several lines, so it is read whole, not line by line.
            let (text, code) = try Capture.answer(tool, ["auth", "status", "--json"], env: environment, cwd: ChildSettings.folder, timeout: 15)
            guard let o = try? JSONSerialization.jsonObject(with: text) as? [String: Any] else { return .couldNotCheck(Self.noAnswer) }
            let who = Self.signIn(o); if case .account = who, code != 0 { return .couldNotCheck(Self.noAnswer) }     // it says one thing and ends as if signed out
            return who
        } catch { return .couldNotCheck("Claude Code did not answer when asked which account is signed in.") }
    }

    static func signIn(_ o: [String: Any]) -> SignIn {
        guard let yes = o["loggedIn"] as? Bool else { return .couldNotCheck("Claude Code did not say whether it is signed in.") }
        guard yes else { return .signedOut(why: "Claude is signed out on this Mac.", worthShowing: false) }
        let who = Identity(provider: .claude, email: o["email"] as? String, organisationID: o["orgId"] as? String, organisation: (o["orgName"] as? String).map { Text.safe($0) }, plan: plan(o))
        return who.isKnown ? .account(who) : .unnamed(why: o["authMethod"] as? String == "claude.ai" ? "Claude Code is signed in here, but does not say to which account." : "Claude Code is signed in here with a key or another service, so it has no account limits to show.")
    }

    /// Max 20x became Ultra in October 2026. Max 5x kept its name. A bare
    /// "max" or a missing five-hour window cannot tell these plans apart.
    static func plan(_ fields: [String: Any], fallback: String? = nil) -> String? {
        let raw = (fields["subscription_type"] ?? fields["subscriptionType"]) as? String
        let name = raw.map { Text.safe($0, max: 30) }.flatMap { $0.isEmpty ? nil : $0 }
        let tier = (fields["plan_tier"] ?? fields["planTier"] ?? fields["rate_limit_tier"] ?? fields["rateLimitTier"]) as? String
        func code(_ value: String?) -> String {
            (value ?? "").lowercased().replacingOccurrences(of: "×", with: "x").filter { $0.isLetter || $0.isNumber }
        }
        func specific(_ value: String?) -> String? {
            switch code(value) {
            case "ultra", "claudeultra", "max20", "max20x", "claudemax20x", "claudemax20xsubscription", "defaultclaudemax20x": "ultra"
            case "max5", "max5x", "claudemax5x", "claudemax5xsubscription", "defaultclaudemax5x": "max_5x"
            default: nil
            }
        }
        if let known = specific(name) { return known }
        guard name == nil || ["max", "claudemax", "maxplan", "claudemaxsubscription"].contains(code(name)) else { return name }
        if let current = specific(tier) ?? specific(fallback) { return current }
        return name == nil ? fallback : "max"
    }

    /// One program answers both questions: who is signed in, and how much is used. Only these two control requests are ever sent.
    /// A question for the model would cost the owner, so when this way does not work there is no other.
    private func limits(_ tool: String, _ ask: Ask) -> ProbeResult {
        var signIn: SignIn?
        do {
            let p = try LineProcess(tool, ["-p", "--input-format", "stream-json"] + Self.quiet, env: environment, cwd: ChildSettings.folder, timeout: 20)
            defer { p.close() }
            func answer(_ id: String) throws -> [String: Any] { try p.wait { ($0["response"] as? [String: Any])?["request_id"] as? String == id } }
            try p.send(["type": "control_request", "request_id": "start", "request": ["subtype": "initialize"]])
            let started = try answer("start")
            guard Self.accepted(started) else { return .init(signIn: signedIn(tool), limits: .failed("This version of Claude Code did not accept the limits check.")) }
            var who = Self.identity(fromStart: started)
            if who == nil { let s = signedIn(tool); signIn = s; if case .account(let w) = s { who = w } }      // an older version, or another kind of sign-in
            guard var who else { return .init(signIn: signIn ?? .couldNotCheck(Self.noAnswer), limits: .notAsked) }
            signIn = .account(who); guard ask.due(who.id) else { return .init(signIn: .account(who), limits: .notAsked) }
            try p.send(["type": "control_request", "request_id": "usage", "request": ["subtype": "get_usage", "skip_behaviors": true]])
            let reply = try answer("usage")
            if Self.accepted(reply), let fields = (reply["response"] as? [String: Any])?["response"] as? [String: Any] {
                who.plan = Self.plan(fields, fallback: who.plan)
            }
            return .init(signIn: .account(who), limits: Self.limits(fromControl: reply))
        } catch {
            let who = signIn ?? signedIn(tool)
            guard case .account(let w) = who, ask.due(w.id) else { return .init(signIn: who, limits: .notAsked) }
            if case LineProcess.Problem.timedOut = error { return .init(signIn: who, limits: .failed("Claude Code took too long to give its limits.")) }
            return .init(signIn: who, limits: .failed("Claude Code stopped before giving its limits."))
        }
    }
    static func accepted(_ reply: [String: Any]) -> Bool { (reply["response"] as? [String: Any])?["subtype"] as? String == "success" }
    private static let noAnswer = "Claude Code did not say which account is signed in."

    /// The account in the answer to `initialize`. nil unless it holds the same facts as `claude auth status`, because the account's id is made from them.
    /// Keep an explicit Max tier here, since the limits can report just the family.
    static func identity(fromStart reply: [String: Any]) -> Identity? {
        guard let r = (reply["response"] as? [String: Any])?["response"] as? [String: Any], let a = r["account"] as? [String: Any], a["apiProvider"] as? String == "firstParty",
              let email = a["email"] as? String, !email.isEmpty, let organisation = r["stored_login_organization_uuid"] as? String, !organisation.isEmpty else { return nil }
        let tier = plan(a)
        return .init(provider: .claude, email: email, organisationID: organisation, organisation: (a["organization"] as? String).map { Text.safe($0) },
                     plan: tier == "ultra" || tier == "max_5x" ? tier : nil)
    }

    static func limits(fromControl reply: [String: Any]) -> LimitsResult {
        let outer = reply["response"] as? [String: Any]
        if outer?["subtype"] as? String == "error" {
            let m = outer?["error"] as? String ?? ""
            return Refusal.matches(m) ? .refused(Refusal.claude, after: Refusal.delay(outer ?? [:])) : .failed("This version of Claude Code did not accept the limits check.")
        }
        guard let body = outer?["response"] as? [String: Any] else { return .failed("Claude Code gave an answer this app cannot read.") }
        if body["rate_limits_available"] as? Bool == false { return .unavailable("Claude gives no limits for this kind of account.") }
        guard let limits = body["rate_limits"] as? [String: Any] else {
            // It says there are limits and gives none: worth leaving alone for a while, but nobody said why.
            return body["rate_limits_available"] as? Bool == true && body["rate_limits"] is NSNull ? .refused(Refusal.noLimits) : .failed("Claude Code gave its limits in a way this app cannot read.")
        }
        let windows = ClaudeLimits.windows(limits)
        if windows.allSatisfy({ $0.usedPercent == nil }), ClaudeLimits.hasOnlyBudget(limits) { return .unavailable("Claude gives no limits for this kind of account.", terms: Terms(paid: paid(limits))) }
        return windows.allSatisfy { $0.usedPercent == nil } ? .failed("Claude Code gave its limits in a way this app cannot read.") : .read(windows, source: "claude get_usage", terms: Terms(paid: paid(limits)))
    }

    /// Whether Claude goes on with extra usage, which is charged, once the limit is used up. nil when it does not say.
    static func paid(_ limits: [String: Any]) -> Bool? {
        guard let e = limits["extra_usage"] as? [String: Any], let on = e["is_enabled"] as? Bool else { return nil }
        return on && e["user_disabled"] as? Bool != true && e["spend_limit_reached"] as? Bool != true
    }
}

/// Runs a command and returns what it printed. Its error text is dropped: it can hold private details.
/// Over when the command has ended, even if something it started still holds its output open. One deadline covers everything.
enum Capture {
    /// How a command ended, when that is its whole answer. What it prints is dropped.
    static func exit(_ tool: String, _ args: [String], env: [String: String], cwd: String, timeout: TimeInterval) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; p.environment = Orphans.with(env); p.currentDirectoryURL = URL(fileURLWithPath: cwd); ChildRank.set(p)
        p.standardInput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice
        try p.run()
        let end = ProcessInfo.processInfo.systemUptime + timeout; var step: UInt32 = 5000
        while p.isRunning { guard ProcessInfo.processInfo.systemUptime < end else { kill(p.processIdentifier, SIGKILL); throw LineProcess.Problem.timedOut }; usleep(step); step = min(100_000, step * 2) }
        return p.terminationReason == .exit ? p.terminationStatus : -1
    }
    static func run(_ tool: String, _ args: [String], env: [String: String], cwd: String, timeout: TimeInterval) throws -> Data { try answer(tool, args, env: env, cwd: cwd, timeout: timeout).text }
    /// What it printed and how it ended. The code is nil for one that said everything and did not end in time.
    static func answer(_ tool: String, _ args: [String], env: [String: String], cwd: String, timeout: TimeInterval) throws -> (text: Data, code: Int32?) {
        // The end of the command rings the second pipe. So one wait hears of whatever comes first, and nobody asks up to two hundred times a second whether it still runs.
        guard let out = Pipe.whole(), let bell = Pipe.whole() else { throw POSIXError(.EMFILE) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; p.environment = Orphans.with(env); p.currentDirectoryURL = URL(fileURLWithPath: cwd); ChildRank.set(p)
        p.standardInput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardOutput = out
        p.terminationHandler = { _ in var one: UInt8 = 1; _ = write(bell.fileHandleForWriting.fileDescriptor, &one, 1) }          // the handler keeps the bell open for as long as it may ring
        try p.run()
        let end = ProcessInfo.processInfo.systemUptime + timeout, file = out.fileHandleForReading.fileDescriptor
        defer { try? out.fileHandleForReading.close(); if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        func code() -> Int32 { p.terminationReason == .exit ? p.terminationStatus : -1 }
        var data = Data(), chunk = [UInt8](repeating: 0, count: 65536), isOver = false, isOpen = true
        while data.count < 1 << 20 {
            let left = end - ProcessInfo.processInfo.systemUptime
            guard left > 0 || isOver else { break }
            // One that is no longer waited for is passed over. After the end only what is there already is taken.
            var f = [pollfd(fd: isOpen ? file : -1, events: Int16(POLLIN), revents: 0), pollfd(fd: isOver ? -1 : bell.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)]
            guard poll(&f, 2, isOver ? 0 : Int32(min(left, 60) * 1000) + 1) >= 0 else { if errno == EINTR { continue }; break }
            if f[0].revents != 0 {
                let n = read(file, &chunk, chunk.count)
                if n < 0 && errno == EINTR { continue }
                if n > 0 { data.append(contentsOf: chunk[0..<n]) } else { isOpen = false }
            } else if isOver { return (data, code()) }
            if f[1].revents != 0 { isOver = true }
            if isOver, !isOpen { return (data, code()) }
        }
        // It said everything and did not end. Or its end was not heard of in time.
        if !isOpen { return (data, p.isRunning ? nil : code()) }
        throw LineProcess.Problem.timedOut
    }
}
