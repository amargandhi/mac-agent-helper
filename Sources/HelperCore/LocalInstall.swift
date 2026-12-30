import Foundation

package enum LocalInstall {
    package enum Event: Sendable, Equatable { case line(String), couldNotStart }
    /// The installers that this app brings along. A screen can start no other program through here.
    package enum Script: String, Sendable { case deploy = "deploy.sh", send = "send.sh" }
    static var scripts: URL { Bundle.main.bundleURL.appending(path: "Contents/Resources/install") }

    package static func run(_ script: Script, _ arguments: [String]) -> AsyncStream<Event> { run(scripts.appending(path: script.rawValue), arguments) }
    /// Not package, so that only a test can hand in a script of its own.
    static func run(_ file: URL, _ arguments: [String]) -> AsyncStream<Event> {
        AsyncStream { c in
            // Nobody listening any more must not stop an install half way, so nothing here ends the script, and its lines are still read.
            Task.detached {
                let p = Process(), out = Pipe()
                p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-f", file.path] + arguments
                p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = FileHandle.nullDevice
                do {
                    guard FileManager.default.isReadableFile(atPath: file.path) else { throw CocoaError(.fileNoSuchFile) }
                    try p.run()
                    for try await line in out.fileHandleForReading.bytes.lines { c.yield(.line(line)) }
                } catch { if !p.isRunning { c.yield(.couldNotStart) } }
                c.finish()
            }
        }
    }

    package static func isNew(home: URL) -> Bool {
        let kept = home.appending(path: "Library/Application Support/AgentHelper")
        return !["config.json", "helper.sqlite"].contains { FileManager.default.fileExists(atPath: kept.appending(path: $0).path) }
    }
    package static func hasJob(home: URL) -> Bool { FileManager.default.fileExists(atPath: home.appending(path: "Library/LaunchAgents/com.agenthelper.helper.plist").path) }
    /// Read from the file because Bundle keeps what it saw first.
    package static func build(_ app: URL) -> String? {
        guard let d = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")), let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
              p["CFBundleIdentifier"] as? String == "com.agenthelper.app" else { return nil }
        return p["CFBundleVersion"] as? String
    }

    package enum Start: Sendable, Equatable { case asked, missing, refused(String) }
    package static func startHelper(run: (String, [String]) async -> ShellResult = { await Shell.run($0, $1, timeout: 10) }) async -> Start {
        let job = "gui/\(getuid())/com.agenthelper.helper"
        let r = await run("/bin/launchctl", ["kickstart", job])
        if r.status == 113 { return .missing }
        guard r.ok else { return .refused(r.err) }
        _ = await run("/bin/launchctl", ["kill", "SIGCONT", job])     // End a wait before the next try, see StartWait.
        return .asked
    }
}
