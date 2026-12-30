import Foundation
import HelperCore

/// Where to look. Tests give their own.
struct ToolPlaces: Sendable {
    var home = NSHomeDirectory()
    var apps = ["/Applications", NSHomeDirectory() + "/Applications"]
    /// In the order the helper itself uses, see `Shell.find`.
    var bins = [NSHomeDirectory() + "/.local/bin", "/opt/homebrew/bin", NSHomeDirectory() + "/.npm-global/bin", "/usr/local/bin"]
    var simulators = "/Library/Developer/CoreSimulator", choice = "/var/db/xcode_select_link"
}

/// Reads which agent apps, commands and developer tools are installed and their versions. Most come from files. No app is opened, no sign-in is read, and only the names in `AgentTools` are kept.
struct ToolReader: Sendable {
    var places = ToolPlaces()
    var run: @Sendable (String, [String], TimeInterval) -> Abandon.Result = { Abandon.run($0, $1, limit: $2, group: true, env: ToolReader.plain) }
    var ssh: @Sendable () -> [String: String]? = { SSHFinds.look() }
    var developer: @Sendable (ToolReader) -> String? = { r in let x = r.run("/usr/bin/xcode-select", ["-p"], 2), d = x.out.trimmingCharacters(in: .whitespacesAndNewlines); return x.ok && d.hasPrefix("/") ? d : nil }
    /// What a program said, until its file changes, so each is started once.
    var said: [String: String] = [:]
    /// Files the answer rests on. With the folders, they say when to read again.
    private(set) var files: [String] = []

