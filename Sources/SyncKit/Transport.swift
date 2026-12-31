import Foundation
import HelperCore

/// What came back from another Mac. `status` 255 is ssh's own "no connection".
public struct LinkReply: Sendable {
    public var status: Int32, out: String, err: String, timedOut: Bool
    public var ok: Bool { status == 0 && !timedOut }
    public init(status: Int32, out: String, err: String, timedOut: Bool) { self.status = status; self.out = out; self.err = err; self.timedOut = timedOut }
    init(_ r: ShellResult) { self.init(status: r.status, out: r.out, err: r.err, timedOut: r.timedOut) }
}

extension Quote {
    /// Text that `word` made, in plain ASCII. macOS writes é as e and an accent when it starts a program, and on some drives that is another name.
    /// So the shell at the far end puts the bytes together again. Only right inside single quotes, which is where `word` leaves every such letter.
    static func ascii(_ quoted: String) -> String { PeerScripts.ascii(quoted) }
}
extension String {
    /// The parts of a path, split at the byte the system splits at. To Swift a slash followed by an accent is another letter, and not a slash.
    var parts: [String] { utf8.split(separator: 47).map { String(decoding: $0, as: UTF8.self) } }
    func isBelow(_ folder: String) -> Bool { utf8.starts(with: (folder + "/").utf8) }
}

/// How this Mac reaches another one. Tests use a local stand-in.
public protocol PeerTransport: Sendable {
    func forget() async        // new commands must open their own connections
    /// Opens (or reuses) a connection. A result that is not ok means nothing was sent.
    func open(_ host: String, timeout: TimeInterval) async -> LinkReply
    /// Whether anything answers there at all, without signing in: a second at most. false when this way cannot tell.
    func isAnswering(_ host: String) async -> Bool
    /// Runs one command, given as separate words, on a host that `open` just answered for.
    func run(_ host: String, _ command: [String], input: String?, timeout: TimeInterval) async -> LinkReply
    /// The same, but only over a connection that is open already. If there is none the answer is 255: nothing was sent and nobody was asked for a key.
    func runIfOpen(_ host: String, _ command: [String], input: String?, timeout: TimeInterval) async -> LinkReply
    /// Copies files (paths relative to `folder`) from the host into a local folder. Never deletes anything.
    func fetch(_ host: String, folder: String, files: [String], into: URL, timeout: TimeInterval) async -> LinkReply
    /// One file, going on after what `into` holds of it already. What came stays there, however this ends. It adds to the end only, so whoever asks makes sure of the beginning first and of the whole afterwards.
    func resume(_ host: String, folder: String, file: String, into: URL, timeout: TimeInterval) async -> LinkReply
    /// How to start a command there whose input and output are plain bytes, for a speed test. nil: this way cannot do it.
    func stream(_ host: String, _ command: [String]) async -> LinkStream?
    /// Opens a connection for a speed test alone, which `stream` then uses until `closeOwn`: on the one that is open already, copies would take their part of the speed. false: it did not open, or somebody might be asked for a key.
    func openOwn(_ host: String) async -> Bool
    func closeOwn(_ host: String) async
    /// Ends the connection to a host whose cable was taken out, with whatever still waits on it. Never one that the owner opened.
    func close(_ host: String) async
    /// The same for a program that runs for as long as somebody looks, so nothing is asked first.
    func long(_ host: String, _ command: [String]) async -> LinkStream?
}
/// `carrier`: the program that does the encryption when it is not the one that is started. `compresses`: zeros would arrive far too fast.
public struct LinkStream: Sendable { public var tool: String, args: [String], env: [String: String], carrier: Int32?, compresses = false }
public extension PeerTransport {
    func forget() async {}
    func isAnswering(_ host: String) async -> Bool { false }
    func resume(_ host: String, folder: String, file: String, into: URL, timeout: TimeInterval) async -> LinkReply { await fetch(host, folder: folder, files: [file], into: into, timeout: timeout) }
    func stream(_ host: String, _ command: [String]) async -> LinkStream? { nil }
    func openOwn(_ host: String) async -> Bool { false }
    func closeOwn(_ host: String) async {}
    func close(_ host: String) async {}
    func long(_ host: String, _ command: [String]) async -> LinkStream? { await stream(host, command) }
    func runIfOpen(_ host: String, _ command: [String], input: String?, timeout: TimeInterval) async -> LinkReply { .init(status: 255, out: "", err: "", timedOut: false) }        // keeps none open
}

