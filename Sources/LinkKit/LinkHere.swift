import Foundation
import Darwin
import IOKit
import SystemConfiguration
import HelperCore

/// Facts about this Mac that go into its card: who it is, where it can be reached, its host keys and whether Remote Login answers.
public struct LinkHere: Sendable, Equatable {
    public var uuid: String                 // IOPlatformUUID
    public var title: String                // the computer name, after Text.safe
    public var modelCode: String?           // hw.model
    public var user: String                 // NSUserName
    public init(uuid: String, title: String, modelCode: String? = nil, user: String) { self.uuid = uuid; self.title = title; self.modelCode = modelCode; self.user = user }

    /// Read from IOKit, SystemConfiguration and sysctl. nil when the hardware ID cannot be read.
    public static func probe() -> LinkHere? {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice")); guard s != 0 else { return nil }; defer { IOObjectRelease(s) }
        guard let u = IORegistryEntryCreateCFProperty(s, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String, LinkCheck.isUUID(u) else { return nil }
        let name = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? Host.current().localizedName ?? ""
        return .init(uuid: u, title: Text.safe(name, max: 40), modelCode: sysctlString("hw.model").map { Text.safe($0, max: 24) }, user: NSUserName())
    }
    static func sysctlString(_ name: String) -> String? {
        var n = 0; guard sysctlbyname(name, nil, &n, nil, 0) == 0, n > 0 else { return nil }
        var b = [CChar](repeating: 0, count: n); guard sysctlbyname(name, &b, &n, nil, 0) == 0 else { return nil }
        let s = String(cString: b); return s.isEmpty ? nil : s
    }

    // MARK: addresses

    /// Best first, at most 8: LocalHostName.local; private IPv4 on en*; IPv4 on utun* in 10/8, 172.16/12 and 100.64/10; the Tailscale name; the owner's extra names.
    /// Anything that is not a plain host name or address is left out. Repeats are left out, whatever their case.
    public static func addresses(localHostName: String?, interfaces: [(name: String, ipv4: String)], tailscale: String?, extra: [String]) -> [String] {
        var o: [String] = []
        func add(_ s: String) { let h = s.hasSuffix(".") ? String(s.dropLast()) : s; if LinkCheck.isHost(h), !o.contains(where: { $0.caseInsensitiveCompare(h) == .orderedSame }) { o.append(h) } }
        if let l = localHostName, !l.isEmpty { add(l + ".local") }
        for i in interfaces where i.name.hasPrefix("en") { if let p = octets(i.ipv4), p[0] == 10 || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 192 && p[1] == 168) { add(i.ipv4) } }
        for i in interfaces where i.name.hasPrefix("utun") { if let p = octets(i.ipv4), p[0] == 10 || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 100 && (64...127).contains(p[1])) { add(i.ipv4) } }
        if let t = tailscale { add(t) }
        for e in extra { add(e.trimmingCharacters(in: .whitespaces)) }
        return Array(o.prefix(8))
    }
    static func octets(_ a: String) -> [Int]? {
        let p = a.split(separator: ".", omittingEmptySubsequences: false); guard p.count == 4 else { return nil }
        let n = p.compactMap { $0.count <= 3 && $0.allSatisfy(\.isASCII) ? Int($0) : nil }; return n.count == 4 && n.allSatisfy { (0...255).contains($0) } ? n : nil
    }
    /// The IPv4 addresses of every interface that is up.
    static func interfaces() -> [(name: String, ipv4: String)] {
        var o: [(name: String, ipv4: String)] = [], p: UnsafeMutablePointer<ifaddrs>?; guard getifaddrs(&p) == 0 else { return o }; defer { freeifaddrs(p) }
        var c = p
        while let i = c?.pointee { c = i.ifa_next
            guard let a = i.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET), i.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var h = [CChar](repeating: 0, count: 64); guard getnameinfo(a, socklen_t(a.pointee.sa_len), &h, 64, nil, 0, NI_NUMERICHOST) == 0 else { continue }
            o.append((String(cString: i.ifa_name), String(cString: h)))
        }
        return o
    }
    static func localHostName() -> String? { SCDynamicStoreCopyLocalHostName(nil) as String? }
    /// The MagicDNS name, if Tailscale answers within 2 s.
    static func tailscaleName() async -> String? {
        let tool = Shell.find("tailscale") ?? ["/Applications/Tailscale.app/Contents/MacOS/Tailscale"].first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let tool else { return nil }
        let r = await Shell.run(tool, ["status", "--json"], timeout: 2, most: 4_000_000); guard r.ok,
              let o = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any], let me = o["Self"] as? [String: Any], let n = me["DNSName"] as? String, !n.isEmpty else { return nil }
        return n
    }
    static func probeAddresses(extra: [String], tailscale: Bool) async -> [String] {
        addresses(localHostName: localHostName(), interfaces: interfaces(), tailscale: tailscale ? await tailscaleName() : nil, extra: extra)
    }

    // MARK: host keys

    /// The SSH host public keys in `folder` (ssh_host_*_key.pub), as "type base64", sorted. Comments are left out.
    static func hostKeys(in folder: URL) -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        var o: Set<String> = []
        for n in names where n.hasPrefix("ssh_host_") && n.hasSuffix("_key.pub") {
            let u = folder.appending(path: n)
            guard let a = try? FileManager.default.attributesOfItem(atPath: u.path), (a[.size] as? NSNumber)?.intValue ?? .max < 16_384,
                  let t = try? String(contentsOf: u, encoding: .utf8), let k = LinkCheck.publicKey(t.trimmingCharacters(in: .whitespacesAndNewlines), types: LinkCheck.hostKeyTypes) else { continue }
            o.insert(k.plain)
        }
        return o.sorted()
    }

    // MARK: Remote Login

    /// Does something answer on `port` of 127.0.0.1? true: it accepted. false: refused. nil: no answer in time, or another error. Never asks systemsetup.
    public static func portAnswers(_ port: UInt16, timeout: TimeInterval = 1) -> Bool? {
        let fd = socket(AF_INET, SOCK_STREAM, 0); guard fd >= 0 else { return nil }; defer { close(fd) }
        var one: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)          // a program started meanwhile must not keep a connection to sshd open
        let flags = fcntl(fd, F_GETFL); guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return nil }
        var a = sockaddr_in(); a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if r == 0 { return true }
        if errno == ECONNREFUSED { return false }
        guard errno == EINPROGRESS else { return nil }
        var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let left = Int32(max(0, deadline.timeIntervalSinceNow * 1000).rounded(.up))
            let n = poll(&p, 1, left)
            if n < 0 && errno == EINTR && left > 0 { continue }
            guard n > 0 else { return nil }
            break
        }
        var e: Int32 = 0, l = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &l) == 0 else { return nil }
        return e == 0 ? true : e == ECONNREFUSED ? false : nil
    }

    // MARK: agentbar

    /// The installed MacAgentHelper command (once called agentbar): beside the running program first, then in the order the helper looks for it
    /// over SSH (PeerScripts.agentbar).
    static func findAgentbar() -> String? {
        var c: [String] = [], names = ["MacAgentHelper", "agentbar"]
        if let e = Bundle.main.executableURL?.resolvingSymlinksInPath() { c += names.map { e.deletingLastPathComponent().appending(path: $0).path } }
        let h = NSHomeDirectory(), apps = ProcessInfo.processInfo.environment["AGENTHELPER_APPS"] ?? "/Applications"
        c += names.map { "\(h)/.local/bin/\($0)" }
        for n in ["Mac Agent Helper", "Agent Helper"] { for d in [apps, "\(h)/Applications"] { c += names.map { "\(d)/\(n).app/Contents/MacOS/\($0)" } } }
        return c.first { FileManager.default.isExecutableFile(atPath: $0) && LinkCheck.isGatePath($0) }
    }
}
