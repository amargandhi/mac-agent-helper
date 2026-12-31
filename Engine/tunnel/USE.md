# WireGuard from ProxyKit

Keep this mode disabled until the platform tests and app integration checks below pass. The example is complete for the child and the authenticated route. The supplied app has no SplitProxy source or mandatory app routing mechanism. A proxy cannot stop an app from making its own connections.

## Build and pins

From this workspace on Apple silicon run

```sh
source ./env.sh
SANDBOX_TEST=1 ./tunnel/build.sh "$(command -v go)"
(cd tunnel && shasum -a 256 -c SHA256SUMS)
```

Run `./tunnel/build.sh "$(command -v go)"` for the offline checks alone. Before compiling, it takes vendor.patch off a copy of vendor and requires the result to be the supplied tree. It then runs the anonymous local transport tests and typechecks and exercises the Swift block, but skips the sandbox and loopback tests. The platform run needs loopback UDP, process inspection and permission to apply sandbox-exec. It checks that the stripped release rejects loopback settings. A test executable maps the connected loopback socket to a synthetic public endpoint to exercise the whole data path. No loopback switch is compiled into the release. Never launch unconfined on failure.

Ship only the engine and profile beside the trusted helper. The constants below match this offline, ad hoc signed arm64 build. For a changed build, independently review the exact linked files. The Swift test deliberately fails on stale pins. For release, finish signing first, then take both SHA-256 values and the **running architecture's CDHash** from the final files.

```sh
cd tunnel
shasum -a 256 engine engine.sb
codesign --verify --strict engine
codesign -dvvv --arch arm64 engine 2>&1 | grep '^CDHash='
```

Compile the three values into the trusted parent. Rebuild and test that signed pair separately. Signing can change both executable hashes. Never load pins from the install directory at runtime. Protect the helper, its install tree and every ancestor from replacement. Use absolute local file URLs. Pass the checked profile bytes directly, and the real path string returned by realpath to both sandbox-exec and its ENGINE parameter. Checking the file alone leaves a swap window. The parent also checks the running guest and holds the child PID unreaped through the write.

## Fail closed in the app

**From switch-on until the owner switches off, every failure must leave matching apps blocked. Never try direct.** Keep this rule independent of engine availability, the saved blockIfDown flag and the validity of the current profile.

1. Use one dedicated loopback CONNECT listener for selected apps, with mandatory proxy use and no DIRECT alternative. Persist the owner's enabled intent and the last protected selection. Start in the blocked state before loading rules. On first enable, hold app launches and quiesce existing direct sessions until the settings have been verified. If the app cannot be held, can ignore its proxy or cannot authenticate, refuse coverage. A missing listener, a port held by another process or unavailable enforcement must prevent launching the app. Do not give credentials to an unverified listener.
2. Retain one WGRoute and call observe() once on the main actor. On the helper's serial configuration queue use enable(bindOrReuse:validate:installAndVerify:). Bind the blocking listener first or reuse the existing one. Keep old listeners and mandatory settings during changes. Validate the complete replacement, then install and verify protection before releasing apps. Failure at any stage leaves the route blocked. For async installer code hold the existing ProxyEngine transaction lock across the same sequence. Call block() before the first suspension and on any later loss of enforcement. Do not call teardown, restore, direct fallback or the normal bootstrap recovery branch on a WireGuard error, restart, crash or helper shutdown. Keep a blocked listener alive when possible. Only an explicit owner-off operation may restore settings, retire the listener and call ownerOff().
3. Deliver route.credential privately to the selected client as a per-session Basic proxy credential. Never put it in a log, command line, URL, PAC or shared environment. It authorises a bearer, so protect it from other local users. Rotate on a new session. Require it on every CONNECT. Use the header string returned by Socket.header(), without the blank line. On a worker, call route.open(header) before sending HTTP 200. Reject any exception with a proxy error or close. Relay only the returned socket with Socket.relay. Never forward proxy credentials. Pass only approved domains, prefixing a dot for SplitRules suffix semantics. All other destinations on this listener are refused.
4. Replace the wireproxy, temporary configuration, local SOCKS and Upstream.dial branch for this mode. Avoid listener-served PAC, system-wide proxy changes, NO_PROXY exceptions and plain environment-only routing. An unavailable PAC can cause a direct connection. A local process can also take a port after a crash. Mandatory app policy must survive helper failure and prevent a new untrusted listener from taking over, or the app must stay stopped. A system-wide guarantee needs independent enforcement outside this engine. The reference installer cannot supply it.

