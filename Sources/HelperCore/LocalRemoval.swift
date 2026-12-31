import Darwin
import Foundation

package enum LocalRemoval {
    package struct Result: Sendable, Equatable { package var started: Bool, ok: Bool, lines: [String] }

    /// Starts the remover that this app brings along, and no other.
    @concurrent package static func run(settingsToo: Bool) async -> Result { await run(LocalInstall.scripts.appending(path: "uninstall.sh"), settingsToo: settingsToo) }
    /// Not package, so that only a test can hand in a script of its own.
    @concurrent static func run(_ script: URL, settingsToo: Bool, environment: [String: String] = ProcessInfo.processInfo.environment) async -> Result {
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-f", script.path] + (settingsToo ? ["--settings-too"] : [])
        // An app that an agent opened may carry its marks. The person who clicked is not that agent.
        p.environment = environment.filter { !["CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "CLAUDE_PID", "CODEX_THREAD_ID"].contains($0.key) }
        p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = err
        let end = ProgramEnd(p)
        do { guard FileManager.default.isReadableFile(atPath: script.path) else { throw CocoaError(.fileNoSuchFile) }; try p.run() }
        catch { return Result(started: false, ok: false, lines: []) }
        async let said = text(out), trouble = text(err)
        let (good, bad) = await (said, trouble)
        let ok = end.isGood, lines = ok ? good : bad
        return Result(started: true, ok: ok, lines: lines)
    }
    // Each pipe needs its own reader even when Swift has only one thread free.
    private static func text(_ p: Pipe) async -> [String] {
        await withCheckedContinuation { c in
            OwnThread.run {
                let data = (try? p.fileHandleForReading.readToEnd()) ?? Data()
                c.resume(returning: String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init))
            }
        }
    }

    package static func installed(_ app: URL, in places: [URL], script: String) -> Bool {
        places.contains { $0.resolvingSymlinksInPath().path == app.path } && FileManager.default.isReadableFile(atPath: app.appending(path: script).path)
    }
    /// The remover's own marks: it has stopped the helper, or it still owes it a start.
    package static func wasCutOff() -> Bool { [".removing", ".restart-needed"].contains { kind(Paths.base.appending(path: $0)) == S_IFREG } }

    // MARK: Settings to the Trash
    /// What this app keeps for itself. Copies of chats, files it set aside for a person, keys and everything it does not know stay where they are.
    package static let own = ["config.json", "config.later.json", "facts.json", "sync-facts.json", "guide.json", "helper.sqlite", "helper.sqlite-wal", "helper.sqlite-shm", "helper.sqlite.check", "helper.sqlite.new", "helper.sqlite.backup", "helper.sqlite.backup-1", "helper.sqlite.backup.new", "repairs.json", "starts",
                      "catalogue.json", "catalogue.later.json", "catalogue-history.jsonl", "catalogue-history.pending", "catalogue-lists.json"]
    /// Folders of this app, and the files it writes in them. Anything else in one of them is not ours, and then that folder stays with it.
    package static let folders: [(name: String, files: Set<String>)] = [
        ("logs", ["helper.out.log", "helper.err.log", "helper.out.log.1", "helper.err.log.1"]), ("signals", ["icon.json"]), ("icons", Set(Brand.all.map { "\($0.id).png" } + ["codex-2.png"])),
        ("updates", ["state.json", "new.zip", "installer.jsonl", "installer.jsonl.err", "put-back"]),
        ("shared-search", [])]          // see SharedChats.isIndex
    /// Copies of the app: only one that is still as it was signed. In a changed one somebody has worked.
    package static let copies: Set<String> = ["previous.app", "updates/was.app", "updates/was.new"]
    /// The remover reads it when this was cut off, and puts back what had left. See settle_settings in packaging/service.sh.
    package static let mark = ".settings-leaving"

    package static func kind(_ u: URL) -> mode_t? { var st = stat(); return lstat(u.path, &st) == 0 ? st.st_mode & S_IFMT : nil }
    package static func isWhole(_ app: URL) -> Bool {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign"); p.arguments = ["--verify", "--deep", "--strict", #"-R=identifier "com.agenthelper.app""#, app.path]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        let end = ProgramEnd(p); do { try p.run() } catch { return false }; return end.code() == 0
    }
    /// The paths under `base` that go, each moved in one step.
    package static func going(_ base: URL, isWhole: (URL) -> Bool) -> [String] {
        let fm = FileManager.default
        func isCopy(_ n: String) -> Bool { let u = base.appending(path: n); return kind(u) == S_IFDIR && isWhole(u) }
        func inside(_ n: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: base.appending(path: n).path)) ?? []).sorted() }
        var out = own.filter { kind(base.appending(path: $0)) == S_IFREG }
        if isCopy("previous.app") { out.append("previous.app") }
        for (folder, files) in folders where kind(base.appending(path: folder)) == S_IFDIR {
            let all = inside(folder), ours = all.filter { n in
                let path = "\(folder)/\(n)"
                if copies.contains(path) { return isCopy(path) }
                if path == "updates/ready" { return kind(base.appending(path: path)) == S_IFDIR && inside(path).allSatisfy { $0.hasSuffix(".app") && isCopy("\(path)/\($0)") } }
                return (files.contains(n) || folder == "shared-search" && SharedChats.isIndex(n)) && kind(base.appending(path: path)) == S_IFREG
            }
            out += ours.count == all.count ? [folder] : ours.map { "\(folder)/\($0)" }
        }
        return out
    }
    package static func trash(_ folder: URL) throws { try FileManager.default.trashItem(at: folder, resultingItemURL: nil) }
    /// For the remover, once the app has left its place and the helper has stopped. Any other caller is refused.
    package static func clearSettings(app: URL?, environment: [String: String], base: URL? = nil, isWhole: (URL) -> Bool, trash: (URL) throws -> Void) -> Int32 {
        guard let app, app.lastPathComponent == "removed.app", app.deletingLastPathComponent().lastPathComponent.hasPrefix(".agenthelper-done."), environment["AGENTHELPER_HOME"] == nil else { return ErrorCode.ownerOnly.exit }
        let base = base ?? Paths.base, fm = FileManager.default, all = going(base, isWhole: isWhole), mark = base.appending(path: Self.mark), folder = base.appending(path: "Mac Agent Helper settings \(UUID().uuidString.prefix(8))")
        guard !all.isEmpty else { try? fm.removeItem(at: mark); return 0 }
        var moved: [String] = []
        do {
            // Said before the first one moves, and on the drive, so a run that is cut off can be settled.
            try WholeFile.save(Data(folder.lastPathComponent.utf8), to: mark)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            for n in all {
                let to = folder.appending(path: n); try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: base.appending(path: n), to: to); moved.append(n)
            }
            try trash(folder); try? fm.removeItem(at: mark); return 0
        } catch {
            // All or nothing: half the settings would be worse than all of them.
            for n in moved where kind(base.appending(path: n)) == nil { try? fm.moveItem(at: folder.appending(path: n), to: base.appending(path: n)) }
            for (n, _) in folders { rmdir(folder.appending(path: n).path) }
            rmdir(folder.path); if kind(folder) == nil { try? fm.removeItem(at: mark) }
            return ErrorCode.failed.exit
        }
    }
}
