# Tunnel security and test evidence

**Still to be proved: the finished app.** The sandbox, inherited UDP and process checks below ran on one Mac with macOS 27.2.1. A real sleep, a Wi-Fi change, a provider, live IPv6, release signing, the Keychain and app-wide blocking have not been tested. Keep WireGuard disabled until the checks in USE.md pass on each supported macOS version. Never retry without confinement.

## What the engine protects

The trusted parent selects one numeric server, one peer, tunnel addresses, DNS and a short set of host rules. The engine can carry TCP to port 443 through that peer. It cannot listen, change routes or switch to direct TCP. It relies on the helper, its install tree, the OS, build tools and supplied dependencies. Control of the helper, hostile privileged software, malicious build inputs and access to unlocked process memory are outside this protection.

The helper must enforce blocking from switch-on to explicit owner-off. The engine sees only traffic handed to it. No PAC, proxy variable or loopback port proves app coverage. Some clients use independent DNS, UDP, old connections or direct sockets. The reference installer cannot guarantee blocking through helper failure. USE.md requires mandatory enforcement or keeping those apps stopped. A private per-session credential limits the proposed CONNECT listener to its bearers. Loopback alone supplies no user or process authentication.

The WireGuard operator sees traffic patterns, destinations and tunnel DNS. The resolver is trusted for names, aliases and ownership of records. The engine checks the returned addresses but cannot detect a private route behind a public address, a provider-specific translation prefix or a cooperating relay. Use end-to-end TLS and verify hostnames. The engine does not inspect SNI, HTTP or certificates, and gives no assurance about exit identity or country.

## Inputs, identity and lifetime

* Only fds 0, 1, 3 and 4 carry data. The parent maps diagnostics to /dev/null. Launch with no extra arguments, environment or inherited handles. The loader and Go runtime run before main. FIFO mode cannot prove the parent created anonymous pipes. Settings must end at EOF within five seconds, including setup. A 4,097th byte fails. Keys are binary, followed by the strict six-field format in USE.md. No live configuration command, path, SOCKS service, named socket, signal protocol or local listener exists.
* Fd 3 and each transferred socket must be connected AF_UNIX streams with LOCAL_PEERCRED matching the effective UID and LOCAL_PEERPID matching the original live parent, greater than one. A single invalid or abandoned right is closed in isolation. Corrupt framing, missing, multiple or truncated rights end the process and release all descriptors. An over-capacity stream is shut down. Keep the sender's copy until the acknowledgement. Never delegate an authenticated endpoint.
* The control channel blocks in recvmsg. A separate kqueue waits for NOTE_EXIT on the original parent from startup. Registration failure or a changed parent stops the child. No polling of the process list. All helper launches need close-on-exec by default to cover the gap before fcntl. Shutdown interrupts the channel. The Swift waiter alone may signal and reap its child, with a two-second grace period before SIGKILL.
* TestStartup, TestControl, TestRejectNonPipes, TestParentKilled and TestWireGuard cover framing, keys, malformed settings, wrong type and PID, an abandoned right amid good traffic, and killing the parent while a third process retains its channel. No different-UID account was created.

## Addresses and recovery