## Keychain

Use a dedicated signed identity and private data protection Keychain access group. Verify the provisioning profile, application identifier and keychain-access-groups entitlement for the helper. On a disposable signed installation, test add, read, lock, wrong identity and deletion using a dummy item. Use a fresh unique opaque profile ID on import. Missing entitlement, duplicate, denial, lock or wrong length must block activation. Do not fall back to a file, plaintext Secrets, the legacy Keychain or a prompt in the background. Store only the profile ID and approved public settings. Protect the provider original separately. Swift Data and Keychain bridging can leave unerasable copies.

## Descriptor contract

| Child fd | Parent supplies | Lifetime |
|---|---|---|
| 0 | Read end of an anonymous pipe | One settings message ending at EOF. Close the writer promptly. |
| 1 | Write end of a separate anonymous pipe | Parent continuously drains short LF-terminated status lines. |
| 2 | Open /dev/null for writing | Swallows runtime diagnostics. |
| 3 | Child end of a blocking AF_UNIX SOCK_STREAM socket pair | Only the helper owns the opposite end. Shut it down to stop. |
| 4 | Connected UDP socket | Parent connects to the numeric server with no lookup and drops all its copies after launch. |

Use an empty environment and no engine arguments. Never give other children these descriptors. Use POSIX_SPAWN_CLOEXEC_DEFAULT on **every launch in the helper**, including unrelated children. Never use plain fork or plain posix_spawn. Setting FD_CLOEXEC after socketpair, socket or pipe creation leaves a race. The engine watches the original parent with kqueue even if another process holds a duplicate. Never pass an application socket directly. The helper creates a fresh pair for every stream.

### Settings

The first 32 bytes are the raw WireGuard private key. The next 32 are the raw server public key.

    PrivateKey[32] || PublicKey[32] || (0x00 || PresharedKey[32] || 0x00)? || ASCII

Append exactly six non-empty ASCII fields separated by single spaces, with no terminator. The complete write is at most 4,096 bytes. The following example shows just the public suffix, on one line.

```text
1.2.3.4:51820 10.8.0.2,fd00::2 10.8.0.1,fd00::1 api.example.com,.example.org 1280 0
```

1. Supply the approved server as a canonical numeric IP and port 1–65535. Bracket IPv6 only in this field. Select the endpoint at import. Do not resolve provider names in the helper. Use only a public unicast endpoint. Loopback is refused.
2. Supply one tunnel address per available family, at most two, comma-separated. Strip the prefix length when importing a provider address.
3. Supply one or two distinct numeric tunnel resolvers reachable with those families. Private DNS is supported. Neither may be a local tunnel address.
4. Supply 1–32 unique rules. A bare name matches exactly. A leading dot includes the apex and dotted descendants. Use lower-case ASCII labels of 1–63 bytes, letters, digits and interior hyphens only. Require at least two labels, a letters-only final label of at least two bytes, no final dot and at most 253 bytes overall excluding the rule marker. The engine refuses .local and .localhost. Keep the list narrow and never put a public suffix in it.
5. Supply MTU 1280–1420, or 0 for 1280.
6. Supply persistent keepalive in seconds, 10–120. Use 25 unless the owner’s file names another number, also when it says 0 or nothing. With 0 (off), a router forgets a quiet connection and a slow model reply is lost.

Use canonical decimal numbers and compressed, lower-case IP text. No zones, mapped addresses, spaces within lists, extra fields or comments. Change any setting by stopping and launching a fresh child.

### Opening a stream

Write a single unsigned length byte and that many hostname bytes on the client end of a new socket pair. Send exactly one byte `01` and one SCM_RIGHTS descriptor for the other end on fd 3. Keep both local descriptors alive until the reply. A single zero byte on the client stream means connected. EOF, a timeout or any other byte means failure. Only then start the bidirectional relay. There is no verb, port, address type, authentication exchange or UDP command. Subsequent bytes are opaque application data.

