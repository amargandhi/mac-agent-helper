import Foundation
import HelperCore
import Security
import Testing
@testable import ProxyKit

/// A made-up key: 32 bytes of the letter k. It opens nothing.
let madeUpKey = Data(repeating: 107, count: 32).base64EncodedString()
let conf = "[Interface]\nPrivateKey = \(madeUpKey)\nAddress = 10.14.0.2/16\nDNS = 192.0.2.53, 192.0.2.54\n\n[Peer]\nPublicKey = \(madeUpKey)\nAllowedIPs = 0.0.0.0/0\nEndpoint = 127.0.0.1:51820\n"

/// The stand-in refuses this address.
private let no = conf.replacingOccurrences(of: "10.14.0.2", with: "10.66.0.2")

/// Stands in for the engine. It takes its settings, its requests and its one connection as USE.md says, then tries everything it should not be able to do, and says what happened.
private let source = #"""
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <spawn.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
extern char **environ;
static char said[4096]; static void say(const char *k, int v) { char l[80]; snprintf(l, 80, "%s=%d ", k, v); strcat(said, l); }
static int udp(int port) { struct sockaddr_in a = {0}; a.sin_family = AF_INET; a.sin_port = htons(port); a.sin_addr.s_addr = inet_addr("127.0.0.1"); int s = socket(AF_INET, SOCK_DGRAM, 0); return sendto(s, "x", 1, 0, (void *)&a, sizeof a) == 1 ? 0 : errno; }
static int tcp(int port, int serve) { struct sockaddr_in a = {0}; a.sin_family = AF_INET; a.sin_port = htons(port); a.sin_addr.s_addr = serve ? INADDR_ANY : inet_addr("127.0.0.1"); int s = socket(AF_INET, SOCK_STREAM, 0); return (serve ? bind(s, (void *)&a, sizeof a) || listen(s, 1) : connect(s, (void *)&a, sizeof a)) ? errno : 0; }
int main(int argc, char **argv) {
  static unsigned char in[8192]; int n = 0, r; while ((r = read(0, in + n, sizeof in - n - 1)) > 0) n += r;
  int vars = 0, files = 0; for (char **e = environ; *e; e++) vars++; for (int i = 5; i < 256; i++) if (fcntl(i, F_GETFD) != -1) files++;
  int keys = n > 64; for (int i = 0; i < 64 && keys; i++) if (in[i] != 'k') keys = 0;
  say("arguments", argc - 1); say("variables", vars); say("files", files); say("keys", keys); say("settings", !strcmp((char *)in + 64, SETTINGS));
  int f = open(SECRET, O_RDONLY); say("read", f < 0 ? errno : 0); f = open(SECRET ".new", O_CREAT | O_WRONLY, 0600); say("write", f < 0 ? errno : 0);
  say("vpn", write(4, "x", 1) == 1 ? 0 : errno); say("other", udp(53)); say("connect", tcp(OPEN, 0)); say("listen", tcp(0, 1));
  pid_t p; char *a[] = {"/bin/ls", 0}; say("run", posix_spawn(&p, a[0], 0, 0, a, environ));
  if (n > 64 && strstr((char *)in + 64, "10.66.")) { write(1, "refused settings\n", 17); return 0; }
  write(1, "ready\n", 6);
  for (;;) { char tag; char o[CMSG_SPACE(4)]; struct iovec v = {&tag, 1}; struct msghdr m = {0}; m.msg_iov = &v; m.msg_iovlen = 1; m.msg_control = o; m.msg_controllen = sizeof o;
    if (recvmsg(3, &m, 0) != 1 || tag != 1) return 0; int c = *(int *)CMSG_DATA(CMSG_FIRSTHDR(&m)); unsigned char l; char h[256] = {0}; read(c, &l, 1); read(c, h, l);
    if (!strcmp(h, "held.openai.com")) { write(c, "", 1); continue; }
    if (strcmp(h, "api.openai.com")) { close(c); write(1, "server not answering\n", 21); continue; }
    write(c, "", 1); read(c, h, sizeof h); write(c, said, strlen(said)); shutdown(c, SHUT_RDWR); close(c); }
}
"""#
private func run(_ path: String, _ a: [String]) throws -> Int32 { let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = a; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; try p.run(); p.waitUntilExit(); return p.terminationStatus }

@Suite(.serialized) struct EngineTests {
    let folder: URL
    init() throws { folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "AgentHelperBuild/vpn-engine-test-" + UUID().uuidString.prefix(6)); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
    private func done() { try? FileManager.default.removeItem(at: folder) }
    /// The rules are the engine's own, as it ships them.
    private static let rules = "(version 1)\n(deny default)\n(deny process-info*)\n(allow process-exec (literal (param \"ENGINE\")))\n(allow file-read-data (literal \"/\"))\n(allow sysctl-read (sysctl-name \"hw.pagesize_compat\"))\n"
    private func build(open: UInt16, settings: String) throws -> EngineBuild {
        let c = folder.appending(path: "engine.c"), out = folder.appending(path: "engine"), secret = folder.appending(path: "secret.txt"), rules = folder.appending(path: "engine.sb"); try Data("private".utf8).write(to: secret); try Data(source.utf8).write(to: c); try Data(Self.rules.utf8).write(to: rules)
        try #require(try run("/usr/bin/cc", ["-w", "-O1", "-DSETTINGS=\"\(settings)\"", "-DSECRET=\"\(secret.path)\"", "-DOPEN=\(open)", "-o", out.path, c.path]) == 0)
        return EngineBuild(folder: folder, engineSum: EngineBuild.sum(try Data(contentsOf: out)), rulesSum: EngineBuild.sum(try Data(contentsOf: rules)), codeSum: EngineBuild.codeSum(out), tested: true)
    }
    private func settle(_ e: ChildExit) async throws { for _ in 0..<100 where !e.ready && e.fault == nil { try await Task.sleep(for: .milliseconds(50)) } }
    @Test func engineIsBoxedIn() async throws {
        defer { done() }; let (door, port) = try Socket.listener(0), b = try build(open: port, settings: "127.0.0.1:51820 10.14.0.2 192.0.2.53,192.0.2.54 .openai.com,api.anthropic.com 0 25"); let journal = ChildJournal(file: folder.appending(path: "p/program.json"))
        #expect(b.report.state == "ready"); let e = ChildExit.wireguard(b, sites: ["openai.com"], journal: journal) { try WireGuardFile(Data(conf.utf8)) }; e.start {}; defer { e.stop() }
        try await settle(e); try #require(e.ready, "\(String(describing: e.fault))")
        for _ in 0..<3 { let s = try e.connect(Destination("api.openai.com", 443)); try s.send("?"); var said = ""; while let c = try? s.read(1) { said += String(decoding: c, as: UTF8.self) }
            #expect(said == "arguments=0 variables=0 files=0 keys=1 settings=1 read=1 write=1 vpn=0 other=1 connect=1 listen=1 run=1 ", "\(said)") }          // 1 after a deed is macOS refusing it
        #expect(throws: (any Error).self) { try e.connect(Destination("claude.ai", 443)) }; #expect(throws: (any Error).self) { try e.connect(Destination("api.openai.com", 80)) }; try await Task.sleep(for: .milliseconds(100)); #expect(e.ready)     // one that fails does not stop the others
        withExtendedLifetime(door) {}
        let left = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { try? Data(contentsOf: $0 as! URL) }); #expect(!left.contains { $0.range(of: Data(repeating: 107, count: 32)) != nil || $0.range(of: Data(madeUpKey.utf8)) != nil })
        // One site that never answers does not cost the others their connections. Only the engine says that the tunnel is lost, by ending.
        func pid() -> Int32? { (try? JSONSerialization.jsonObject(with: Data(contentsOf: journal.file)) as? [String: Any])?["pid"] as? Int32 }
        let was = try #require(pid()), held = try e.connect(Destination("held.openai.com", 443)); for _ in 0..<6 { _ = try? e.connect(Destination("claude.ai", 443)); try await Task.sleep(for: .milliseconds(50)) }; #expect(pid() == was && e.ready); var x: UInt8 = 0; #expect(recv(held.fd, &x, 1, MSG_DONTWAIT) == -1 && errno == EAGAIN)
        kill(was, SIGTERM); for _ in 0..<100 where pid() == was || !e.ready { try await Task.sleep(for: .milliseconds(50)) }; #expect(pid() != was && Child.startedAt(was) == nil && e.ready)
        // Asked for: another at once.
        let now = pid(); e.refresh(); for _ in 0..<100 where pid() == now || !e.ready { try await Task.sleep(for: .milliseconds(50)) }; #expect(pid() != now && e.ready)
        // Changed between the look at the file and the start, which is when the key is read: it is stopped before it gets the key.
        let good = try Data(contentsOf: b.file); let z = ChildExit.wireguard(b, sites: ["openai.com"], journal: journal) { try FileManager.default.removeItem(at: b.file); try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: b.file); return try WireGuardFile(Data(conf.utf8)) }
        z.start {}; #expect(!z.ready && z.fault?.message.contains("not the one this version came with") == true, "\(String(describing: z.fault))"); z.stop(); try FileManager.default.removeItem(at: b.file); try good.write(to: b.file); chmod(b.file.path, 0o700)
        // An engine that got no time while it started refuses good settings too. It is tried again, and nothing gets through until it is ready.
        let starts = Counter(), r = ChildExit.wireguard(b, sites: ["openai.com"], journal: journal, pace: 0.05) { starts.add(); return try WireGuardFile(Data((starts.value < 4 ? no : conf).utf8)) }; r.start {}
        while starts.value < 4 { #expect(!r.ready && r.fault == nil); #expect(throws: (any Error).self) { try r.connect(Destination("api.openai.com", 443)) }; try await Task.sleep(for: .milliseconds(10)) }
        try await settle(r); #expect(r.ready && starts.value == 4); r.stop()
        // Settings that are refused every time: five starts, then it says so. A new network, or waking, is a reason to look again.
        let all = Counter(), n = ChildExit.wireguard(b, sites: ["openai.com"], journal: journal, pace: 0.05) { all.add(); return try WireGuardFile(Data(no.utf8)) }; n.start {}; try await settle(n); try await Task.sleep(for: .milliseconds(1000))
        // On a busy Mac one start can end without a word from the engine. That is no refusal, so there is one start more: aStartThatWasStarvedIsNoRefusal counts them.
        let five = all.value; #expect(!n.ready && n.fault?.code == .usage && five >= 5, "\(five)"); n.refresh(); for _ in 0..<200 where all.value < five + 5 || n.fault == nil { try await Task.sleep(for: .milliseconds(50)) }
        let ten = all.value; try await Task.sleep(for: .milliseconds(500)); #expect(!n.ready && n.fault != nil && ten >= five + 5 && all.value == ten, "\(five) \(ten) \(all.value)"); n.stop()
        // Another build, or other rules, in their place do not run, and the key is not even read.
        for f in [b.folder.appending(path: "engine.sb"), b.file] { let was = try Data(contentsOf: f); try (was + Data(" ".utf8)).write(to: f); #expect(b.report.state == "refused")
            let x = ChildExit.wireguard(b, sites: ["openai.com"], journal: journal) { Issue.record("The key was read for a program that may not run."); return try WireGuardFile(Data(conf.utf8)) }; x.start {}; #expect(!x.ready && x.fault?.code == .notMet); x.stop(); try was.write(to: f) }
        #expect(EngineBuild(folder: folder.appending(path: "none"), engineSum: "x", rulesSum: "x", codeSum: "x", tested: true).report.state == "missing" && EngineBuild(folder: folder, engineSum: nil, rulesSum: nil, codeSum: nil, tested: true).report.state == "missing")
    }
    /// The very program that ships, under its own rules. It takes only a server on the public internet, so a made-up one (TEST-NET) is refused by the program itself: then the file is called refused, nothing chosen goes direct, and nothing stays running.
    @Test func theRealEngineRunsAndLeaksNothing() async throws {
        defer { done() }; let from = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for n in ["engine", "engine.sb"] { try FileManager.default.copyItem(at: from.appending(path: "Engine/tunnel/" + n), to: folder.appending(path: n)) }; chmod(folder.appending(path: "engine").path, 0o755)
        let b = EngineBuild(folder: folder, engineSum: EngineSum.engine, rulesSum: EngineSum.rules, codeSum: EngineSum.code, tested: true); try #require(b.report.state == "ready", "\(b.report)")
        let w = try await World(engine: b), f = w.folder.appending(path: "a.conf"); w.parts.pace = 0.2; _ = await w.restart(); try Data(conf.replacingOccurrences(of: "127.0.0.1", with: "203.0.113.5").utf8).write(to: f); let name = try await w.vpn.importSecret(from: f)
        let tried = await w.vpn.tryFile(name); #expect(tried.answer == .refused, "\(tried)")
        try await w.context.config.update { $0.proxy.kind = "wireguard"; $0.proxy.endpoint = nil; $0.proxy.secretFile = name; VPNChange.claude.apply(to: &$0.proxy, browsers: []); $0.proxy.enabled = true }; _ = await w.restart(); w.direct.forget()
        #expect(await w.until(40) { await w.report.state == .failed }); let r = await w.report; #expect(r.on && !r.proven && r.exit == nil && r.traffic.now == "blocked" && r.note?.contains("did not accept") == true, "\(r.state) \(String(describing: r.note))")
        #expect(try Visit(w.port(.claude), "api.anthropic.com:443").status == "503"); #expect(try Visit(w.port(.claude), "github.com:443").ask() == homeIP); #expect(!w.direct.asked.contains { $0.contains("claude") || $0.contains("anthropic") })
        #expect(!FileManager.default.fileExists(atPath: w.folder.appending(path: "program.json").path)); _ = try await w.vpn.set(on: false); #expect(try Visit(w.port(.claude), "api.anthropic.com:443").ask() == homeIP); await w.end()
    }
    /// Its state is shown every few seconds, and it is a big file. It is read again only when it has changed, and before every start whatever was seen earlier.
    @Test func lookingDoesNotReadTheEngineEachTime() throws {
        defer { done() }; let at = folder.appending(path: "engine"), rules = folder.appending(path: "engine.sb"), seen = EngineBuild.Seen(); try Data("engine".utf8).write(to: at); try Data(Self.rules.utf8).write(to: rules)
        let b = EngineBuild(folder: folder, engineSum: EngineBuild.sum(Data("engine".utf8)), rulesSum: EngineBuild.sum(Data(Self.rules.utf8)), codeSum: "x", tested: true)
        for _ in 0..<50 { #expect(seen.isGood(b)) }; #expect(seen.count == 1); #expect(b.report.state == "ready")
        // The same length and the same time on the file: only what macOS notes by itself tells.
        let when = try FileManager.default.attributesOfItem(atPath: at.path)[.modificationDate]!; let f = try FileHandle(forWritingTo: at); try f.write(contentsOf: Data("Engine".utf8)); try f.close(); try FileManager.default.setAttributes([.modificationDate: when], ofItemAtPath: at.path)
        #expect(!seen.isGood(b) && seen.count == 2 && b.rules == nil && b.report.state == "refused"); try FileManager.default.removeItem(at: rules); #expect(!seen.isGood(b))
    }
    /// The switch in VPNFileKind. A good engine, a good file and a person who asks are not enough while it is off.
    @Test func nobodyCanTurnItOnBeforeItIsTested() async throws {
        defer { done() }; var b = try build(open: 9, settings: "none"); #expect(EngineBuild.bundled.tested == VPNFileKind.tested && (VPNFileKind.why == nil) == VPNFileKind.tested); b.tested = false; #expect(b.report.state == "switched_off" && b.report.note == VPNFileKind.off && b.rules == nil)
        let x = ChildExit.wireguard(b, sites: ["openai.com"], journal: ChildJournal(file: folder.appending(path: "p.json"))) { Issue.record("The key was read."); return try WireGuardFile(Data(conf.utf8)) }; x.start {}; #expect(!x.ready && x.fault?.code == .notMet); x.stop()
        let w = try await World(engine: b); try w.keys.save(Data(conf.utf8), as: "wireguard-1"); var r = try await w.vpn.configure { $0.kind = "wireguard"; $0.endpoint = nil; $0.secretFile = "wireguard-1" }.vpn!
        #expect(r.state == .notSetUp && r.todo?.id == "engine" && r.todo?.what == VPNFileKind.off && r.note == VPNFileKind.off && r.engine.state == "switched_off")
        do { _ = try await w.vpn.set(on: true); Issue.record("It was turned on.") } catch { #expect((error as? Failure)?.message.contains("switched off in this version") == true, "\(error)") }
        #expect(await !w.context.config.value.proxy.enabled); #expect(try Visit(w.port(.codex), "api.openai.com:443").ask() == homeIP)          // off means off: nothing is blocked
        // Another kind works, and cannot be changed into this one while it is on.
        let far = w.far.port; _ = try await w.vpn.configure { $0.kind = "http"; $0.secretFile = nil; $0.endpoint = "127.0.0.1:\(far)" }; #expect(try await w.on().proven)
        await #expect(throws: Failure.self) { try await w.vpn.configure { $0.kind = "wireguard"; $0.endpoint = nil; $0.secretFile = "wireguard-1" } }; #expect(await w.report.proven); w.direct.forget()
        // Settings that say it is on, from another version or an edited file: nothing starts, and the chosen sites stay blocked.
        try await w.context.config.update { $0.proxy.kind = "wireguard"; $0.proxy.endpoint = nil; $0.proxy.secretFile = "wireguard-1"; $0.proxy.enabled = true }; r = await w.restart().vpn!
        #expect(r.state == .failed && !r.proven && r.note?.contains("switched off in this version") == true, "\(r)"); #expect(try Visit(w.port(.codex), "api.openai.com:443").status == "503"); #expect(!w.direct.asked.contains { $0.contains("openai") }); #expect(!FileManager.default.fileExists(atPath: w.folder.appending(path: "program.json").path)); await w.end()
    }
    /// The whole way, from an app's connection: blocked while the engine refuses, blocked when it is given up, and never direct.
    @Test func blockedWhileItIsTriedAgain() async throws {
        defer { done() }; let w = try await World(engine: try build(open: 9, settings: "none")); w.parts.pace = 0.05; let f = w.folder.appending(path: "a.conf")
        func add(_ text: String) async throws -> String { try Data(text.utf8).write(to: f); return try await w.vpn.importSecret(from: f) }; let name = try await add(no)
        try await w.context.config.update { $0.proxy.kind = "wireguard"; $0.proxy.endpoint = nil; $0.proxy.secretFile = name; $0.proxy.enabled = true }; _ = await w.restart(); w.direct.forget()
        for _ in 0..<20 { #expect(try Visit(w.port(.codex), "api.openai.com:443").status == "503"); try await Task.sleep(for: .milliseconds(50)) }
        #expect(await w.until { let r = await w.report; return r.state == .failed && r.traffic.now == "blocked" && r.note?.contains("did not accept this file") == true }); #expect(try Visit(w.port(.codex), "api.openai.com:443").status == "503"); #expect(!w.direct.asked.contains { $0.contains("openai") })
        // A new network starts it again, now with a file it takes.
        let good = try await add(conf), kept = try w.keys.load(good); w.keys.remove(name); try w.keys.save(kept, as: name); w.net.now("192.0.2.77"); #expect(await w.until { FileManager.default.fileExists(atPath: w.folder.appending(path: "program.json").path) }); await w.end()
    }
    /// The reviewed engine itself, when its folder is named. It takes no server on this Mac, so nothing is sent anywhere: it must start in its box, pass our look at its code, read our settings and refuse them.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VPN_ENGINE"] != nil)) func theRealEngineStartsAndReadsOurSettings() async throws {
        defer { done() }; let from = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VPN_ENGINE"]!); for n in ["engine", "engine.sb"] { try FileManager.default.copyItem(at: from.appending(path: n), to: folder.appending(path: n)) }
        let b = EngineBuild(folder: folder, engineSum: EngineBuild.sum(try Data(contentsOf: folder.appending(path: "engine"))), rulesSum: EngineBuild.sum(try Data(contentsOf: folder.appending(path: "engine.sb"))), codeSum: EngineBuild.codeSum(folder.appending(path: "engine")), tested: true)
        #expect(b.engineSum == EngineSum.engine && b.rulesSum == EngineSum.rules && b.codeSum == EngineSum.code, "The engine is not the one this version expects.")
        let e = ChildExit.wireguard(b, sites: VPNVendor.allCases.flatMap(\.sites), journal: ChildJournal(file: folder.appending(path: "p.json")), pace: 0.05) { try WireGuardFile(Data(conf.replacingOccurrences(of: "192.0.2.53, 192.0.2.54", with: "10.14.0.1").utf8)) }
        e.start {}; try await settle(e); #expect(!e.ready && e.fault?.message.contains("did not accept this file") == true, "\(String(describing: e.fault))"); e.stop()
    }
    /// One that never gets ready is ended, and started again like any other that ended.
    @Test func oneThatNeverGetsReadyIsStartedAgain() async throws {
        defer { done() }; let journal = ChildJournal(file: folder.appending(path: "program.json")), starts = Counter()
        let e = ChildExit(journal: journal, pace: 0.02) { starts.add(); return .init(path: "/bin/sleep", arguments: ["60"], environment: [:], files: [:], started: { _ in }, isReady: { false }, connect: { _ in throw ProxyError.unavailable }) }
        e.start {}; for _ in 0..<100 where starts.value < 3 { try await Task.sleep(for: .milliseconds(50)) }; #expect(starts.value >= 3 && !e.ready); e.stop()
    }
    /// The key is needed once, at the start. What stays while the program runs does not hold it, nor our copies of the program's own files.
    @Test func theKeyIsLetGoAfterTheStart() async throws {
        defer { done() }; final class Held: Sendable {}; let journal = ChildJournal(file: folder.appending(path: "program.json")); nonisolated(unsafe) weak var key: Held?
        let e = ChildExit(journal: journal) { let k = Held(); key = k; return .init(path: "/bin/sleep", arguments: ["60"], environment: [:], files: [:], started: { _ in withExtendedLifetime(k) {} }, isReady: { true }, connect: { _ in throw ProxyError.unavailable }) }
        e.start {}; for _ in 0..<100 where !e.ready { try await Task.sleep(for: .milliseconds(20)) }; #expect(e.ready && key == nil); e.stop()
    }
    /// With many connections open our own numbers reach the ones used for moving. Each file still arrives where it belongs.
    @Test func filesArriveWhateverTheirNumbers() throws {
        defer { done() }; let at = [200, 201, 202, 203].map { Int32($0) }, made = try (0..<4).map { i in let f = folder.appending(path: "\(i)"); try Data("\(i)".utf8).write(to: f); return Darwin.open(f.path, O_RDONLY) }, kept = at.map { fcntl($0, F_GETFD) == -1 ? -1 : dup($0) }
        for (m, n) in zip(made, at) { #expect(dup2(m, n) == n); close(m) }; defer { for (k, n) in zip(kept, at) { if k >= 0 { dup2(k, n); close(k) } else { close(n) } } }; let out = folder.appending(path: "out"), to = Darwin.open(out.path, O_CREAT | O_WRONLY, 0o600); defer { close(to) }
        let c = try Child("/bin/sh", ["-c", "cat <&3; cat <&4; cat <&5; cat <&6"], ["PATH": "/bin"], [1: to, 3: 203, 4: 202, 5: 201, 6: 200]); var st: Int32 = 0; waitpid(c.pid, &st, 0); #expect(try String(contentsOf: out, encoding: .utf8) == "3210")
    }
    @Test func openToOthersIsStopped() async throws {
        defer { done() }; let journal = ChildJournal(file: folder.appending(path: "program.json"))
        for (host, good) in [("0.0.0.0", false), ("127.0.0.1", true)] {
            let port = try Socket.listener(0).1, at = try Destination("127.0.0.1", port)
            let e = ChildExit(journal: journal) { .init(path: "/usr/bin/python3", arguments: ["-c", "import socket,time; s=socket.socket(); s.bind(('\(host)',\(port))); s.listen(); time.sleep(60)"], environment: ["PATH": "/usr/bin:/bin"], files: [:], started: { _ in }, isReady: { (try? Socket.dial(at)) != nil }, connect: { _ in try Socket.dial(at) }) }
            e.start {}; for _ in 0..<200 where !e.ready && e.fault == nil { try await Task.sleep(for: .milliseconds(50)) }
            #expect(e.ready == good && (e.fault == nil) == good, "\(host)"); e.stop(); #expect(!e.ready)
        }
    }
    @Test func startsAgainAndLeavesNothingBehind() async throws {
        defer { done() }; let journal = ChildJournal(file: folder.appending(path: "program.json"))
        func make() -> ChildExit { ChildExit(journal: journal) { .init(path: "/bin/sleep", arguments: ["60"], environment: [:], files: [:], started: { _ in }, isReady: { true }, connect: { _ in throw ProxyError.unavailable }) } }
        func pid() -> Int32? { (try? JSONSerialization.jsonObject(with: Data(contentsOf: journal.file)) as? [String: Any])?["pid"] as? Int32 }
        let e = make(); e.start {}; let first = try #require(pid()); #expect(Child.startedAt(first) != nil); kill(first, SIGKILL)
        for _ in 0..<80 where pid() == first || pid() == nil { try await Task.sleep(for: .milliseconds(50)) }
        let second = try #require(pid()); #expect(second != first && Child.startedAt(second) != nil)
        // The helper went away without stopping it. The next one ends it, and nothing else.
        journal.endLeftBehind(); try await Task.sleep(for: .milliseconds(300)); #expect(Child.startedAt(second) == nil || kill(second, 0) == 0); #expect(pid() == nil || pid() != second); e.stop()
        try Data("{\"pid\":\(getpid()),\"startedAt\":1}".utf8).write(to: journal.file); chmod(journal.file.path, 0o600); journal.endLeftBehind()     // a number macOS has given to another program since: this one
    }
    /// Exactly five refusals end it. A start that never got ready in its time says nothing about the file, so it is not one of them.
    @Test(arguments: [0, 1, 3]) func aStartThatWasStarvedIsNoRefusal(starved: Int) async throws {
        defer { done() }; let all = Counter(), journal = ChildJournal(file: folder.appending(path: "program.json"))
        let e = ChildExit(journal: journal, pace: 0.02) { all.add(); let slow = all.value <= starved
            return .init(path: slow ? "/bin/sleep" : "/usr/bin/false", arguments: slow ? ["60"] : [], environment: [:], files: [:], started: { _ in }, isReady: { false }, connect: { _ in throw ProxyError.unavailable }, refusal: { slow ? nil : Failure(.usage, "Refused.") }) }
        e.start {}; for _ in 0..<400 where e.fault == nil { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(300)); #expect(!e.ready && e.fault?.code == .usage && all.value == starved + 5, "\(all.value)"); e.stop()
    }
    @Test func presharedKeyStaysWithThePrivateKey() throws {
        defer { done() }
        let keys = Keys(keeper: FakeKeys()), file = folder.appending(path: "example.conf")
        let secret = Data(UInt8(1)...32), encoded = secret.base64EncodedString()
        let line = "PresharedKey = \(encoded)\n"
        try Data((conf + line).utf8).write(to: file)
        let name = try keys.add(file), saved = try keys.wireguard(name)
        let server = try Destination("192.0.2.1", 9), hosts = ["example.com"]
        let legacy = try EngineTalk.settings(WireGuardFile(Data(conf.utf8)), at: server, hosts: hosts)
        let message = try EngineTalk.settings(saved, at: server, hosts: hosts)
        var expected = legacy
        expected.insert(contentsOf: [0] + Array(secret) + [0], at: 64)
        #expect(message == expected)
        let surfaces = [name, String(describing: saved), String(reflecting: saved), String(describing: saved.from)]
        #expect(!surfaces.joined().contains(encoded))
        for bad in ["", "!", Data(repeating: 1, count: 31).base64EncodedString(), Data(repeating: 1, count: 33).base64EncodedString()] {
            try Data((conf + "PresharedKey = \(bad)\n").utf8).write(to: file)
            do { _ = try keys.add(file); Issue.record("Invalid key accepted") }
            catch let failure as Failure {
                if !bad.isEmpty { #expect(!String(describing: failure).contains(bad)) }
            }
        }
        #expect(throws: (any Error).self) { try WireGuardFile(Data((conf + line + line).utf8)) }
        #expect(throws: (any Error).self) { try WireGuardFile(Data(conf.replacingOccurrences(of: "[Peer]", with: line + "[Peer]").utf8)) }
        var broken = saved
        broken.presharedKey = "short"
        #expect(throws: (any Error).self) { try EngineTalk.settings(broken, at: server, hosts: hosts) }
    }

    @Test func files() throws {
        defer { done() }
        let w = try WireGuardFile(Data(conf.utf8)); #expect(w.server == "127.0.0.1" && w.port == 51820 && w.dns.count == 2 && w.addresses == ["10.14.0.2/16"])
        for (from, to) in [("Address", "PostUp = /bin/sh\nAddress"), ("[Peer]", "[Peer]\nEndpoint = a:1\n[Peer]"), ("0.0.0.0/0", "10.0.0.0/8"), (madeUpKey, "short"), ("DNS = 192.0.2.53, 192.0.2.54\n", ""), ("192.0.2.53", "dns.example"), ("127.0.0.1:51820", "nowhere")] { #expect(throws: (any Error).self, "\(to)") { try WireGuardFile(Data(conf.replacingOccurrences(of: from, with: to).utf8)) } }
        #expect(EngineTalk.rules(VPNVendor.allCases.flatMap(\.sites) + ["x.example"])?.count == 13 && EngineTalk.rules(["claude.ai"]) == [".claude.ai", "api.openai.com", "api.anthropic.com"]); for bad in ["a_b.com", "x.local", "a.b1", "com"] { #expect(EngineTalk.rules([bad]) == nil) }; #expect(EngineTalk.rules((0..<31).map { "a\($0).example" }) == nil)
        let six = try WireGuardFile(Data(conf.replacingOccurrences(of: "10.14.0.2/16", with: "10.14.0.2/16, FD00:0:0::2/64").replacingOccurrences(of: "192.0.2.54", with: "fd00::1").utf8)), sent = try EngineTalk.settings(six, at: Destination("2001:DB8::1", 9), hosts: [".a.example"])
        #expect(String(decoding: sent.dropFirst(64), as: UTF8.self) == "[2001:db8::1]:9 10.14.0.2,fd00::2 192.0.2.53,fd00::1 .a.example 0 25" && sent.prefix(64) == Data(repeating: 107, count: 64))
        // Never off, or a router forgets a quiet connection.
        for (said, sent) in [("", 25), ("PersistentKeepalive = 0\n", 25), ("PersistentKeepalive = 40\n", 40), ("PersistentKeepalive = 1\n", 10), ("PersistentKeepalive = 600\n", 120)] {
            let d = try EngineTalk.settings(WireGuardFile(Data((conf + said).utf8)), at: Destination("192.0.2.1", 9), hosts: [".a.example"]); #expect(String(decoding: d.dropFirst(64), as: UTF8.self).hasSuffix(" 0 \(sent)"), "\(said)") }
        let keys = FakeKeys(), k = Keys(keeper: keys), f = folder.appending(path: "a.conf"); try Data(conf.utf8).write(to: f); let name = try k.add(f)
        #expect(name.hasPrefix("wireguard-") && !name.contains("conf")); #expect(try k.wireguard(name) == w); #expect(throws: Failure.self) { try k.login(name, for: Destination("a.example", 1)) }; #expect(try Data(contentsOf: f) == Data(conf.utf8))
        try Data("me:sample".utf8).write(to: f); #expect(throws: Failure.self) { try k.add(f) }; #expect(throws: Failure.self) { try k.add(folder.appending(path: "none.conf")) }
        do { try Data((conf + "PostUp = x").utf8).write(to: f); _ = try k.add(f); Issue.record("Added.") } catch { #expect(!"\(error)".contains(madeUpKey)) }
    }
}

/// The real Keychain code with a keychain file of its own, made here and removed again. The person's own is not opened.
@Suite(.serialized) struct KeyTests {
    @Test func theRealKeychainNeverAsks() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "vpn-\(UUID().uuidString.prefix(8)).keychain-db").path; var made: SecKeychain?
        try #require(SecKeychainCreate(path, 6, "sample", false, nil, &made) == errSecSuccess); let own = try #require(made); defer { SecKeychainDelete(own) }
        let keeper = Keychain(keychain: own), marker = Data("made up".utf8); try keeper.save(marker, as: "wireguard-1")
        #expect(try keeper.load("wireguard-1") == marker && keeper.has("wireguard-1") && keeper.names == ["wireguard-1"]); #expect(throws: Failure.self) { try keeper.save(marker, as: "wireguard-1") }; #expect(throws: Failure.self) { try keeper.load("wireguard-2") }
        let other = Data("made up again".utf8); try keeper.replace(other, as: "wireguard-1"); #expect(try keeper.load("wireguard-1") == other && keeper.names == ["wireguard-1"]); try keeper.replace(marker, as: "wireguard-1"); #expect(throws: Failure.self) { try keeper.replace(marker, as: "wireguard-2") }
        SecKeychainLock(own); let from = Date(); #expect(throws: Failure.self) { try keeper.replace(marker, as: "wireguard-1") }; #expect(throws: Failure.self) { try keeper.load("wireguard-1") }; #expect(throws: Failure.self) { try keeper.save(marker, as: "wireguard-3") }; #expect(Date().timeIntervalSince(from) < 1, "macOS asked somebody.")
        #expect(SecKeychainUnlock(own, 6, "sample", true) == errSecSuccess && (try? keeper.load("wireguard-1")) == marker); keeper.remove("wireguard-1"); #expect(!keeper.has("wireguard-1") && keeper.names.isEmpty)
    }
    /// The key goes to the Keychain alone. One that is added and then not chosen goes again, and the one in use stays.
    @Test func anAddedKeyNobodyChose() async throws {
        let w = try await World { $0.blockIfDown = true }; let f = w.folder.appending(path: "mine.txt"); try Data("sample-user:sample-marker".utf8).write(to: f)
        let used = try await w.vpn.importSecret(from: f); _ = try await w.vpn.configure { $0.secretFile = used }; _ = try await w.on()
        w.parts.unused = 0.3; _ = await w.restart(); let second = try await w.vpn.importSecret(from: f); #expect(Set(w.keys.names) == [used, second])
        await #expect(throws: Failure.self) { try await w.vpn.configure { $0.secretFile = second; $0.endpoint = "no server" } }          // refused, so nothing is chosen
        #expect(await w.until { _ = await w.report; return w.keys.names == [used] });          // the helper asks for the state every minute or so
        #expect(await w.until { await w.report.state == .on }); #expect(try w.keys.load(used).count > 0)
        let files = try FileManager.default.subpathsOfDirectory(atPath: w.folder.path).filter { $0 != "mine.txt" }.map { w.folder.appending(path: $0) }
        for x in files { #expect((try? Data(contentsOf: x))?.range(of: Data("sample-marker".utf8)) == nil, "\(x.lastPathComponent)") }
        #expect(!String(describing: await w.report).contains("sample-marker")); #expect(try Data(contentsOf: f) == Data("sample-user:sample-marker".utf8)); await w.end()
    }
    /// The VPN never looks into the settings of Claude or Codex: its code names none of their files.
    @Test func noSettingsOfOtherAppsAreNamed() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")
        let own = try FileManager.default.contentsOfDirectory(at: root.appending(path: "ProxyKit"), includingPropertiesForKeys: nil) + ["HelperCore", "HelperServer", "agentbar"].map { root.appending(path: "\($0)/VPN.swift") }; #expect(own.count > 10)
        for f in own { let s = try String(contentsOf: f, encoding: .utf8); for name in ["settings.json", ".claude", ".codex", "config.toml", "mcpServers"] { #expect(!s.contains("\"" + name) && !s.contains("/" + name), "\(f.lastPathComponent) names \(name)") } }
    }
}
