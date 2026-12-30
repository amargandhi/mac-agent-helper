import ApplicationServices
import Darwin
import Foundation
import HelperCore

/// What depends on who is asking: its sandbox, its PATH and its app's macOS permissions.
extension CanProbe {
    func sandbox() -> CanCheck {
        let name = "Work outside a sandbox"
        switch Self.isSandboxed() {
        case false: return CanCheck("sandbox", "sandbox", name, .yes, "This command is not in one. If your tool ran it outside its sandbox, your other commands may still be inside.")
        case true: return CanCheck("sandbox", "sandbox", name, .no, "This shell is in a sandbox, so some files, the network or other programs can be refused. Keep to what it allows.")
        case nil: return CanCheck("sandbox", "sandbox", name, .unknown, "macOS did not say.")
        }
    }

    // MARK: Where a Mac differs from Linux
    func shell(_ only: String? = nil) -> [CanCheck] {
        /// Yes or no from a program we know. Nil with a reason when it was not tried.
        func works(_ name: String, _ args: [String], good: Set<Int32> = [0]) -> (CanCheck.Answer, String?) {
            switch look(name) {
            case .none: return (.no, nil)
            case .unsure(let why): return (.unknown, why)
            case .at(let p, let real):
                guard mayStart(real) else { return (.unknown, "\(name) here is \(shown(p)). This check does not start programs of that kind, so it was not tried.") }
                let r = run(real, args); return r.timedOut ? (.unknown, late) : (good.contains(r.status ?? -1) ? .yes : .no, nil)
            }
        }
        func there(_ name: String) -> (CanCheck.Answer, String?) { switch look(name) { case .none: (.no, nil); case .unsure(let why): (.unknown, why); case .at: (.yes, nil) } }
        func row(_ form: String, _ a: (CanCheck.Answer, String?), _ why: String, _ mac: String) -> CanCheck {
            CanCheck("shell", form, form, a.0, a.0 == .yes ? "Works here." : a.1 ?? why, next: a.0 == .yes ? nil : mac)
        }
        let all: [(String, () -> CanCheck?)] = [
            ("sed", { row("sed -i", works("sed", ["--version"]), "This sed needs a file ending after -i, even an empty one.", "sed -i '' 's/old/new/' FILE") }),
            ("date", { row("date -d", works("date", ["-d", "@0"]), "This date has no -d.", "date -v-1d +%F, date -r SECONDS, or date -j -f %Y-%m-%d 2026-12-26 +%s") }),
            ("grep", { row("grep -P", works("grep", ["-qP", "x", "/dev/null"], good: [0, 1]), "The grep program has no -P. Some agents' shells replace grep with their own, which may have it.", #"perl -ne 'print if /\d+/' FILE"#) }),
            ("timeout", { let g = if case .at = look("gtimeout") { true } else { false }; return row("timeout", there("timeout"), "There is no timeout command.", g ? "gtimeout 30 COMMAND" : "perl -e 'alarm shift; exec @ARGV' 30 COMMAND") }),
            ("readlink", { row("readlink -f", works("readlink", ["-f", "/"]), "This readlink has no -f.", "realpath FILE") }),
            ("flock", { row("flock", there("flock"), "There is no flock command.", "lockf -t 0 LOCKFILE COMMAND") }),
            ("sha256sum", { row("sha256sum", there("sha256sum"), "There is no sha256sum command.", "shasum -a 256 FILE") }),
            ("stat", { row("stat -c", works("stat", ["-c", "%s", "/"]), "This stat has no -c.", "stat -f %z FILE") }),
            ("find", { row("find -printf", works("find", ["/dev/null", "-printf", ""]), "This find has no -printf.", "find . -exec stat -f '%z %N' {} +") }),
            ("ss", { row("ss", there("ss"), "There is no ss command.", "lsof -nP -iTCP -sTCP:LISTEN") }),
            ("bash", { bash() })
        ]
        return Self.together(all.filter { only == nil || only == $0.0 }.map(\.1))
    }
    private func bash() -> CanCheck {
        func row(_ a: CanCheck.Answer, _ why: String) -> CanCheck { CanCheck("shell", "bash 4", "bash 4", a, why, next: a == .yes ? nil : "zsh -c '…', which has associative arrays and ${(L)x}") }
        switch look("bash") {
        case .none: return row(.no, "There is no bash.")
        case .unsure(let why): return row(.unknown, why)
        case .at(let p, let real):
            guard mayStart(real) else { return row(.unknown, "bash here is \(shown(p)). This check does not start programs of that kind, so its version is not known.") }
            // It prints its version and stops, before it reads any file that could run something.
            let r = run(real, ["--version"]); if r.timedOut { return row(.unknown, late) }
            guard let v = Self.version(in: r.out), let major = Int(v.split(separator: ".").first ?? "") else { return row(.unknown, "bash did not give a version.") }
            return row(major >= 4 ? .yes : .no, major >= 4 ? "Works here." : "bash is \(v): no associative arrays, mapfile or ${x,,}.")
        }
    }
    /// The first word that is a version, such as v24.1.0 or 3.2.57(1)-release.
    static func version(in out: String) -> String? {
        for w in out.split(whereSeparator: { $0 == " " || $0 == "\n" }) { let v = (w.first == "v" ? w.dropFirst() : w).prefix { $0.isASCII && $0.isNumber || $0 == "." }; if v.first?.isNumber == true, v.contains(".") { return String(v.prefix(20)) } }
        return nil
    }

    // MARK: Tools
    /// Apple's own git or python3, behind the launcher. The launcher itself is never started.
    private func apple(_ name: String) -> (program: String?, trouble: CanCheck?) {
        let r = run("/usr/bin/xcode-select", ["-p"]), dir = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.timedOut { return (nil, .missing("tools", name, "Whether Apple's developer tools are installed is not known: \(late)", next: "xcode-select -p")) }
        let real = r.ok && dir.hasPrefix("/") ? try? safe.resolve(dir + "/usr/bin/" + name) : nil
        guard let real, Self.isBinary(real) else { return (nil, CanCheck("tools", name, name, .no, "Apple's developer tools are not installed. Running it would make macOS ask the owner to install them.", next: "Ask the owner to install Xcode or the Command Line Tools.")) }
        return (real, nil)
    }
    func tools(_ only: String? = nil) -> [CanCheck] {
        let brew: String? = if case .at(let p, _) = look("brew") { p } else { nil }, kept = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: Self.isFile)
        func tool(_ name: String, version: Bool, note: String = "") -> CanCheck {
            func unknown(_ why: String, _ next: String? = nil) -> CanCheck { CanCheck("tools", name, name, .unknown, why, next: next) }
            switch look(name) {
            case .none: return CanCheck("tools", name, name, .no, "Not found in this shell's PATH.", next: brew ?? kept == nil ? "Ask the owner before installing it." : "brew install \(["python3": "python", "rg": "ripgrep"][name] ?? name), if your task lets you install things.")
            case .unsure(let why): return unknown(why, "command -v \(name)")
            case .at(let p, let real):
                var program = real
                if isLauncher(real) { let a = apple(name); if let t = a.trouble { return t }; program = a.program! }
                else if version, !mayStart(real) { return unknown("It is at \(shown(p)). This check does not start programs of that kind, so its version is not known.", "\(name) --version") }
                guard version else { return CanCheck("tools", name, name, .yes, "\(shown(p)).\(note)") }
                let r = run(program, ["--version"])
                guard r.ok else { return unknown(r.timedOut ? late : "It is at \(shown(p)) but did not run.", "\(name) --version") }
                return CanCheck("tools", name, name, .yes, "\(Self.version(in: r.out) ?? "Works"), \(shown(p)).\(note)")
            }
        }
        let all: [(String, () -> CanCheck?)] = [
            ("git", { tool("git", version: true) }), ("gh", { tool("gh", version: false, note: " Whether it is signed in: MacAgentHelper can github.") }),
            ("node", { tool("node", version: true) }), ("python3", { tool("python3", version: true) }), ("rg", { tool("rg", version: false) }), ("jq", { tool("jq", version: false) }),
            ("brew", {
                if case .unsure(let why) = look("brew") { return CanCheck("tools", "brew", "Homebrew", .unknown, why, next: "command -v brew") }
                guard let at = brew ?? kept else { return CanCheck("tools", "brew", "Homebrew", .no, "Not installed.", next: "Ask the owner before installing it.") }
                let prefix = ((at as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
                guard access(prefix, W_OK) == 0 else { return CanCheck("tools", "brew", "Homebrew", .no, "It is at \(shown(at)), but this shell may not write to \(shown(prefix + "/")), so it cannot install anything.", next: "Ask the owner. Do not use sudo with brew.") }
                return CanCheck("tools", "brew", "Homebrew", .yes, brew == nil ? "\(at), but it is not in this shell's PATH." : "\(shown(at)).", next: brew == nil ? "eval \"$(\(at) shellenv)\"" : nil)
            })
        ]
        return Self.together(all.filter { only == nil || only == $0.0 }.map(\.1))
    }

    // MARK: Containers
    func containers(_ only: String? = nil) -> [CanCheck] {
        let cli = only == "container" ? .none : look("docker"), apple = only == "docker" ? .none : look("container"), home = NSHomeDirectory(); var out: [CanCheck] = []
        switch cli {
        case .none: break
        case .unsure(let why): out.append(CanCheck("containers", "docker", "docker", .unknown, why, next: "command -v docker"))
        case .at(let p, _):
            let places = [("Docker", "/var/run/docker.sock"), ("Docker Desktop", home + "/.docker/run/docker.sock"), ("OrbStack", home + "/.orbstack/run/docker.sock"), ("Colima", home + "/.colima/default/docker.sock")]
            let tried = places.map { ($0.0, Self.connects(unix: $0.1)) }
            if let e = tried.first(where: { $0.1 == .yes }) { out.append(CanCheck("containers", "docker", "docker", .yes, "\(shown(p)). Its local connection answers (\(e.0)). No container was tried.")) }
            else if tried.contains(where: { $0.1 == .unknown }) { out.append(CanCheck("containers", "docker", "docker", .unknown, "This shell was refused when it looked for a running engine, so whether one runs is not known.")) }
            else {
                let app = [("OrbStack", "OrbStack.app"), ("Docker Desktop", "Docker.app")].first { Self.exists("/Applications/" + $0.1) }, colima = if case .at = look("colima") { true } else { false }
                out.append(CanCheck("containers", "docker", "docker", .no, "The docker command is here, but no engine is running.", next: app.map { "Ask the owner to open \($0.0)." } ?? (colima ? "colima start, if your task lets you. Stop it afterwards." : "Ask the owner which container engine to use.")))
            }
        }
        switch apple {
        case .none: break
        case .unsure(let why): out.append(CanCheck("containers", "container", "Apple container", .unknown, why, next: "command -v container"))
        case .at(let p, let real):
            guard mayStart(real) else { out.append(CanCheck("containers", "container", "Apple container", .unknown, "It is at \(shown(p)). This check does not start programs of that kind, so its service was not asked.", next: "container system status")); break }
            let r = run(real, ["system", "status"])
            out.append(CanCheck("containers", "container", "Apple container", r.timedOut ? .unknown : r.ok ? .yes : .no, r.timedOut ? late : r.ok ? "\(shown(p)). Its service is running." : "The container command is here, but its service is not running.", next: r.ok ? nil : "container system start, if your task lets you."))
        }
        if out.isEmpty, only == "container" { return [CanCheck("containers", "container", "Apple container", .no, "No container command was found.", next: "Ask the owner before installing one.")] }
        return out.isEmpty ? [CanCheck("containers", "docker", "docker", .no, "No docker\(only == nil ? " or container" : "") command was found.", next: "Ask the owner before installing one.")] : out
    }
    /// Only connects, and says nothing. That starts no engine.
    static func connects(unix path: String) -> CanCheck.Answer {
        guard exists(path), path.utf8.count < 104 else { return .no }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0); guard fd >= 0 else { return .unknown }; defer { close(fd) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK); var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &a.sun_path) { p in path.utf8CString.withUnsafeBytes { p.copyMemory(from: $0) } }
        let rc = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        return rc == 0 ? .yes : errno == EPERM || errno == EACCES ? .unknown : .no
    }

    // MARK: Network
    func network() -> CanCheck {
        let host = "github.com", name = "Reach the internet"
        switch Self.reach(host, 443, limit: limit) {
        case .answers: return CanCheck("network", "internet", name, .yes, "\(host) answers this shell.")
        case .refused: return CanCheck("network", "internet", name, .no, "This shell was refused a connection to \(host).", next: "Do the parts that need no network, and say what is left.")
        case .noName: return CanCheck("network", "internet", name, .no, "The name \(host) could not be looked up from this shell.", next: "MacAgentHelper show network says whether this Mac is online.")
        case .silent: return CanCheck("network", "internet", name, .unknown, "\(host) did not answer in time. Other addresses, and devices at home, were not tried.", next: "MacAgentHelper show network says whether this Mac is online.")
        }
    }
    enum Reached { case answers, refused, noName, silent }
    static func reach(_ host: String, _ port: Int, limit: TimeInterval) -> Reached {
        var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?; hints.ai_socktype = SOCK_STREAM
        let end = Date().addingTimeInterval(limit)
        guard getaddrinfo(host, String(port), &hints, &list) == 0 else { return .noName }
        defer { freeaddrinfo(list) }
        var open: [pollfd] = [], refused = false, next = list
        while let a = next {
            next = a.pointee.ai_next
            let fd = socket(a.pointee.ai_family, SOCK_STREAM, 0); if fd < 0 { refused = refused || errno == EPERM; continue }
            _ = fcntl(fd, F_SETFL, O_NONBLOCK)
            if connect(fd, a.pointee.ai_addr, a.pointee.ai_addrlen) == 0 || errno == EINPROGRESS { open.append(pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)) } else { refused = refused || errno == EPERM; close(fd) }
        }
        defer { open.forEach { close($0.fd) } }
        while !open.isEmpty, case let left = end.timeIntervalSinceNow, left > 0 {
            guard poll(&open, nfds_t(open.count), Int32(left * 1000)) > 0 else { break }
            for p in open where p.revents != 0 {
                var e: Int32 = 0, n = socklen_t(4)
                if getsockopt(p.fd, SOL_SOCKET, SO_ERROR, &e, &n) == 0, e == 0, p.revents & Int16(POLLHUP) == 0 { return .answers }
                if e == EPERM { refused = true }; close(p.fd)
            }
            open.removeAll { $0.revents != 0 }
        }
        return refused ? .refused : .silent
    }

    // MARK: macOS permissions. Nothing here makes macOS ask the owner: each call only looks.
    func permissions() -> [CanCheck] {
        let app = Self.callingApp(), ssh = app == Self.overSSH, who = app.map { ssh ? $0 : quoted($0) } ?? "this shell"
        // Never an instruction to turn something on: which app needs it, and whether it should have it, is for the owner.
        func check(_ id: String, _ title: String, _ ok: Bool) -> CanCheck { CanCheck("permissions", id, title, ok ? .yes : .no, "macOS \(ok ? "allows" : "has not allowed") it for \(who).", next: ok ? nil : ssh ? "Check in the local app on the Mac doing the work." : "Check this action in the app that needs it.") }
        // There is no test for these two that proves anything about another file, and trying one would make macOS ask the owner.
        var out = [CanCheck("permissions", "full-disk", "Full disk access", .unknown, "Full disk access could not be confirmed."), CanCheck("permissions", "folders", "Desktop, Documents and Downloads", .unknown, "Access to these folders was not checked.")]
        out.append(check("screen", "Screen recording", CGPreflightScreenCaptureAccess()))
        out.append(check("accessibility", "Accessibility", AXIsProcessTrusted()))
        return out
    }
    /// The app macOS holds responsible for this command, which is the one its permissions are given to. Failing that, the nearest app among its parents.
    static let overSSH = "commands sent by ssh"
    static func callingApp() -> String? {
        var pid = getppid()
        if let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") {
            typealias Ask = @convention(c) (pid_t) -> pid_t
            let r = unsafeBitCast(f, to: Ask.self)(getpid()); if r > 1, r != getpid() { pid = r }
        }
        for _ in 0..<24 where pid > 1 {
            var buf = [CChar](repeating: 0, count: 4096)
            if proc_pidpath(pid, &buf, 4096) > 0 {
                let path = String(cString: buf)
                if let r = path.range(of: ".app/") { return Text.safe((String(path[..<r.lowerBound]) as NSString).lastPathComponent, max: 40) }
                if path.hasSuffix("/sshd-session") || path.hasSuffix("/sshd") { return overSSH }
            }
            var info = proc_bsdshortinfo(); guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdshortinfo>.size)) > 0 else { return nil }
            pid = pid_t(info.pbsi_ppid)
        }
        return nil
    }
}