### Status and recovery

| Word on fd 1 | Meaning |
|---|---|
| `ready` | Local setup succeeded. No proof of a handshake or exit location. |
| `server not answering` | An open ran out of time and no packet came from the server while it waited. For display only. Never count these or restart because of them. |
| `refused settings` | Startup or configuration rejected. Remain blocked until reconfigured. |
| `stopped` | Channel lost or malformed, parent death, memory cut-off, lost tunnel or lost local address. EOF or unexpected output also ends the launch. |

Read status asynchronously. Output is non-blocking and can be lost. **The engine alone decides that the tunnel is lost, and says so by stopping.** Swift keeps the same child through any number of warnings and replaces a stopped one, including on EOF without a final word. A successful open resets the restart delay. Always discard callbacks from an earlier launch.

* **A dead site costs only its own request.** DNS and TCP share nine seconds, then that stream closes. Other connections carry on. The parent waits up to twelve seconds for the acknowledgement.
* **A lost tunnel is noticed in about 15 seconds on a fresh engine, or 30 on an established one.** WireGuard repeats an unanswered handshake every five seconds or so. The engine stops at the fourth if no packet has come from the server since the first. An established tunnel starts that handshake about 15 seconds after sending data that nobody answers. Add the restart delay of three seconds or more. With keepalive off, an idle tunnel is not checked, because the engine sends no probes of its own. If the server answers but its route onward is broken, sites stay unreachable and the engine does not stop.
* A send that fails because the Mac no longer has the socket's address stops the engine at once. Every other send or receive error counts as one lost packet, so a full Wi-Fi queue ends nothing. If all sends keep failing, the handshake rule above stops the engine.
* Wake forces replacement. On a path change, compare the local address of a fresh connected UDP socket to the approved numeric endpoint. This sends no packet. Ignore a port change alone. On loss, a different source address or a failed probe, invalidate the launch. Wait for a satisfied path and three quiet seconds. Repeated unsuccessful launches back off to 60 seconds. An eight-second readiness deadline covers stalled startup after delivery. The sole waiter polls during shutdown, sends SIGKILL after two seconds if necessary and reaps before releasing the PID. Keep normal SIGCHLD handling and no competing reaper.

Limit admissions at the listener too. The engine allows 32 streams at once.

| When | The place is freed |
|---|---|
| Nothing moves either way | After 15 minutes |
| The client closes, or finishes sending | After 4 seconds, even if the site is still replying |
| The site finishes and the client lingers | After 30 seconds, even if the client keeps sending |
| An upload stops moving, client still there | After 30 to 34 seconds |
| An upload stops moving, client gone | Within about 4 seconds |

A client may pause reading a download for up to 15 minutes. So a site that has finished cannot free the place while its client neither reads nor closes. Keep a model request open while waiting for the reply. If the engine holds 64 MiB of memory it stops and drops every connection. Retry only with a fresh engine and never replay an application request automatically.

Before enabling this mode, run the platform build above on the target macOS. Test a real sleep and network change during an upload, the provider and DNS, the signed Keychain flow, SplitProxy authentication and mandatory blocking through every failure.

## Swift 6 helper

Use this entire block in the same module as Socket, Destination, HTTPRequest and ProxyError. The build compiles it with the supplied types. In the supplied Socket+Relay qualify the global call as Darwin.send(to, …) to avoid the Swift 6 name collision. Keep blocking work off the main actor. The listener, app controls and settings transactions above are integration responsibilities.

