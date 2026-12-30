import Foundation
import HelperCore

/// A child program spoken to one JSON line at a time, with one deadline for everything. Blocking: use it off the actor.
final class LineProcess {
    enum Problem: Error { case notStarted(String), timedOut, closed, tooMuch }
    private let process = Process(), input: Pipe, output: Pipe
    private let deadline: TimeInterval       // by the clock that stands still during sleep
    private var buffer = Data(), lines = 0
    /// One answer is a few kilobytes. More than this is not an answer.
    static let mostBytes = 1 << 20, mostLines = 2000
    private let ended = DispatchSemaphore(value: 0)

    init(_ tool: String, _ args: [String], env: [String: String], cwd: String, timeout: TimeInterval) throws {
        guard let input = Pipe.whole(), let output = Pipe.whole() else { throw POSIXError(.EMFILE) }
        self.input = input; self.output = output
        deadline = ProcessInfo.processInfo.systemUptime + timeout
        process.executableURL = URL(fileURLWithPath: tool); process.arguments = args; ChildRank.set(process)
        process.environment = Orphans.with(env); process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        // A child that dies early must give an error here, not a signal that ends the helper.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let ended = ended; process.terminationHandler = { _ in ended.signal() }
        do { try process.run() } catch { throw Problem.notStarted(error.localizedDescription) }
    }

    func send(_ object: [String: Any]) throws {
        var line = try JSONSerialization.data(withJSONObject: object); line.append(10)
        do { try input.fileHandleForWriting.write(contentsOf: line) } catch { throw Problem.closed }
    }

    /// The next line that is a JSON object. Other lines are skipped.
    func next() throws -> [String: Any] {
        while true {
            while let end = buffer.firstIndex(of: 10) {
                let line = Data(buffer[buffer.startIndex..<end]); buffer = Data(buffer[(end + 1)...]); lines += 1
                guard line.count <= Self.mostBytes, lines <= Self.mostLines else { throw Problem.tooMuch }
                if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { return object }
            }
            let left = deadline - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { throw Problem.timedOut }
            var p = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&p, 1, Int32(min(left, 60) * 1000) + 1)
            if ready < 0 && errno != EINTR { throw Problem.closed }
            guard ready > 0 else { continue }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = read(p.fd, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else {
                // The last answer may have come without an end of line. Half of one is no answer.
                defer { buffer = Data() }
                if let object = try? JSONSerialization.jsonObject(with: buffer) as? [String: Any] { return object }
                throw Problem.closed
            }
            guard buffer.count + n <= Self.mostBytes + chunk.count else { throw Problem.tooMuch }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }

    /// Reads until a line matches.
    func wait(_ match: ([String: Any]) -> Bool) throws -> [String: Any] {
        while true { let line = try next(); if match(line) { return line } }
    }

    /// Closing its input is the normal way to end it; signals are only for one that does not listen.
    func close() {
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        for step in 0..<3 {
            guard process.isRunning, ended.wait(timeout: .now() + 1.5) == .timedOut, process.isRunning else { return }
            if step == 0 { process.terminate() } else { kill(process.processIdentifier, SIGKILL) }
        }
    }
}

/// How the usage checks start a provider's own command.
enum ChildSettings {
    /// Settings inherited from whatever started the helper could point a check at a different account, so they are dropped.
    static func environment(_ extra: [String: String], app: VPNApp, proxy: ProxyConfig, from: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var e = from.filter { key, _ in
            !["CLAUDE", "ANTHROPIC", "OPENAI", "CODEX", "GEMINI", "GOOGLE", "ANTIGRAVITY", "AGY"].contains { key.hasPrefix($0) }
        }
        let home = NSHomeDirectory()
        e["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:\(home)/.npm-global/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        // A check goes the way the app itself would. Our own old addresses, and any that would win over ours, are taken out first.
        let covered = proxy.enabled && proxy.kind != "none" && (proxy.isChosen ? proxy.through?.contains(app.id) == true : proxy.routesByApp ? proxy.apps?.contains(app.id) == true : app.vendors.contains(where: VPNVendor.chosen(in: proxy.domains).contains)), ports = proxy.localPort...(proxy.localPort + VPNApp.routable.count)
        for (k, v) in e where ["https_proxy", "http_proxy", "all_proxy", "no_proxy"].contains(k.lowercased()) && (covered || ports.contains { v.hasSuffix("127.0.0.1:\($0)") }) { e[k] = nil }
        if covered, let port = app.port(from: proxy.localPort) { e.merge(VPNLaunch.variables(port: port)) { $1 } }
        for (k, v) in extra { e[k] = v }
        return e
    }
    /// A folder of the helper's own, so a check never picks up a project's settings.
    static var folder: String {
        let path = Paths.base.path
        return FileManager.default.fileExists(atPath: path) ? path : NSTemporaryDirectory()
    }
}