    /// None of the caller's settings. The Antigravity command must not start an update because somebody asked its version.
    static let plain = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "LANG": "en_GB.UTF-8", "TMPDIR": NSTemporaryDirectory(), "AGY_CLI_DISABLE_AUTO_UPDATE": "true"]
    /// Only these are ever started, for their version and when no file says it. The rest are too heavy, open an app, or read a sign-in.
    static let starts = ["agy": "--version", "grok": "--version", "gh": "--version", "node": "--version", "tmux": "-V"]
    /// It replaces itself in place, so the folder it is in can carry an old number.
    static let movesOn: Set = ["agy"]

    static func seal(_ p: String) -> String {
        var s = stat(); guard stat(p, &s) == 0 else { return "\(p) none" }
        return "\(p) \(s.st_size) \(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec) \(s.st_ino)"
    }
    /// A few questions to the disk, no program: different when an app, a command or a simulator was added, replaced or removed.
    func mark() -> String { ([folders()] + files.map(Self.seal)).joined(separator: "\n") }
    func folders() -> String {
        var l = stat(); let link = lstat(places.choice, &l) == 0 ? "\(l.st_mtimespec.tv_sec) \(l.st_ino)" : "none"
        // The list of simulators counts by what it says. CoreSimulator writes it anew when somebody asks it something, with nothing changed in it.
        return ([link] + (places.apps + places.bins).map(Self.seal) + [systems().map(\.description) ?? Self.seal(systemList)]).joined(separator: "\n")
    }

    mutating func read() -> [ToolVersion] {
        files = []; let safe = SafePath(home: places.home), apps = self.apps(safe)
        return known(apps) + developerTools(apps, safe) + commands(safe)
    }

    // MARK: Apps
    private struct App { var id: String, path: String, version: String, build: String? }
    /// The app folders and one folder down, by identifier.
    private mutating func apps(_ safe: SafePath) -> [App] {
        let wanted = Set(AgentTools.apps.map(\.id) + Array(AgentTools.same.keys) + [AgentTools.xcode]); var out: [App] = []
        func list(_ d: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []).filter { !$0.hasPrefix(".") }.sorted().map { d + "/" + $0 } }
        for d in places.apps { for p in list(d) {
            for a in p.hasSuffix(".app") ? [p] : list(p).filter({ $0.hasSuffix(".app") }) {
                guard let real = try? safe.resolve(a), let i = NSDictionary(contentsOfFile: real + "/Contents/Info.plist"), let id = i["CFBundleIdentifier"] as? String, wanted.contains(id), !out.contains(where: { $0.path == real }) else { continue }
                out.append(app(real, i, id)); files.append(real + "/Contents/Info.plist")
            }
        } }
        return out
    }
    private func app(_ path: String, _ i: NSDictionary, _ id: String) -> App {
        // Xcode's own build number, such as 27C47, is in another file than most.
        let build = id == AgentTools.xcode ? NSDictionary(contentsOfFile: path + "/Contents/version.plist")?["ProductBuildVersion"] as? String : i["CFBundleVersion"] as? String
        return App(id: AgentTools.same[id] ?? id, path: path, version: (i["CFBundleShortVersionString"] as? String).flatMap(ToolPath.clean) ?? "", build: build.flatMap(ToolPath.clean))
    }
    /// One row for each version, the first under the plain id.
    private static func rows(_ id: String, _ kind: ToolVersion.Kind, _ found: [(version: String, build: String?, selected: Bool?, ssh: Bool?)]) -> [ToolVersion] {
        var out: [ToolVersion] = []
        for f in found {
            if let i = out.firstIndex(where: { $0.version == f.version && $0.build == f.build }) { if f.selected == true { out[i].selected = true }; if f.ssh == true { out[i].ssh = true }; continue }
            var t = ToolVersion(id: out.isEmpty ? id : "\(id)#\(f.version.isEmpty ? "unknown" : f.version)\(f.build.map { "-" + $0 } ?? "")", title: AgentTools.title(id) ?? id, version: f.version, build: f.build, kind: kind, selected: f.selected); t.ssh = f.ssh; out.append(t)
        }
        return out
    }
    private func known(_ apps: [App]) -> [ToolVersion] {
        AgentTools.apps.flatMap { a in Self.rows(a.id, .app, apps.filter { $0.id == a.id }.map { ($0.version, $0.build, nil, nil) }) }
    }

    // MARK: Developer tools
    private mutating func developerTools(_ apps: [App], _ safe: SafePath) -> [ToolVersion] {
        let dir = developer(self).flatMap { try? safe.resolve($0) }; var all = apps.filter { $0.id == AgentTools.xcode }
        // The selected one can be outside the app folders.
        if let dir, dir.hasSuffix(".app/Contents/Developer") {
            let p = String(dir.dropLast("/Contents/Developer".count))
            if !all.contains(where: { $0.path == p }), let i = NSDictionary(contentsOfFile: p + "/Contents/Info.plist"), i["CFBundleIdentifier"] as? String == AgentTools.xcode { all.append(app(p, i, AgentTools.xcode)); files.append(p + "/Contents/Info.plist") }
        }
        let chosen = all.filter { dir == $0.path + "/Contents/Developer" }, rest = all.filter { dir != $0.path + "/Contents/Developer" }
        var out = Self.rows(AgentTools.xcode, .developer, chosen.map { ($0.version, $0.build, true, nil) } + rest.map { ($0.version, $0.build, dir == nil ? nil : false, nil) })
        // Apple's compiler itself. /usr/bin/swift would make macOS offer to install the tools when there are none.
        if let dir, let c = [dir + "/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc", dir + "/usr/bin/swiftc"].lazy.compactMap({ try? safe.resolve($0) }).first {
            let v = ask(c, "--version", 15) { $0.firstMatch(of: #/Swift version ([0-9][0-9A-Za-z.-]*)/#).map { String($0.1) } }
            out += Self.rows(AgentTools.swift, .developer, [(v ?? "", nil, nil, nil)])
        }
        return out + simulators()
    }
    private var systemList: String { places.simulators + "/images/images.plist" }
    /// macOS keeps a list of the simulator systems in one file. Asking `simctl` instead would start a service that then stays. nil: the list is there and cannot be read.
    private func systems() -> [[Int]]? {
        let start = AgentTools.simulator + "-"; var found: Set<[Int]> = []
        if access(systemList, F_OK) == 0 {
            guard let d = NSDictionary(contentsOfFile: systemList) else { return nil }
            for i in d["images"] as? [[String: Any]] ?? [] {
                guard let r = i["runtimeInfo"] as? [String: Any], (r["bundleIdentifier"] as? String)?.hasPrefix(start) == true, let v = r["version"] as? Int, v > 0xffff else { continue }
                found.insert([v >> 16, v >> 8 & 0xff, v & 0xff])
            }
        }
        // Older ones are plain folders.
        let old = places.simulators + "/Profiles/Runtimes"
        for n in (try? FileManager.default.contentsOfDirectory(atPath: old)) ?? [] where n.hasPrefix("iOS ") && n.hasSuffix(".simruntime") { let v = n.dropFirst(4).dropLast(11).split(separator: ".").compactMap { Int($0) }; if v.count >= 2 { found.insert((v + [0]).prefix(3).map { $0 }) } }
        return found.sorted { $0.lexicographicallyPrecedes($1) }
    }
    private func simulators() -> [ToolVersion] {
        let versions = systems()?.map { $0[2] == 0 ? "\($0[0]).\($0[1])" : $0.map(String.init).joined(separator: ".") } ?? [""]
        return Self.rows(AgentTools.simulator, .developer, versions.map { ($0, nil, nil, nil) })
    }

    // MARK: Commands
    private mutating func commands(_ safe: SafePath) -> [ToolVersion] {
        let far = ssh(); var out: [ToolVersion] = []
        for (c, _) in AgentTools.commands {
            var seen: [String] = [], found: [(version: String, build: String?, selected: Bool?, ssh: Bool?)] = [], closed = false
            let sent = far?[c]
            for p in places.bins.map({ $0 + "/" + c }) + [sent].compactMap({ $0 }) {
                let real: String
                do throws(SafePath.Refusal) { guard let r = try safe.resolve(p), access(r, X_OK) == 0 else { continue }; real = r } catch { closed = true; continue }      // a link to another drive or a protected folder, which is not opened
                let isSent = far == nil ? nil : sent.flatMap { try? safe.resolve($0) } == real
                if seen.contains(real) { continue }; seen.append(real); files.append(real)
                found.append((version(c, real, safe) ?? "", nil, nil, isSent))
            }
            if found.isEmpty, closed { found = [("", nil, nil, far.map { _ in sent != nil })] }
            out += Self.rows(c, .command, found)
        }
        return out
    }
    private mutating func version(_ c: String, _ real: String, _ safe: SafePath) -> String? {
        if !Self.movesOn.contains(c), let v = ToolPath.version(of: real, command: c) { return v }
        var program = real
        if let text = Self.script(real) {
            // T3 Code's command runs the app's own copy, so it has the app's version. It is never started: that would open the app's program.
            if c == "t3" {
                guard let a = text.firstMatch(of: #/["'](/[^"'$]+\.app)/Contents//#), let p = try? safe.resolve(String(a.1)), let i = NSDictionary(contentsOfFile: p + "/Contents/Info.plist"), i["CFBundleIdentifier"] as? String == "com.t3tools.t3code" else { return nil }
                files.append(p + "/Contents/Info.plist"); return (i["CFBundleShortVersionString"] as? String).flatMap(ToolPath.clean)
            }
            // A wrapper from Homebrew: the program it names, never the script.
            guard let m = text.firstMatch(of: #/exec "(/[^"$]+)"/#), let p = try? safe.resolve(String(m.1)) else { return nil }; program = p; files.append(p)
        }
        guard let arg = Self.starts[c], !program.contains(".app/"), Self.isProgram(program) else { return nil }
        return ask(program, arg, 5, Self.first)
    }
    /// Starts a program once for its version. The answer counts until its file changes.
    private mutating func ask(_ program: String, _ arg: String, _ limit: TimeInterval, _ find: (String) -> String?) -> String? {
        let k = Self.seal(program); if let v = said[k] { return v }
        let r = run(program, [arg], limit); guard r.ok, let v = find(r.out).flatMap(ToolPath.clean) else { return nil }
        said = said.filter { !$0.key.hasPrefix(program + " ") }; said[k] = v; return v
    }
    /// The first word that is a version: "gh version 2.86.0 (2026-01-21)", "v24.13.0", "tmux 3.5a".
    static func first(_ out: String) -> String? { out.firstMatch(of: #/(?:^|\s)v?([0-9]+\.[0-9]+[0-9A-Za-z.-]*)/#).map { String($0.1) } }
    private static func head(_ p: String, _ n: Int) -> [UInt8] {
        let fd = open(p, O_RDONLY | O_NONBLOCK | O_CLOEXEC); guard fd >= 0 else { return [] }; defer { close(fd) }
        var b = [UInt8](repeating: 0, count: n); let got = Darwin.read(fd, &b, n); return Array(b.prefix(max(0, got)))
    }
    static func script(_ p: String) -> String? { let b = head(p, 4096); return b.starts(with: [35, 33]) ? String(decoding: b, as: UTF8.self) : nil }
    static func isProgram(_ p: String) -> Bool { let b = head(p, 4); return b.count == 4 && [[0xcf, 0xfa, 0xed, 0xfe], [0xca, 0xfe, 0xba, 0xbe], [0xca, 0xfe, 0xba, 0xbf]].contains(b) }
}

/// Reads again only when a folder or a program changed, or after a day. Asking costs a few questions to the disk.
actor ToolBook {
    private let gate = FileGate(); private var reader: ToolReader, last: (mark: String, at: ContinuousClock.Instant, tools: [ToolVersion])?, reading: Task<[ToolVersion]?, Never>?
    private(set) var reads = 0
    init(_ r: ToolReader = .init()) { reader = r }
    /// nil: not read yet, or not in time.
    func tools(day: Duration = .seconds(86400), now: ContinuousClock.Instant = .now) async -> [ToolVersion]? {
        if let reading { return await reading.value }
        let r = reader, before = last
        let t = Task { () -> [ToolVersion]? in
            guard let mark = await self.gate.run(5, { r.mark() }) else { return before?.tools }
            // One whose version could not be read is tried again after an hour.
            if let before, before.mark == mark, now - before.at < (before.tools.contains(where: \.isUnknown) ? min(day, .seconds(3600)) : day) { return before.tools }
            guard let (new, mark, tools) = await self.gate.run(60, {
                var n = r; let start = n.folders(), t = n.read(); return (n, n.folders() == start ? n.mark() : "", t)      // something was installed meanwhile: read again next time
            }) else { return before?.tools }
            self.keep(new, mark, now, tools); return tools
        }
        reading = t; let v = await t.value; reading = nil; return v
    }
    private func keep(_ r: ToolReader, _ mark: String, _ at: ContinuousClock.Instant, _ t: [ToolVersion]) { reader = r; last = (mark, at, t); reads += 1 }
}