```swift
import Darwin
import Foundation
import Security
import CryptoKit
import Network
import AppKit
import LocalAuthentication

private let wgBinary = "3f5c25253da54b9a8b9ba2230451edf14bde29e055ff202c51825797dc86f940"
private let wgSandbox = "4cb4f971e6d08d7d0be37c5fbb8fab3246cd06b49876712b17b3d7a9a5d1a298"
private let wgCDHash = "1de7c2b5b3e7e404048cb9fa8311943be8b73a8b"

private func requireWG(_ ok: Bool) throws {
    if !ok { throw ProxyError.unavailable }
}

private func wgItem(_ profile: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword,
     kSecAttrService as String: "AgentHelper.WireGuard.v1",
     kSecAttrAccount as String: profile,
     kSecUseDataProtectionKeychain as String: true,
     kSecAttrSynchronizable as String: false]
}

func storeWGKey(_ raw: inout Data, profile: String) throws {
    defer { raw.resetBytes(in: raw.startIndex..<raw.endIndex) }
    try requireWG(raw.count == 32)
    var item = wgItem(profile)
    item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    item[kSecValueData as String] = raw
    try requireWG(SecItemAdd(item as CFDictionary, nil) == errSecSuccess)
}

private func privateWGKey(_ profile: String) throws -> Data {
    var item = wgItem(profile)
    let context = LAContext()
    context.interactionNotAllowed = true
    item[kSecUseAuthenticationContext as String] = context
    item[kSecReturnData as String] = true
    item[kSecMatchLimit as String] = kSecMatchLimitOne
    var object: CFTypeRef?
    let result = SecItemCopyMatching(item as CFDictionary, &object)
    return try wgKeyResult(result, object)
}

private func wgKeyResult(_ result: OSStatus, _ object: CFTypeRef?) throws -> Data {
    guard result == errSecSuccess, let bytes = object as? Data, bytes.count == 32 else { throw ProxyError.unavailable }
    return bytes
}

private func wgPair() throws -> (Socket, Socket) {
    var f: [Int32] = [-1, -1]
    try requireWG(socketpair(AF_UNIX, SOCK_STREAM, 0, &f) == 0)
    let a = try Socket(f[0]), b = try Socket(f[1])
    for s in [a, b] {
        try requireWG(fcntl(s.fd, F_SETFD, FD_CLOEXEC) == 0)
        var yes: Int32 = 1
        try requireWG(setsockopt(s.fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4) == 0)
    }
    return (a, b)
}

private func wgUDP(_ ip: String, _ port: UInt16) throws -> Socket {
    try requireWG(port != 0 && !ip.utf8.contains(0))
    func connected<T>(_ a: inout T, _ family: Int32) throws -> Socket {
        let s = try Socket(Darwin.socket(family, SOCK_DGRAM, IPPROTO_UDP))
        try requireWG(fcntl(s.fd, F_SETFD, FD_CLOEXEC) == 0)
        let result = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(s.fd, $0, socklen_t(MemoryLayout<T>.size))
            }
        }
        try requireWG(result == 0)
        return s
    }
    var v4 = sockaddr_in()
    v4.sin_len = UInt8(MemoryLayout.size(ofValue: v4))
    v4.sin_family = sa_family_t(AF_INET)
    v4.sin_port = port.bigEndian
    if inet_pton(AF_INET, ip, &v4.sin_addr) == 1 { return try connected(&v4, AF_INET) }
    var v6 = sockaddr_in6()
    v6.sin6_len = UInt8(MemoryLayout.size(ofValue: v6))
    v6.sin6_family = sa_family_t(AF_INET6)
    v6.sin6_port = port.bigEndian
    try requireWG(inet_pton(AF_INET6, ip, &v6.sin6_addr) == 1)
    return try connected(&v6, AF_INET6)
}

private func wgSpawn(_ tool: String, _ arguments: [String],
                     _ sources: [(Int32, Int32)]) throws -> pid_t {
    var actions: posix_spawn_file_actions_t?
    var attr: posix_spawnattr_t?
    try requireWG(posix_spawn_file_actions_init(&actions) == 0)
    defer { posix_spawn_file_actions_destroy(&actions) }
    try requireWG(posix_spawnattr_init(&attr) == 0)
    defer { posix_spawnattr_destroy(&attr) }
    try requireWG(posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0)
    var copies: [Int32] = []
    defer { for fd in copies { Darwin.close(fd) } }
    for (src, dst) in sources {
        let copy = fcntl(src, F_DUPFD_CLOEXEC, 5)
        try requireWG(copy >= 5)
        copies.append(copy)
        try requireWG(posix_spawn_file_actions_adddup2(&actions, copy, dst) == 0)
    }
    try requireWG(posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0) == 0)
    var argv = ([tool] + arguments).map { strdup($0) }
    defer { for arg in argv { free(arg) } }
    try requireWG(argv.allSatisfy { $0 != nil })
    argv.append(nil)
    var env: [UnsafeMutablePointer<CChar>?] = [nil]
    var pid: pid_t = 0
    try requireWG(posix_spawn(&pid, tool, &actions, &attr, &argv, &env) == 0)
    return pid
}

private func wgPath(_ url: URL) throws -> String {
    guard url.isFileURL, !url.path.utf8.contains(0),
          let p = realpath(url.path, nil) else { throw ProxyError.unavailable }
    defer { free(p) }
    guard let path = String(validatingCString: p) else { throw ProxyError.unavailable }
    return path
}

private func wgCheck(_ path: String, _ expected: String) throws -> Data {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    try requireWG(digest == expected)
    return data
}

private func wgWrite(_ fd: Int32, _ data: Data) throws {
    try data.withUnsafeBytes { bytes in
        var i = 0
        while i < bytes.count {
            let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: i), bytes.count - i)
            if n < 0 && errno == EINTR { continue }
            try requireWG(n > 0)
            i += n
        }
    }
}

private func wgPass(_ channel: Socket, _ stream: Socket) throws {
    // Darwin arm64 CMSG_LEN(4) and CMSG_SPACE(4) are both 16.
    try requireWG(MemoryLayout<cmsghdr>.size == 12)
    var rights = [UInt32(16), UInt32(SOL_SOCKET), UInt32(SCM_RIGHTS), UInt32(stream.fd)]
    var tag: UInt8 = 1
    try withUnsafeMutablePointer(to: &tag) { b in
        var io = iovec(iov_base: b, iov_len: 1)
        try withUnsafeMutablePointer(to: &io) { i in
            try rights.withUnsafeMutableBytes { r in
                var msg = msghdr()
                msg.msg_iov = i
                msg.msg_iovlen = 1
                msg.msg_control = r.baseAddress
                msg.msg_controllen = socklen_t(r.count)
                var n: Int
                repeat { n = sendmsg(channel.fd, &msg, 0) } while n < 0 && errno == EINTR
                try requireWG(n == 1)
            }
        }
    }
}

private func wgRunning(_ pid: pid_t, _ hash: String) throws {
    var rule: SecRequirement?
    let text = "cdhash H\"\(hash)\""
    guard SecRequirementCreateWithString(text as CFString, [], &rule) == errSecSuccess,
          let rule else { throw ProxyError.unavailable }
    // sandbox-exec first has to exec the engine in this same process.
    let end = DispatchTime.now() + 2
    repeat {
        var code: SecCode?
        if SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary,
                                          [], &code) == errSecSuccess, let code,
           SecCodeCheckValidity(code, [], rule) == errSecSuccess { return }
        usleep(20_000)
    } while DispatchTime.now() < end
    throw ProxyError.unavailable
}

private func wgDeliver(_ pid: pid_t, _ fd: Int32, _ key: Data) throws {
    try wgRunning(pid, wgCDHash)
    try wgWrite(fd, key)
}

private func wgLocal(_ socket: Socket) throws -> Data {
    var addr = sockaddr_storage()
    var size = socklen_t(MemoryLayout.size(ofValue: addr))
    let rc = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socket.fd, $0, &size) }
    }
    try requireWG(rc == 0 && size >= 4)
    return withUnsafeBytes(of: addr) { Data($0.prefix(2)) + Data($0[4..<Int(size)]) } // exclude port
}

struct WGSettings: Sendable {
    let directory: URL, profileID: String, peer: Data, ip: String, port: UInt16
    let local: [String], dns: [String], rules: [String]
    var mtu = 0, keep = 25
}

// The serial queue owns stopping and is this child's only waiter.
private final class WGLink: @unchecked Sendable {
    let channel: Socket, address: Data, pid: pid_t
    private let queue = DispatchQueue(label: "wg.wait")
    private var stopping = false

    init(_ socket: Socket, _ address: Data, _ pid: pid_t) {
        self.channel = socket
        self.address = address
        self.pid = pid
    }

    func stop() {
        channel.interrupt()
        queue.async {
            guard !self.stopping else { return }
            self.stopping = true
            self.reap(by: .now() + 2)
        }
    }

    private func reap(by end: DispatchTime) {
        var result: pid_t
        repeat { result = waitpid(pid, nil, WNOHANG) } while result < 0 && errno == EINTR
        guard result == 0 else { return }
        if DispatchTime.now() < end {
            queue.asyncAfter(deadline: min(end, .now() + .milliseconds(50))) { self.reap(by: end) }
        } else {
            _ = kill(pid, SIGKILL)
            while waitpid(pid, nil, 0) < 0 && errno == EINTR {}
        }
    }

    func open(_ target: Destination) throws -> Socket {
        let name = Array(target.host.utf8)
        try requireWG(target.port == 443 && (1...253).contains(name.count))
        let (client, other) = try wgPair()
        var timeout = timeval(tv_sec: 12, tv_usec: 0)
        try requireWG(setsockopt(client.fd, SOL_SOCKET, SO_RCVTIMEO, &timeout,
                                 socklen_t(MemoryLayout<timeval>.size)) == 0)
        try client.send([UInt8(name.count)] + name)
        try withExtendedLifetime(other) {
            try wgPass(channel, other)
            let reply = try client.read(1)
            try requireWG(reply == [0])
        }
        return client
    }

    static func start(_ s: WGSettings, status: @escaping @Sendable (String) -> Void) throws -> WGLink {
        let exe = try wgPath(s.directory.appendingPathComponent("engine"))
        _ = try wgCheck(exe, wgBinary)
        let sb = try wgCheck(wgPath(s.directory.appendingPathComponent("engine.sb")), wgSandbox)
        let ip = s.ip, port = s.port, peer = s.peer
        let local = s.local, dns = s.dns, rules = s.rules, mtu = s.mtu, keep = s.keep
        let endpoint = ip.contains(":") ? "[\(ip)]:\(port)" : "\(ip):\(port)"
        let lists = [local, dns, rules]
        for token in lists.flatMap({ $0 }) + [ip] {
            try requireWG(!token.isEmpty && token.utf8.allSatisfy { (33...126).contains($0) && $0 != 44 })
        }
        let tail = Data(([endpoint] + lists.map { $0.joined(separator: ",") } +
                         [String(mtu), String(keep)]).joined(separator: " ").utf8)
        try requireWG(tail.count <= 4032 && peer.count == 32)
        let udp = try wgUDP(ip, port)
        let address = try wgLocal(udp)
        let (mine, child) = try wgPair()
        // Socket.init sets an eight-second read timeout even on idle channels.
        var forever = timeval()
        for fd in [child.fd, udp.fd] {
            for opt in [SO_RCVTIMEO, SO_SNDTIMEO] {
                try requireWG(setsockopt(fd, SOL_SOCKET, opt, &forever,
                                         socklen_t(MemoryLayout<timeval>.size)) == 0)
            }
        }
        let input = Pipe(), output = Pipe()
        let writer = input.fileHandleForWriting
        for h in [input.fileHandleForReading, writer, output.fileHandleForReading, output.fileHandleForWriting] {
            try requireWG(fcntl(h.fileDescriptor, F_SETFD, FD_CLOEXEC) == 0)
        }
        try requireWG(fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0)
        var secret = try privateWGKey(s.profileID)
        defer { secret.resetBytes(in: secret.startIndex..<secret.endIndex) }
        let pid = try withExtendedLifetime((child, udp)) {
            try wgSpawn("/usr/bin/sandbox-exec",
                        ["-D", "ENGINE=" + exe, "-p", String(decoding: sb, as: UTF8.self), exe],
                        [(input.fileHandleForReading.fileDescriptor, 0),
                         (output.fileHandleForWriting.fileDescriptor, 1),
                         (child.fd, 3), (udp.fd, 4)])
        }

        let link = WGLink(mine, address, pid)
        do {
            try input.fileHandleForReading.close()
            try output.fileHandleForWriting.close()
            // No waiter can release this PID until verification and delivery finish.
            try wgDeliver(pid, writer.fileDescriptor, secret)
            secret.resetBytes(in: secret.startIndex..<secret.endIndex)
            try wgWrite(writer.fileDescriptor, peer)
            try wgWrite(writer.fileDescriptor, tail)
            try writer.close()
        } catch {
            try? writer.close()
            link.stop()
            throw ProxyError.unavailable
        }
        let reader = output.fileHandleForReading
        DispatchQueue.global().async {
            var b: UInt8 = 0, line = [UInt8]()
            while true {
                let n = Darwin.read(reader.fileDescriptor, &b, 1)
                if n < 0 && errno == EINTR { continue }
                guard n == 1, line.count < 32 else { break }
                if b != 10 { line.append(b); continue }
                let word = String(decoding: line, as: UTF8.self)
                guard ["ready", "server not answering", "refused settings", "stopped"].contains(word) else { break }
                if word == "stopped" { break }
                status(word)
                line.removeAll(keepingCapacity: true)
            }
            link.stop()
            status("stopped")
        }
        return link
    }
}

private struct WGRecovery {
    var delay = 3

    mutating func attempted() { delay = min(delay * 2, 60) }
}

// A dedicated, authenticated CONNECT listener calls only this route.
final class WGRoute: @unchecked Sendable {
    private let q = DispatchQueue(label: "wg.route")
    private let monitor = NWPathMonitor()
    private var observer: NSObjectProtocol?
    private var settings: WGSettings?
    private var link: WGLink?
    private var generation = 0
    private var online = false
    private var ready = false
    private var recovery = WGRecovery()
    let credential = "wg:" + UUID().uuidString

    @MainActor func observe() {
        monitor.pathUpdateHandler = { [weak self] path in
            self?.network(path.status == .satisfied)
        }
        monitor.start(queue: q)
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
        ) { [weak self] _ in self?.wake() }
    }

    @MainActor func ownerOff() {
        block()
        monitor.cancel()
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    // Call before validation or any listener or settings change, even on boot.
    func block() {
        q.sync {
            settings = nil
            reset()
        }
    }

    // Serialise these transactions in the helper. Keep the listener and settings on error.
    func enable(bindOrReuse: () throws -> Void, validate: () throws -> WGSettings,
                installAndVerify: () throws -> Void) throws {
        block()
        try bindOrReuse()
        let approved = try validate()
        try installAndVerify()
        q.sync {
            settings = approved
            recovery = WGRecovery()
            reset()
        }
    }

    fileprivate func authorise(_ header: String) throws -> Destination {
        let auth = header.components(separatedBy: "\r\n").filter {
            $0.lowercased().hasPrefix("proxy-authorization:")
        }
        try requireWG(auth.count == 1 && auth[0].lowercased().hasPrefix("proxy-authorization: basic "))
        let request = try HTTPRequest(header)
        try requireWG(request.connect && request.code == credential && request.destination.port == 443)
        return request.destination
    }

    func open(_ header: String) throws -> Socket {
        let target = try authorise(header)
        guard let active = q.sync(execute: { ready ? link : nil }) else { throw ProxyError.unavailable }
        let socket = try active.open(target)
        try q.sync {
            try requireWG(ready && active === link)
            recovery = WGRecovery()
        }
        return socket
    }

    private func wake() { q.async { self.reset() } }

    private func network(_ up: Bool) {
        online = up
        if up, let s = settings, let link,
           let local = try? wgLocal(wgUDP(s.ip, s.port)), local == link.address { return }
        reset()
    }

    // Invalidate outstanding timers and callbacks before touching the child.
    private func reset() {
        generation &+= 1
        let ticket = generation
        ready = false
        link?.stop()
        link = nil
        guard online, let s = settings else { return }
        q.asyncAfter(deadline: .now() + .seconds(recovery.delay)) { [weak self] in
            guard let self, self.generation == ticket else { return }
            self.recovery.attempted()
            do {
                self.link = try WGLink.start(s) { [weak self] word in
                    self?.receive(word, ticket)
                }
                self.q.asyncAfter(deadline: .now() + 8) { [weak self] in
                    guard let self, self.generation == ticket, !self.ready else { return }
                    self.reset()
                }
            } catch {
                self.reset()
            }
        }
    }

    private func receive(_ word: String, _ ticket: Int) {
        q.async {
            guard self.generation == ticket else { return }
            switch word {
            case "ready" where !self.ready: self.ready = true
            case "server not answering": break // For display only. The engine decides when the tunnel is lost.
            case "refused settings":
                self.settings = nil
                self.reset()
            default: self.reset()
            }
        }
    }
}
```
