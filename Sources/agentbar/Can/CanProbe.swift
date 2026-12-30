import Darwin
import Foundation
import HelperCore

/// The worker behind `MacAgentHelper can`: a separate process, so that if a dead drive holds one check for ever, the command
/// itself still answers. Prints one check a line, then `done <topic>` when a topic is finished.
struct CanProbe {
    var limit = 1.2                       // for each program it starts
    var facts = LocalFiles.facts, helper = LocalFiles.socket
    var path = getenv("PATH").map { String(cString: $0) } ?? "/usr/bin:/bin:/usr/sbin:/sbin"
    var safe = SafePath(home: NSHomeDirectory())
    /// Every program a check starts goes through here. Tests count them.
    var launch: @Sendable (String, [String], TimeInterval) -> Abandon.Result = { Abandon.run($0, $1, limit: $2, env: CanProbe.plain) }
    /// Where the programs kept are the maker's or Homebrew's. One from anywhere else is reported and never started.
    var known = ["/usr/bin/", "/bin/", "/usr/sbin/", "/sbin/", "/usr/libexec/", "/opt/homebrew/", "/usr/local/", "/opt/local/", "/Library/Developer/CommandLineTools/"]
    var shares = false                    // only the helper asks network drives: from an app's own shell macOS could ask the owner about it
    var launchers = ["/usr/bin/git", "/usr/bin/python3"]

