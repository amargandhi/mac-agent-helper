import Foundation
import HelperCore

/// Finds more settings folders that may hold a signed-in account. Looks at names and paths only, never inside a login file.
struct SignInFolders {
    var claude: [String?] = [nil]
    var codex: [String?] = [nil]
    var samples = ""
    /// The home whose Gemini CLI has left its own files: settings, its list of accounts or chats. Antigravity shares ~/.gemini, so the folder alone says nothing.
    var gemini: String?

    init(home: String = NSHomeDirectory(), extraClaude: [String]) {
        let fm = FileManager.default
        func expand(_ p: String) -> String { p.hasPrefix("~") ? home + p.dropFirst() : p }
        func real(_ p: String) -> String { URL(fileURLWithPath: p).resolvingSymlinksInPath().path }
        let names = ((try? fm.contentsOfDirectory(atPath: home)) ?? []).sorted()
        let config = ((try? fm.contentsOfDirectory(atPath: home + "/.config")) ?? []).sorted()
        let t3 = Self.t3Folders(home + "/.t3/userdata/settings.json")

        samples = t3.samples.sorted().joined(separator: " ")
        var seen: Set<String> = [real(home + "/.claude")]
        for p in extraClaude.map(expand) where fm.fileExists(atPath: p) && seen.insert(real(p)).inserted { claude.append(p) }
        // Claude Code writes .claude.json inside a folder it was pointed at; other apps' folders do not have one.
        let guesses = names.filter { $0.hasPrefix(".claude-") }.map { "\(home)/\($0)" } + config.filter { $0.hasPrefix("claude") }.map { "\(home)/.config/\($0)" } + t3.claude.map(expand)
        for p in guesses where fm.fileExists(atPath: p + "/.claude.json") && seen.insert(real(p)).inserted { claude.append(p) }

        if ["settings.json", "google_accounts.json", "projects.json", "tmp"].contains(where: { fm.fileExists(atPath: home + "/.gemini/" + $0) }) || fm.fileExists(atPath: home + "/.cache/.gemini/tmp") { gemini = home }

        seen = [real(home + "/.codex")]
        for p in names.filter({ $0.hasPrefix(".codex-") }).map({ "\(home)/\($0)" }) + t3.codex.map(expand) where fm.fileExists(atPath: p + "/auth.json") && seen.insert(real(p)).inserted { codex.append(p) }
    }

    /// T3 Code can run several sign-ins, each with its own folder. Only these fields are taken from its file; every other setting, such as an instance's
    /// environment, is passed over unread. An instance that is off, or that the owner has not allowed T3 Code to
    /// ask for usage, is left alone.
    private struct T3: Decodable {
        struct Folders: Decodable { var homePath: String?, configDir: String?, shadowHomePath: String? }
        struct Instance: Decodable {
            var driver: String?, enabled: Bool?, usageAccess: String?, own: Folders?, config: Folders?
            enum Key: String, CodingKey { case driver, enabled, usageAccess, config }
            init(from d: Decoder) throws {
                let c = try d.container(keyedBy: Key.self)
                driver = try c.decodeIfPresent(String.self, forKey: .driver); enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled); usageAccess = try c.decodeIfPresent(String.self, forKey: .usageAccess)
                own = try? Folders(from: d); config = try c.decodeIfPresent(Folders.self, forKey: .config)
            }
        }
        /// One that cannot be read does not take the others with it.
        struct Try: Decodable { var it: Instance?; init(from d: Decoder) throws { it = try? Instance(from: d) } }
        var providerInstances: [String: Try]?
    }
    static func t3Folders(_ file: String) -> (claude: [String], codex: [String], samples: [String]) {
        guard let d = FileManager.default.contents(atPath: file), let all = (try? JSONDecoder().decode(T3.self, from: d))?.providerInstances else { return ([], [], []) }
        var claude: [String] = [], codex: [String] = [], samples: [String] = []
        for (id, box) in all.sorted(by: { $0.key < $1.key }) {
            guard let one = box.it, one.enabled != false, one.usageAccess == "allowed" else { continue }
            // T3 stores receipts for ephemeral samples under the hex bytes of the instance id.
            // Pass only a hash of the directory name to the history reader.
            if one.driver == "codex", (1...127).contains(id.utf8.count) {
                samples.append(Text.shortHash(id.utf8.map { String(format: "%02x", $0) }.joined()))
            }
            let found = [one.own, one.config].compactMap { $0 }.flatMap { [$0.homePath, $0.configDir, $0.shadowHomePath] }.compactMap { $0 }.filter { $0.hasPrefix("/") || $0.hasPrefix("~/") }
            switch one.driver { case "claudeAgent", "claude": claude += found; case "codex": codex += found; default: break }
        }
        return (claude, codex, samples)
    }
}
