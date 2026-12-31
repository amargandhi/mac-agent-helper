import Foundation
import HelperCore

/// Read the same aggregate limits a user can request in Terminal. No session
/// arguments, prompt, authentication files, browser storage or model calls.
struct AllowanceReader: Sendable {
    let home: String
    let bins: [String]
    let apps: [String]
    let cwd: String

    static var local: Self? {
        guard ProcessInfo.processInfo.environment["AGENTHELPER_HOME"] == nil else { return nil }
        let home = NSHomeDirectory()
        return Self(home: home, bins: [home + "/.local/bin", "/opt/homebrew/bin", home + "/.npm-global/bin", "/usr/local/bin"],
                    apps: ["/Applications", home + "/Applications"], cwd: ChildSettings.folder)
    }

    private func run(_ path: String, _ args: [String], timeout: Double) -> Data? {
        let env = ["HOME": home, "PATH": (bins + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":"),
                   "LANG": "en_US.UTF-8", "USER": NSUserName(), "TMPDIR": NSTemporaryDirectory(),
                   "MUSE_NO_AUTO_UPDATE": "1", "MUSE_LOGIN": "0", "NO_COLOR": "1"]
        guard let reply = try? Capture.answer(path, args, env: env, cwd: cwd, timeout: timeout),
              reply.code == 0 else { return nil }
        return reply.text
    }

    private func executable(_ name: String) -> String? {
        bins.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func command(_ product: String, tool: String, now: Date) -> ProviderAllowance? {
        // An older CLI can interpret an unknown subcommand as a prompt.
        guard let bytes = run(tool, ["--help"], timeout: 3),
              let help = String(data: bytes, encoding: .utf8),
              help.split(whereSeparator: \.isNewline).contains(where: {
                  $0.split(maxSplits: 1, whereSeparator: \.isWhitespace).first == "usage"
              }),
              let data = run(tool, ["usage", "--json"], timeout: 10) else { return nil }
        return AllowanceParser.muse(data, now: now)
    }

    func read(now: Date) async -> [ProviderAllowance] {
        let t3 = home + "/.t3/bin/t3"
        let cached = await Blocking.run {
            guard FileManager.default.isExecutableFile(atPath: t3),
                  let json = run(t3, ["usage", "limits"], timeout: 5) else { return [ProviderAllowance]() }
            return AllowanceParser.t3(json, now: now)
        }
        // Muse Code, OpenCode and GitHub Copilot have probes of their own (ToolLimitsProbe), so they are not shown here as well.
        let tools = [("grok", "Grok Build")]
        return await withTaskGroup(of: [ProviderAllowance].self) { group in
            for (product, app) in tools {
                let rows = cached.filter { $0.product == product }
                group.addTask {
                    // Grok Build has its own probe (GrokProbe), which reads `grok usage` with the account it is for. Only T3's readings
                    // of an account it names stay here, so the same figures are never shown twice.
                    if product == "grok" { return rows }
                    // Keep distinct accounts separate. An anonymous CLI result
                    // must never overwrite a particular T3 account's windows.
                    if rows.count > 1 || rows.contains(where: { row in
                        row.windows.contains { row.isCurrent($0, at: now) }
                    }) { return rows }
                    let tool = executable(product)
                    if let tool, product == "muse",
                       let reading = await Blocking.run({ command(product, tool: tool, now: now) }) {
                        return [reading]
                    }
                    if !rows.isEmpty { return rows }
                    let installed = apps.contains { FileManager.default.fileExists(atPath: $0 + "/" + app + ".app") }
                    guard installed || tool != nil else { return [] }
                    return [.init(product: product, source: tool == nil ? "app" : "cli")]
                }
            }
            var all: [ProviderAllowance] = []
            for await rows in group { all += rows }
            return all.sorted { ($0.title, $0.slot) < ($1.title, $1.slot) }
        }
    }
}

/// The normal check interval applies to these as well. Multiple refreshes share
/// the same work. Manual refresh can retry early, once every 30 seconds.
actor AllowanceCache {
    private var last: (at: Date, rows: [ProviderAllowance])?
    private var running: Task<[ProviderAllowance], Never>?

    func read(fresh: Bool, now: Date, minutes: Int, load: @escaping @Sendable () async -> [ProviderAllowance]) async -> [ProviderAllowance] {
        if let running { return await running.value }
        if let last, (0..<(fresh ? 30 : Double(minutes) * 60)).contains(now.timeIntervalSince(last.at)) { return last.rows }
        let task = Task { await load() }
        running = task
        let rows = await task.value
        last = (now, rows); running = nil
        return rows
    }
}