    static let doneMark = "done "
    /// None of the caller's settings: BASH_ENV, NODE_OPTIONS and the like can make a program run something else first.
    static let plain = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "LANG": "en_GB.UTF-8", "TMPDIR": NSTemporaryDirectory()]

    /// MacAgentHelper can --probe caller|machine [topic,topic or -] [seconds or -] [the one thing asked about]
    static func main(_ words: [String]) -> Never {
        let machine = words.first == "machine", w = Array(words.dropFirst()), some = w.first?.split(separator: ",").map(String.init) ?? [], only = some.isEmpty || !some.allSatisfy((CanCheck.topics + CanCheck.asked).contains) ? nil : some
        var p = CanProbe(); p.shares = machine; if let s = (only == nil && w.first != "-" ? w.first : w.dropFirst().first).flatMap(Double.init) { p.limit = min(20, max(0.2, s)) }
        let probe = p, item = w.count > 2 ? w[2] : nil
        let out = NSLock(), group = DispatchGroup()
        func emit(_ checks: [CanCheck], _ topic: String) {
            var d = Data(); for c in checks { if let j = try? Wire.encoder().encode(c) { d.append(j); d.append(10) } }
            d.append(Data((doneMark + topic + "\n").utf8))
            out.withLock { d.withUnsafeBytes { b in var n = 0; while n < b.count { let w = write(1, b.baseAddress! + n, b.count - n); if w <= 0 { return }; n += w } } }
        }
        func start(_ topics: [String], _ f: @escaping (String) -> [CanCheck]) { for t in topics { group.enter(); Thread.detachNewThread { emit(f(t), t); group.leave() } } }
        func wanted(_ all: [String]) -> [String] { only.map { t in all.filter(t.contains) } ?? all }
        // The same for every caller, so it needs no helper. A sandbox could keep the shell from its own files, and then a no would be wrong.
        if only?.contains("ssh") == true { start(["ssh"]) { _ in machine || Self.isSandboxed() == false ? probe.ssh() : [.missing("ssh", nil, "This shell is in a sandbox, so it cannot try this.", next: "MacAgentHelper can ssh, outside the sandbox")] } }
        if machine { start(wanted(["xcode", "drives"])) { t in probe.checks(t).map { var c = $0; c.from = "helper"; return c } } }
        else {
            start(wanted(CanCheck.callerTopics)) { probe.checks($0, only: item) }
            let rest = wanted(CanCheck.machineTopics)
            if !rest.isEmpty {
                group.enter()
                Thread.detachNewThread {
                    let known = probe.fromHelper(); start(rest) { t in probe.machine(t, known) }
                    group.leave()
                }
            }
        }
        _ = group.wait(timeout: .now() + p.limit * 3); _exit(0)
    }

    enum Known { case said([CanCheck]), nothing(String), absent }
    /// The helper's answer, or in a sandbox the last one it wrote down. Absent only when there is certainly no helper, and this shell could have reached one.
    func fromHelper() -> Known {
        let r = Request(verb: "can", caller: Caller(agent: "unknown", pid: getpid()))
        do {
            let a = try Transport(socket: helper).send(r, timeout: 1)
            guard a.schema == Wire.schema, a.req == r.id else { return .nothing("Mac Agent Helper gave an answer to something else.") }
            if let e = a.error { return .nothing(Text.safe(e.message, max: 160)) }
            return a.data.flatMap { try? Wire.decode([CanCheck].self, from: $0) }.map(Known.said) ?? .nothing("Mac Agent Helper sent an answer this command cannot read.")
        } catch let f as Failure where f.code == .sandboxed { return recorded() }
        catch let f as Failure where f.code == .appDown { return Self.isSandboxed() == false ? .absent : recorded() }
        catch { return .nothing("Mac Agent Helper did not answer in time.") }
    }
    private func recorded() -> Known {
        guard let f = try? LocalFiles.snapshot(facts), let all = f.macs.first(where: { $0.id == f.me })?.can else { return .nothing("This shell cannot reach Mac Agent Helper, and there is no record it can read.") }
        return .said(all.map { var c = $0; c.from = "facts.json"; return c })
    }
    func machine(_ topic: String, _ known: Known) -> [CanCheck] {
        switch known {
        case .said(let all): let mine = all.filter { $0.topic == topic }; return mine.isEmpty ? [.missing(topic, nil, "Mac Agent Helper has no answer about this.", from: "helper")] : mine.map { $0.seen() }
        case .nothing(let why): return [.missing(topic, nil, why, from: "helper")]
        case .absent: return checks(topic)
        }
    }

    /// `only`: start just the check for this one thing.
    func checks(_ topic: String, only: String? = nil) -> [CanCheck] {
        switch topic {
        case "sandbox": [sandbox()]
        case "shell": shell(only)
        case "tools": tools(only)
        case "containers": containers(only)
        case "network": [network()]
        case "permissions": permissions()
        case "xcode": xcode()
        case "ssh": ssh()
        case "drives": drives()
        case "space": [Self.space(free: Self.freeBytes(), keep: nil), CanCheck("space", "load", "Room for a large job", .unknown, "Only Mac Agent Helper measures this, and it is not running.", next: "Open Mac Agent Helper.")]
        case "github": [.missing("github", nil, "Only Mac Agent Helper keeps what GitHub said, and it is not running.", next: "Open Mac Agent Helper.")]
        case "macs": [.missing("macs", nil, "Only Mac Agent Helper hears from the owner's other Macs, and it is not running.", next: "Open Mac Agent Helper.")]
        default: []
        }
    }

    // MARK: Small tools
    func run(_ path: String, _ args: [String]) -> Abandon.Result { launch(path, args, limit) }
    var late: String { "It did not answer in \(limit == limit.rounded() ? String(Int(limit)) : String(limit)) seconds." }

    /// Which program this shell would start for a name.
    enum Found { case at(String, real: String), none, unsure(String) }
    /// Looks only in this shell's own folders, in their order. One that must not be looked in could hold the program that really runs, so after it nothing is certain.
    func look(_ name: String) -> Found {
        var skipped: SafePath.Refusal?
        for d in path.split(separator: ":", omittingEmptySubsequences: false) {
            let p = String(d) + "/" + name
            do throws(SafePath.Refusal) {
                guard let real = try safe.resolve(d.isEmpty ? "." : p), Self.isFile(real), access(real, X_OK) == 0 else { continue }
                return skipped.map(Self.unsure) ?? .at("/" + p.split(separator: "/").joined(separator: "/"), real: real)
            } catch { skipped = skipped ?? error }
        }
        return skipped.map(Self.unsure) ?? .none
    }
    private static func unsure(_ r: SafePath.Refusal) -> Found { .unsure("A folder in this shell's PATH was not looked in, because it is \(r.words). A program there could be the one that runs.") }
    /// A real program in a place we know, not a script: a wrapper can do anything.
    func mayStart(_ real: String) -> Bool { known.contains(where: real.hasPrefix) && !isLauncher(real) && Self.isBinary(real) }
    /// /usr/bin/git and /usr/bin/python3 only pass the call on to Apple's developer tools, and make macOS ask to install them when there are none. Told by the file itself, whatever it is called here.
    func isLauncher(_ real: String) -> Bool {
        var a = stat(); guard stat(real, &a) == 0 else { return false }
        return launchers.contains { var b = stat(); return stat($0, &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino }
    }
    static func isBinary(_ p: String) -> Bool {
        let fd = open(p, O_RDONLY | O_NONBLOCK | O_CLOEXEC); guard fd >= 0 else { return false }; defer { close(fd) }
        var m: UInt32 = 0; return read(fd, &m, 4) == 4 && [0xfeed_facf, 0xcffa_edfe, 0xbeba_feca, 0xbfba_feca, 0xcafe_babe].contains(m)
    }
    /// A place we know as it is. Any other path is somebody's own words, so it is quoted.
    func shown(_ p: String) -> String { known.contains(where: p.hasPrefix) ? p : quoted(p) }
    static func isFile(_ p: String) -> Bool { var s = stat(); return stat(p, &s) == 0 && s.st_mode & S_IFMT == S_IFREG }
    static func exists(_ p: String) -> Bool { access(p, F_OK) == 0 }
    /// Runs them side by side and keeps their order.
    static func together<T>(_ jobs: [() -> T?]) -> [T] {
        var out = [T?](repeating: nil, count: jobs.count); let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: jobs.count) { i in let v = jobs[i](); lock.withLock { out[i] = v } }
        return out.compactMap { $0 }
    }
    static func isSandboxed() -> Bool? {
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_check") else { return nil }
        typealias Check = @convention(c) (pid_t, UnsafePointer<CChar>?, Int32) -> Int32
        return unsafeBitCast(f, to: Check.self)(getpid(), nil, 0) != 0
    }
}