public enum Quote {
    /// One word for a POSIX shell: single quotes, with any single quote inside closed, escaped and reopened.
    public static func word(_ s: String) -> String { PeerScripts.word(s) }
    public static func command(_ words: [String]) -> String { PeerScripts.command(words) }
    /// ssh reads a host that starts with "-" as an option, so only plain names are let through.
    public static func isPlainHost(_ h: String) -> Bool {
        guard let f = h.unicodeScalars.first, f != "-", h.count < 200 else { return false }
        let ok = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-@:")
        return h.unicodeScalars.allSatisfy(ok.contains)
    }
}

public actor SSHTransport: PeerTransport {
    private var useOwners: [String: Bool] = [:]     // host -> an open connection from the owner's own ssh setup is usable
    private var agentSocket: String?
    private var lookedForAgent: Date?               // nil: look before the next connection
    private let lookUpAgent: @Sendable () async -> String?, clock: @Sendable () -> Date
    private let base: URL, key: URL, knownHosts: URL, sshHome: String
    private var aliases: [String: String] = [:]     // the owner's SSH name -> what known_hosts has that Mac under. Only for the ways with another address
    /// `key` and `knownHosts`: the app's own, from linking Macs. `sshHome`: the folder whose `.ssh` holds the owner's own keys.
    /// `lookUpAgent`: where the SSH agent's socket is, nil when there is none to name. Tests give their own.
    public init(base: URL = Paths.base, key: URL = LinkPaths.key, knownHosts: URL = LinkPaths.knownHosts, sshHome: String = NSHomeDirectory(),
                lookUpAgent: @escaping @Sendable () async -> String? = SSHTransport.agentSocketHere, clock: @escaping @Sendable () -> Date = Date.init) {
        self.base = base; self.key = key; self.knownHosts = knownHosts; self.sshHome = sshHome; self.lookUpAgent = lookUpAgent; self.clock = clock
    }
    /// The name that ssh is given. Over Tailscale or a cable it is the owner's own one too, and `options` change the address.
    private nonisolated func name(_ host: String) -> String { OtherWay.over(host) ?? host }

    public func forget() async {
        // Stop sharing our connections. Copies already using them can finish.
        await withTaskGroup(of: Void.self) { group in
            for (host, owner) in useOwners where !owner {
                guard let c = controlPath(host) else { continue }
                group.addTask { _ = await Shell.run("/usr/bin/ssh", Self.quiet + ["-O", "stop", "-o", "ControlPath=\"\(c)\"", self.name(host)], timeout: 2) }
            }
        }
        useOwners = [:]; aliases = [:]
    }
    public func close(_ host: String) async {
        guard useOwners.removeValue(forKey: host) == false, let c = controlPath(host) else { return }
        _ = await Shell.run("/usr/bin/ssh", Self.quiet + ["-O", "exit", "-o", "ControlPath=\"\(c)\"", name(host)], timeout: 2)
    }
    /// The name that Mac is known under, looked up once. Without it there would be nothing to check it by.
    private func alias(_ over: String) async -> String? {
        if aliases[over] == nil { aliases[over] = TailWay.alias(await Shell.run("/usr/bin/ssh", ["-G", over], env: await env(), timeout: 3).out) }; return aliases[over]
    }

    public func open(_ host: String, timeout: TimeInterval) async -> LinkReply {
        guard Quote.isPlainHost(name(host)) else { return .init(status: 255, out: "", err: "\(Text.safe(host)) is not a usable ssh name.", timedOut: false) }
        if let over = OtherWay.over(host), await alias(over) == nil { return .init(status: 255, out: "", err: "", timedOut: false) }
        // The owner's ssh setup may already hold an open connection. Sharing it avoids a second 1Password question.
        if OtherWay.over(host) == nil, await Shell.run("/usr/bin/ssh", Self.quiet + ["-O", "check", host], env: await env(), timeout: 2).ok {
            useOwners[host] = true
            let r = await run(host, PeerScripts.alive, input: nil, timeout: min(timeout, 6))
            if r.ok { return r }                    // else it is stale: leave it alone and use one of ours
        }
        useOwners[host] = false
        let r = await run(host, PeerScripts.alive, input: nil, timeout: timeout)
        if r.timedOut, let c = controlPath(host) { _ = await Shell.run("/usr/bin/ssh", Self.quiet + ["-O", "stop", "-o", "ControlPath=\"\(c)\"", name(host)], timeout: 2) }
        return r
    }
    public func isAnswering(_ host: String) async -> Bool {
        let name = self.name(host); guard TailWay(host) == nil, Quote.isPlainHost(name) else { return false }
        let said = await Shell.run("/usr/bin/ssh", ["-G", name], env: await env(), timeout: 3).out.split(separator: "\n").map { $0.split(separator: " ", maxSplits: 1).map(String.init) }
        func v(_ k: String) -> String? { said.first { $0.count == 2 && $0[0] == k }?[1] }
        if let w = CableWay(host) { return await Shell.run("/usr/bin/nc", ["-z", "-G", "1", "-w", "1", w.address, v("port") ?? "22"], timeout: 2).ok }
        guard v("proxyjump") == nil, v("proxycommand").map({ $0 == "none" }) ?? true, let h = v("hostname"), Quote.isPlainHost(h), let port = v("port"), Int(port) != nil else { return true }      // through another machine: not known, so it is waited for
        return await Shell.run("/usr/bin/nc", ["-z", "-G", "1", "-w", "1", h, port], timeout: 2).ok
    }
    /// The largest answer another helper gives is a few MB. Several that never stop writing at once must not fill this Mac's memory.
    static let mostAnswer = 16_000_000
    public func run(_ host: String, _ command: [String], input: String?, timeout: TimeInterval) async -> LinkReply {
        let started = Date()
        func once() async -> LinkReply { LinkReply(await Shell.run("/usr/bin/ssh", options(host) + ["-T", name(host), Quote.ascii(Quote.command(command))], input: input, env: await env(), timeout: timeout - Date().timeIntervalSince(started), most: Self.mostAnswer)) }
        let r = await once()
        // The same agent would only ask again. Another one, such as a 1Password started since, is tried once.
        guard await agentChanged(after: r), Date().timeIntervalSince(started) < timeout else { return r }
        return await once()
    }
    public func runIfOpen(_ host: String, _ command: [String], input: String?, timeout: TimeInterval) async -> LinkReply {
        guard useOwners[host] == true || useOwners[host] == false && controlPath(host) != nil else { return .init(status: 255, out: "", err: "", timedOut: false) }
        // ssh takes the first value it is given. An open connection needs no way there, and a new one would fail at once.
        return LinkReply(await Shell.run("/usr/bin/ssh", ["-o", "ProxyCommand=/usr/bin/false"] + options(host) + ["-T", name(host), Quote.command(command)], input: input, env: await env(), timeout: timeout, most: Self.mostAnswer))
    }
    public func fetch(_ host: String, folder: String, files: [String], into: URL, timeout: TimeInterval) async -> LinkReply { await rsync(host, folder, files, into, timeout) }
    public func resume(_ host: String, folder: String, file: String, into: URL, timeout: TimeInterval) async -> LinkReply { await rsync(host, folder, [file], into, timeout, Self.goOn) }
    /// macOS's rsync takes away what it has when it is stopped during a plain --append. In place and partial, every byte that came stays.
    static let goOn = ["--append", "--inplace", "--partial"]
    private func rsync(_ host: String, _ folder: String, _ files: [String], _ into: URL, _ timeout: TimeInterval, _ how: [String] = []) async -> LinkReply {
        let list = FileManager.default.temporaryDirectory.appending(path: "agenthelper-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: list) }
        do { try Data(files.map { "./" + $0 }.joined(separator: "\n").appending("\n").utf8).write(to: list) } catch { return .init(status: 1, out: "", err: error.localizedDescription, timedOut: false) }
        let ssh = "/usr/bin/ssh " + options(host).map(Quote.word).joined(separator: " ")
        // ./ because rsync takes a line that starts with # or ; for a remark. Links are not followed: the folder is given by its true path, and a chat swapped for a link after it was listed must not lead elsewhere. --timeout: a connection that dies must not hang the sync.
        return LinkReply(await Shell.run("/usr/bin/rsync", Self.fetchArguments(list: list, ssh: ssh, host: name(host), folder: folder, into: into, how: how), env: await env(), timeout: timeout, most: Self.mostAnswer))
    }
    /// rsync writes the command for the far Mac from these. `agentbar peer-gate` there knows it as PeerScripts.Shape.fetch.
    static func fetchArguments(list: URL, ssh: String, host: String, folder: String, into: URL, how: [String] = []) -> [String] {
        ["-rt", "--timeout=60"] + how + ["--files-from=\(list.path)", "-e", ssh, "\(host):\(Quote.ascii(Quote.word(folder + "/")))", into.path + "/"]
    }

    public func stream(_ host: String, _ command: [String]) async -> LinkStream? {
        let o = own[host].map { Self.quiet + way(host) + Self.ownOptions + linkOptions() + ["-o", "ControlPath=\"\($0)\""] } ?? options(host), quick = await env()
        let open = await Shell.run("/usr/bin/ssh", o + ["-O", "check", name(host)], env: quick, timeout: 2), set = await Shell.run("/usr/bin/ssh", ["-G", name(host)], env: quick, timeout: 2)
        let carrier = (open.out + open.err).firstMatch(of: #/pid=(\d+)/#).flatMap { Int32($0.1) }
        return LinkStream(tool: "/usr/bin/ssh", args: o + ["-T", name(host), Quote.command(command)], env: quick, carrier: carrier, compresses: set.out.contains("\ncompression yes"))
    }
    public func long(_ host: String, _ command: [String]) async -> LinkStream? {
        LinkStream(tool: "/usr/bin/ssh", args: options(host) + ["-T", name(host), Quote.ascii(Quote.command(command))], env: await env(), carrier: nil)
    }

    private var own: [String: String] = [:]        // host -> the socket of the connection for a test
    private static let ownOptions = ["-o", "ForwardAgent=no", "-o", "ClearAllForwardings=yes", "-o", "ControlMaster=auto", "-o", "ControlPersist=20"]
    public func openOwn(_ host: String) async -> Bool {
        let name = self.name(host); guard TailWay(host) == nil, Quote.isPlainHost(name), let c = controlPath(host, "t-") else { return false }; let quick = await env()
        if OtherWay.over(host) != nil, await alias(name) == nil { return false }
        guard Self.asksNobody(await Shell.run("/usr/bin/ssh", ["-G", name], env: quick, timeout: 3).out, socket: quick["SSH_AUTH_SOCK"] ?? ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]) else { return false }
        guard await Shell.run("/usr/bin/ssh", Self.quiet + way(host) + Self.ownOptions + linkOptions() + ["-o", "ControlPath=\"\(c)\"", "-T", name, Quote.command(PeerScripts.alive)], env: quick, timeout: 6).ok else { return false }
        own[host] = c; return true
    }
    public func closeOwn(_ host: String) async {
        guard let c = own.removeValue(forKey: host) else { return }
        _ = await Shell.run("/usr/bin/ssh", Self.quiet + ["-O", "exit", "-o", "ControlPath=\"\(c)\"", name(host)], timeout: 2)
    }
    /// 1Password and others like it ask for each new connection, and a security key wants to be touched. macOS's own agent and a key in a file do not.
    static func asksNobody(_ said: String, socket: String?, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        let all = said.split(separator: "\n").map { $0.split(separator: " ", maxSplits: 1).map(String.init) }.filter { $0.count == 2 }; guard !all.isEmpty else { return false }
        func has(_ k: String) -> [String] { all.filter { $0[0] == k }.map { $0[1] } }
        let agent = has("identityagent").first.flatMap { $0 == "SSH_AUTH_SOCK" ? nil : $0 } ?? socket ?? ""
        return (agent.isEmpty || agent == "none" || agent.contains("/com.apple.launchd.")) && has("pkcs11provider").allSatisfy { $0 == "none" } && !has("identityfile").contains { $0.hasSuffix("_sk") && exists(NSString(string: $0).expandingTildeInPath) }
    }

    /// Every ssh here: never a question, never a long wait. Host keys are checked as usual.
    static let quiet = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=4"] + SSHDefaults.keyExchange
    /// Seconds without a word before ssh asks whether the other side is still there. Every one of these wakes both Macs and their network, day and night. A question that
    /// gets no answer has a limit of its own and closes a dead connection itself, and a Mac that wakes or changes its network opens new ones. So this is only for the
    /// other Mac going away without a word. One question without an answer for as long again ends it: 120 seconds after the last word.
    static let stillThere = 60
    /// Longer than the slowest round of a quiet Mac (three minutes). A connection that closes between two rounds costs a new sign-in and five commands each time.
    static let keptOpen = 240
    private func way(_ host: String) -> [String] { OtherWay.options(host, alias: OtherWay.over(host).flatMap { aliases[$0] } ?? "unknown.invalid") }
    func options(_ host: String) -> [String] {
        let way = self.way(host)
        var o = Self.quiet + way + ["-o", "ServerAliveInterval=\(Self.stillThere)", "-o", "ServerAliveCountMax=1", "-o", "ForwardAgent=no", "-o", "ClearAllForwardings=yes"]
        if useOwners[host] != true, let c = controlPath(host) { o += ["-o", "ControlMaster=auto", "-o", "ControlPersist=\(Self.keptOpen)", "-o", "ControlPath=\"\(c)\""] }
        else if !way.isEmpty { o += ["-o", "ControlMaster=no", "-o", "ControlPath=none"] }          // never the owner's connection to another address
        return o + linkOptions()
    }
    /// The app's own key, once linking has made it, after the owner's keys, and the other Macs' host keys beside the owner's known_hosts.
    /// ssh drops its usual key files as soon as one is named, so the owner's that are there are named first. Host keys are still checked.
    /// ssh reads % and \ in these values itself, so a folder with them, or with ", is left alone.
    func linkOptions() -> [String] {
        let fm = FileManager.default
        func fit(_ p: String) -> Bool { !p.contains("%") && !p.contains("\"") && !p.contains("\\") && !p.unicodeScalars.contains { $0.value < 32 } }
        guard fit(key.path), fit(knownHosts.path), fm.fileExists(atPath: key.path) else { return [] }
        let own = Self.usualKeys.filter { fm.fileExists(atPath: sshHome + "/.ssh/" + $0) }.flatMap { ["-o", "IdentityFile=\"~/.ssh/\($0)\""] }
        return own + ["-o", "IdentityFile=\"\(key.path)\"", "-o", "UserKnownHostsFile=\"~/.ssh/known_hosts\" \"~/.ssh/known_hosts2\" \"\(knownHosts.path)\""]
    }
    /// The files ssh tries by itself when none is named, in its order.
    static let usualKeys = ["id_rsa", "id_ecdsa", "id_ecdsa_sk", "id_ed25519", "id_ed25519_sk", "id_xmss", "id_dsa"]
    /// A Unix socket path has room for 104 bytes and ssh adds 17 of its own while connecting.
    private func controlPath(_ host: String, _ kind: String = "c-") -> String? {
        let p = base.appending(path: kind + Text.shortHash(host)).path
        return p.utf8.count + 18 < 104 && !p.contains("%") && !p.contains("\"") ? p : nil
    }
    /// launchd normally passes SSH_AUTH_SOCK on. If not, ask launchd, then try 1Password's own socket.
    public static let agentSocketHere: @Sendable () async -> String? = {
        // The one launchd passed on is used as it is, and not looked for again.
        if let s = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"], !s.isEmpty { return s }
        let s = await Shell.run("/bin/launchctl", ["getenv", "SSH_AUTH_SOCK"], timeout: 3).out.trimmingCharacters(in: .whitespacesAndNewlines)
        let onePassword = NSHomeDirectory() + "/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
        return !s.isEmpty ? s : FileManager.default.fileExists(atPath: onePassword) ? onePassword : nil
    }
    /// Looked up once, and again a minute later while none was found: an agent may start after the helper.
    func env() async -> [String: String] {
        if lookedForAgent.map({ agentSocket == nil && clock().timeIntervalSince($0) > 60 }) ?? true {
            lookedForAgent = clock(); agentSocket = await lookUpAgent()
        }
        return agentSocket.map { ["SSH_AUTH_SOCK": $0] } ?? [:]
    }
    /// After the agent did not sign, it is looked up again. True when that found another one.
    func agentChanged(after r: LinkReply) async -> Bool {
        guard Why.needsApproval(r) else { return false }
        let used = agentSocket; lookedForAgent = nil
        return await env()["SSH_AUTH_SOCK"].map { $0 != used } ?? false
    }
}

/// A plain reason for a failed connection, from what ssh said.
enum Why {
    static func notReached(_ r: LinkReply, host: String) -> String {
        let e = r.err.lowercased(), h = TailWay.label(host)
        if needsApproval(r) { return "The SSH key for \(h) was not approved. Unlock 1Password on this Mac and allow it, then sync again." }
        // ssh gives both lines when a key has changed, and this is the one that matters.
        if e.contains("identification has changed") { return "The SSH key for \(h) changed. Nothing was sent. Check the key on that Mac before trusting it." }
        if e.contains("host key verification failed") { return "\(h) is not a known host yet. Connect to it once in Terminal and check its key." }
        if e.contains("permission denied") { return "\(h) refused this Mac's SSH key." }
        if e.contains("could not resolve") { return "\(h) was not found on this network." }
        if e.contains("connection refused") { return "\(h) is on, but Remote Login is off." }
        if r.timedOut || e.contains("timed out") || e.contains("no route") || e.contains("host is down") || e.contains("unreachable") { return "\(h) did not answer. It may be asleep or on another network." }
        return "\(h) could not be reached."
    }
    static func needsApproval(_ r: LinkReply) -> Bool { let e = r.err.lowercased(); return e.contains("signing failed") || e.contains("communication with agent failed") || e.contains("agent refused") }
}