* The shipped endpoint must be public unicast, canonical and identical to the connected UDP peer. No loopback exception. WireGuard's custom Bind can read and write only that connected socket. It has no address-changing operation, roaming destination, default bind, native TUN or UAPI socket. The in-memory netstack routes configured families through the one peer. There is no host DNS, second outbound socket or direct retry.
* Validate each request before DNS. Names are ASCII, exact or dot-bounded suffix rules. Numeric, bracketed, local, malformed and port-bearing names fail. The internal resolver uses the configured tunnel DNS servers over UDP with its own TCP fallback. Each new stream does a fresh lookup. A single unacceptable address invalidates the whole returned set, even beyond the two candidates. Exclusions cover missing families, own addresses, resolvers, scoped, mapped, private, shared, non-unicast, documentation, transition, benchmark and reserved ranges. IPv6 must also be in 2000::/3. Keep this conservative list under review.
* The shared nine-second deadline allows the vendored resolver's five-second retry without changing it. Use at most two distinct checked numeric destinations, favouring the other family for fallback. Divide remaining time between candidates. No second name lookup, parallel race or user-selected port. A deadline gives a warning only if no packet came from the server during the attempt. No number of warnings replaces the engine.
* **Lost tunnel.** WireGuard repeats an unanswered handshake about every five seconds. The engine stops at the fourth if no packet has come from the server since the first. This counts packets on the connected socket, not authenticated ones, which avoids another change to vendored code. Somebody who can forge the server's address and guess our port could delay that stop. Traffic would stay blocked meanwhile, and a restart would not help against them.
* **Socket errors.** EADDRNOTAVAIL on send stops the child. Any other send error is one lost packet. A failed read other than closure backs off 250 ms and leaves the WireGuard receive worker alive. Persistent failure ends through the lost tunnel rule. The earlier rule of three failed sends is gone, because a full queue or a short network fault could trip it in under a millisecond. Wake and path changes belong to the Swift parent, which can create a fresh connected socket. No periodic connectivity probe.
* TestPolicy and TestAddresses cover names, rule boundaries, endpoint refusal and mixed families. TestWireGuard uses real WireGuard peers, virtual DNS and TCP echo over a Unix datagram pair. It tests rebinding, lost replies, slow DNS retry, an unreachable first answer, a dropped tunnel and recovery. Echo bytes resemble a TLS record without performing TLS. TestReceiveRecovers and TestFailedSends inject wrapped socket errors. TestDatagramQueue fills a real Darwin queue. TestDeadSite holds a live stream through three simultaneous timeouts. TestLostPeer, TestLostDuringStream and TestReturnsAfterWarning time a lost tunnel and one that comes back.

## Resources

32 places allow, for example, four desktop apps with six connections apiece and eight concurrent CLI requests. This is a capacity choice, not a measured app requirement. No fairness across apps is guaranteed. A site that sends a byte now and then can occupy a place indefinitely. The helper must also bound admissions. There is one handler and two relay workers per admitted stream, plus the resolver, runtime, stack and WireGuard workers. GOMAXPROCS is two. This limits simultaneous Go execution, not all OS threads or kernel work.

Request headers have 254 bytes and two seconds. Acknowledgements have one second. Movement in either direction renews a 15-minute idle timer. The first side to finish starts a fixed limit that traffic cannot renew: four seconds after the client, 30 after the site. A blocked upload looks every four seconds for a client that has gone, and gives up at 30. A quiet stream is never polled. A client that stops reading a download is limited only by the idle timer.

**Memory.** Three changes keep 32 busy places small.

* TCP buffers are 256 KiB each way instead of 1 MiB growing to 4 (vendor.patch).
* WireGuard's packet buffers are 2 KiB instead of 64 KiB (vendor.patch). The tunnel MTU is at most 1420, so a longer datagram can never be valid here. WireGuard makes a similar cut for iOS.
* The Go runtime aims for 48 MiB. At 64 MiB the engine reports stopped and exits.

The engine asks the Go runtime what it holds from macOS now, not the most it ever held. This needs no system call and no sandbox permission, and memory that macOS has compressed still counts. It checks at stream admission and completion, on relay writes and on every outer packet. Allocations between checks can overshoot. The figure leaves out kernel buffers and the program file itself. It is a shutdown threshold, not a kernel limit.

Peak resident memory in MiB, measured by macOS on 26 December 2026 over the anonymous local link, with the cut-off raised out of the way for the first three columns:

| Load | No vendor change | TCP buffers only, 128 KiB | Packet buffers only | As shipped |
|---|---|---|---|---|
| 16 uploads of 4 MiB | 51 | 33 | 51 | 25 |
| 32 uploads of 4 MiB | 61 | 51 | 55 | 37 |
| 16 downloads of 8 MiB | 66 | 51 | 33 | 21 |
| 32 downloads of 8 MiB | 55 | 60 | 27 | 30 |
| 32 slow downloads of 4 MiB | 90 | 50 | 52 | 39 |
| 32 both ways, 2 MiB | 72 | 62 | 56 | 44 |

