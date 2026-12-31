import Foundation
import HelperCore

/// The limits of Muse Code, OpenCode and GitHub Copilot. None of them has a settings folder this app reads, so their figures come from
/// what T3 Code already read for its accounts (`t3 usage limits`), and Muse Code's from its own command (`muse usage --json`) when T3
/// has no Muse account. Whose account it is comes only from the address T3 shows for it; without one the figures stay with this Mac.
/// Each probe is one of T3's accounts of its provider, by its place in T3's list: a Mac rarely has more than one.
struct ToolLimitsProbe: UsageProbe {
    static let providers: [Provider] = [.opencode, .copilot, .muse]
    /// How many accounts of one provider are looked for. AllowanceParser keeps 8 at most.
    static let most = 4
    static let source = "t3", museSource = "muse usage"
    /// T3 reads these itself. Older than this, they are not taken as this moment's.
    static let fresh: TimeInterval = 1800

    /// Neon's lines: every value below is shown to a person.
    enum Words {
        static func unnamed(_ p: Provider) -> String { "\(p.title) gives limits, but does not say which account they are for." }
        static func stale(_ p: Provider) -> String { "T3 Code has not read \(p.title)'s limits recently, so the last figures are not shown as current." }
        static func none(_ p: Provider) -> String { "\(p.title) has no account in T3 Code on this Mac." }
        static let museUnknown = "Muse Code's usage is not known. Running \"muse usage\" in Terminal shows it."
    }

    let provider: Provider
    /// Which of T3's accounts of this provider, from 1.
    let index: Int
    let t3: T3Limits
    /// Muse Code's command, when it is installed. Only probe 1 of Muse asks it.
    let muse: (@Sendable (_ now: Date) -> Data?)?
    var slot: String { "\(provider.rawValue):tool-\(index)" }
    /// As often as Antigravity's: each answer comes from a program.
    var holds: TimeInterval { 870 }

    static func probes(_ p: Provider, t3: T3Limits, muse: (@Sendable (Date) -> Data?)?) -> [any UsageProbe] {
        (1...most).map { ToolLimitsProbe(provider: p, index: $0, t3: t3, muse: p == .muse && $0 == 1 ? muse : nil) }
    }

    func read(_ ask: Ask) async -> ProbeResult {
        let now = Date()
        let accounts = await t3.accounts(now: now).filter { $0.allowance.product == provider.rawValue }
        if index <= accounts.count {
            let a = accounts[index - 1].allowance, email = accounts[index - 1].email
            let signIn: SignIn = email.map { .account(Identity(provider: provider, email: $0, plan: a.plan)) } ?? .unnamed(why: Words.unnamed(provider))
            let id = if case .account(let who) = signIn { who.id } else { slot }
            guard ask.due(id) else { return .init(signIn: signIn, limits: .notAsked) }
            guard let at = a.checkedAt, (-60...Self.fresh).contains(now.timeIntervalSince(at)), !a.windows.isEmpty else {
                return .init(signIn: signIn, limits: .failed(Words.stale(provider)))
            }
            return .init(signIn: signIn, limits: .read(a.windows, source: Self.source, terms: Terms(plan: a.plan)))
        }
        // T3 has no Muse account here: Muse Code's own command, which does not say whose figures they are.
        if accounts.isEmpty, let muse {
            guard ask.due(slot) else { return .init(signIn: .unnamed(why: Words.unnamed(provider)), limits: .notAsked) }
            guard let data = await Blocking.run({ muse(now) }), let reading = AllowanceParser.muse(data, now: now) else {
                return .init(signIn: .unnamed(why: Words.museUnknown), limits: .failed(Words.museUnknown))
            }
            return .init(signIn: .unnamed(why: Words.unnamed(provider)), limits: .read(reading.windows, source: Self.museSource, terms: Terms(plan: reading.plan)))
        }
        // Nothing here: not worth a line, and nobody is signed out.
        return .init(signIn: .signedOut(why: Words.none(provider), worthShowing: false), limits: .notAsked)
    }
}

/// What T3 Code read last for its accounts, asked once for all the probes of one check.
actor T3Limits {
    private let load: @Sendable () -> Data?
    private var last: (at: Double, data: Data?)?
    private var running: Task<Data?, Never>?
    /// Probes of one check ask within seconds of each other.
    static let holds = 20.0
    init(load: @escaping @Sendable () -> Data?) { self.load = load }

    func accounts(now: Date) async -> [AllowanceParser.T3Account] {
        let data = await answer()
        return data.map { AllowanceParser.t3Accounts($0, now: now) } ?? []
    }
    private func answer() async -> Data? {
        let clock = ProcessInfo.processInfo.systemUptime
        if let last, clock - last.at < Self.holds { return last.data }
        if let running { return await running.value }
        let task = Task { [load] in await Blocking.run(load) }
        running = task
        let data = await task.value
        last = (ProcessInfo.processInfo.systemUptime, data); running = nil
        return data
    }

    /// T3 Code's own command, in this Mac's home. Never one in a test's home.
    static let local = T3Limits {
        guard ProcessInfo.processInfo.environment["AGENTHELPER_HOME"] == nil else { return nil }
        let t3 = NSHomeDirectory() + "/.t3/bin/t3"
        guard FileManager.default.isExecutableFile(atPath: t3) else { return nil }
        return ToolCommand.run(t3, ["usage", "limits"], timeout: 5)
    }
}

/// The same narrow way AllowanceReader runs a tool: a plain environment, no prompt, no sign-in, no update.
enum ToolCommand {
    static func run(_ path: String, _ args: [String], timeout: Double) -> Data? {
        let home = NSHomeDirectory()
        let bins = [home + "/.local/bin", "/opt/homebrew/bin", home + "/.npm-global/bin", "/usr/local/bin"]
        let env = ["HOME": home, "PATH": (bins + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":"),
                   "LANG": "en_US.UTF-8", "USER": NSUserName(), "TMPDIR": NSTemporaryDirectory(),
                   "MUSE_NO_AUTO_UPDATE": "1", "MUSE_LOGIN": "0", "NO_COLOR": "1"]
        guard let reply = try? Capture.answer(path, args, env: env, cwd: ChildSettings.folder, timeout: timeout), reply.code == 0 else { return nil }
        return reply.text
    }

    /// `muse usage --json`, only when its help names that command: an older one could take an unknown word for a prompt.
    static func muse(_ tool: String) -> @Sendable (Date) -> Data? {
        { _ in
            guard let bytes = run(tool, ["--help"], timeout: 3), let help = String(data: bytes, encoding: .utf8),
                  help.split(whereSeparator: \.isNewline).contains(where: { $0.split(maxSplits: 1, whereSeparator: \.isWhitespace).first == "usage" })
            else { return nil }
            return run(tool, ["usage", "--json"], timeout: 10)
        }
    }
}