Halving the places without a vendor change still reached 66 MiB, so it was rejected. The ordinary loads also passed three times each with the cut-off lowered to 50, 54 and 58 MiB. TestSandboxLoads repeats the 32-place loads over real UDP on loopback inside the shipped profile, where the highest peak was 51 MiB. TestEverythingFull fills every buffer of all 32 places both ways and holds them for 33 seconds. TestChurn makes 4,000 short connections that the site closes first.

TestStalledUploads recreates the review's hostile load: a site that never reads, and eight clients that upload, leave and come back. Data a site refuses to read stays in the stack after its client has gone, up to 256 KiB each time, for as long as the site keeps the connection. The engine stopped after 170 to 190 abandoned uploads, in about 22 seconds. A stop drops every connection, and the next process starts empty. The review's original load generator was not supplied. TestMemoryNow shows that memory given back does not count.

TestGone fills all 32 places, refuses another and gets a place back about four seconds after the clients close. TestBlockedUpload, TestHalfClosedUpload, TestUploadPause and TestSiteEOF check each limit above. TestIdle checks expiry at a scaled interval. The ordinary exercise also performs 1,000 sequential half-closed exchanges.

## Keys and parent checks

The engine disables core dumps and requires PT_DENY_ATTACH before reading settings. WireGuard logging is silent. The private key goes directly to SetPrivateKey. Only the peer public key is encoded into the in-memory configuration string. The mutable settings and key slices are cleared on ordinary returns. WireGuard needs its live key. Go stacks, allocator storage, Swift Data, Keychain bridges and libraries can retain copies. Forced exit can skip defers. No claim about swap, crash reports, all memory copies or debugger resistance under developer privileges.

Status is a best-effort non-blocking pipe with four fixed words. EOF is terminal. The tests check output, constructed arguments and environment, and strings of project executables and profile against generated test keys. The sandbox run also inspects the live child with ps and lsof. No user secrets were read.

TestSwift compiles the one Swift block in USE.md against the supplied types. Temporary copies omit the unused HelperCore import and qualify the reference relay's ambiguous Darwin.send. It checks canonical symlink paths, actual SHA-256 and code pins, a valid running fixture and refusal to deliver dummy bytes to that fixture under a different pin. It checks close-on-exec with an extra inheritable descriptor, a paused child, escalation and reaping, simulated credential errors, request authentication, blocked bind, validation and installation failures, and retry counts. Observer wiring is checked in the source. No real Keychain, sleep, path transition, provider, live IPv6, signed distribution identity, app installation or SplitProxy was exercised.

## Profile and build

Apple marks sandbox-exec deprecated and recommends App Sandbox for apps. Current guidance and profile behaviour on other releases could not be checked offline. The profile denies by default and explicitly denies process-info*. It allows only execution at the canonical engine path, top-level directory data needed at launch and hw.pagesize_compat. Top-level names may be visible. The exec exception permits re-execution at that path. There is no general engine read, write, network or fork grant. Inherited connected UDP is the intended capability. TestNarrowProfile checks the source. TestSandbox and TestSandboxDenials apply it for real. Without this layer the compiled policies and private handles remain, but code execution inside the process would carry the user's authority.

Three Go files total 505 physical lines, 36 more than the last round. The repairs need them: the memory reading, the upload loop that notices a departed client, the lost tunnel rule and the limits after either side finishes. The stripped arm64 executable is 5,657,090 bytes. Go 1.27.5, pure Go, trimmed paths, no VCS stamp, build ID, symbols or DWARF. Module versions remain and Darwin still uses system libraries. The build vets, compares two forced links and scans an unstripped link and the final imports for unintended host sockets, DNS, native TUN and control paths. These scans guard against regressions, not arbitrary runtime compromise. No new dependencies. Wintun and the default WireGuard bind are unused.

**Changes to vendor.** vendor.patch changes four constants in two files, for the memory reasons above, and nothing else. No code path is added. build.sh pins the patch, takes it off a copy of vendor and requires the supplied tree, whose manifest digest is dcd104fa5310e4bedb5af0f3f10f1604cc75153444a2bb62abcffe8d90bfc4ca. Offline builds cannot independently authenticate that snapshot or establish whether upstream advisories apply.
