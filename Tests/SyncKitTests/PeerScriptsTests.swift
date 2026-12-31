import Foundation
import Testing
import HelperCore
@testable import SyncKit

/// What the helper sends to another Mac, as each call site built it before the scripts went (back) to HelperCore's PeerScripts. Copied byte for byte
/// from the commit before: the 27 December shapes, and main's MacAgentHelper ones of 30 December.
private enum Before {
    static let probe = "[ \"$(uname -s)\" = Darwin ] || exit 9; /usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice | /usr/bin/awk -F'\"' '/IOPlatformUUID/{print $4}'; /usr/sbin/scutil --get ComputerName; /usr/sbin/sysctl -n hw.model"
    static let onlyOn = "[ \"$(/usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice | /usr/bin/awk -F'\"' '/IOPlatformUUID/{print $4}')\" = \"$1\" ] || exit 96; shift; "
    static let factsFile = "sync-facts.json"
    static let factsFolder = "\"$HOME/Library/Application Support/AgentHelper\""
    static let name = "sync-asks"
    static let ask = "cd \(factsFolder) && mkdir -p \(name) && cd \(name) && : > \"$1.new\" && mv \"$1.new\" \"$1.ask\""
    static let look = "cd \(factsFolder)/\(name) || exit 3; printf '%s\\n' \"$(cat beat 2>/dev/null)\"; cat \"$1.json\" 2>/dev/null; exit 0"
    static let withdraw = "cd \(factsFolder)/\(name) && rm -f \"$1.ask\""
    static let agentbarScript = """
    for a in "$HOME/.local/bin/MacAgentHelper" "$HOME/.local/bin/agentbar"; do [ -x "$a" ] && exec "$a" "$@"; done; for n in "Mac Agent Helper" "Agent Helper"; do for d in "${AGENTHELPER_APPS:-/Applications}" "$HOME/Applications"; do for b in MacAgentHelper agentbar; do a="$d/$n.app/Contents/MacOS/$b"; [ -x "$a" ] && exec "$a" "$@"; done; done; done; exit 97
    """
    static let nearScript = #"a="$HOME/.local/bin/MacAgentHelper"; [ -x "$a" ] || exit 97; exec "$a" "$@""#
    static let port = #"set -- $SSH_CONNECTION; d=$(/sbin/ifconfig | /usr/bin/awk -v a="$3" '/^[a-z]/{i=$1;sub(/:$/,"",i)} ($1=="inet"||$1=="inet6")&&$2==a{print i;exit}'); [ -n "$d" ] || exit 0; echo "PORT $d"; /usr/sbin/networksetup -listallhardwareports | /usr/bin/awk -v d="$d" '/^Hardware Port: /{p=substr($0,16)} $1=="Device:"&&$2==d{print "NAME " p;exit}'; /usr/sbin/ipconfig getsummary "$d" 2>/dev/null | /usr/bin/awk '$1=="InterfaceType"{print "TYPE " $3;exit}'"#
    static let cable = #"/usr/sbin/networksetup -listallhardwareports | /usr/bin/awk '/^Hardware Port: /{p=substr($0,16)} $1=="Device:"&&p~/Thunderbolt/&&p!~/Ethernet/{print $2}' | while read -r d; do /sbin/ifconfig "$d" | /usr/bin/awk '$1=="inet"{a=a" "$2} $1=="inet6"&&$2~/^fe80:/{split($2,x,"%");a=a" "x[1]} /status: active/{s=1} END{if(s&&a!="")print "CABLE" a}'; done"#
    static let listScript = """
    p="$1"; case "$p" in "~/"*) p="$HOME/${p#"~/"}";; esac
    [ -L "$p" ] && [ ! -e "$p" ] && { echo AWAY; exit 0; }
    # Only a folder whose parent can be looked into is surely absent.
    [ -e "$p" ] || { d="$p"; while [ ! -e "$d" ]; do [ -L "$d" ] && { echo AWAY; exit 0; }; d=$(dirname "$d"); done; [ -x "$d" ] || exit 4; echo NONE; exit 0; }
    cd "$p" 2>/dev/null || exit 3
    printf 'ROOT\\t%s\\n' "$(pwd -P)"
    w=END; find . \\( -iname secrets -o -iname '.credentials*' -o -iname auth.json \\) -prune -o -type f -exec /usr/bin/stat -f '%z%t%Fm%t%Fc%t%i%t%N' {} + || w=PART
    printf 'LINKS\\t%s\\n' "$(find . -type l 2>/dev/null | wc -l | tr -d ' ')"
    printf 'SHUT\\t%s\\n' "$(find . \\( -iname secrets -o -iname '.credentials*' -o -iname auth.json \\) -prune -print 2>/dev/null | wc -l | tr -d ' ')"
    echo $w
    """
    static let hashScript = """
    cd "$1" || exit 3
    while IFS='\t' read -r n f; do [ -f "./$f" ] && [ ! -L "./$f" ] || continue; h=$(head -c "$n" "./$f" | /usr/bin/openssl dgst -sha256 -r); printf '%s\\t%s\\n' "${h%% *}" "$f"; done
    """
    static let readFacts = ["/bin/sh", "-c", "f=\(factsFolder)/\(factsFile); [ -e \"$f\" ] || exit 44; cat \"$f\""]
    static func word(_ s: String) -> String { "'" + s.unicodeScalars.reduce(into: "") { $1 == "'" ? $0 += "'\\''" : $0.unicodeScalars.append($1) } + "'" }
    static func command(_ words: [String]) -> String { words.map(word).joined(separator: " ") }
    static func ascii(_ quoted: String) -> String {
        var o = "", run = ""
        func end() { if !run.isEmpty { o += "'\"$(printf '" + run + "')\"'"; run = "" } }
        for b in quoted.utf8 { if b < 128 { end(); o.unicodeScalars.append(Unicode.Scalar(b)) } else { run += "\\" + String(b, radix: 8) } }
        end(); return o
    }
    static func zeros(_ compresses: Bool, _ bytes: Int64) -> [String] { ["/bin/dd", "if=\(compresses ? "/dev/urandom" : "/dev/zero")", "bs=1048576", "count=\(max(1, bytes / 1_048_576))"] }
    // The words each call site built before.
    static let alive = ["/usr/bin/true"], probing = ["/bin/sh", "-c", probe], echo = ["/bin/cat"], count = ["/usr/bin/wc", "-c"]
    static func call(_ me: String) -> [String] { ["/bin/sh", "-c", agentbarScript, "MacAgentHelper", "--json", "--peer", me, "raw"] }
    static func callOnly(_ script: String, _ uuid: String, _ me: String) -> [String] { ["/bin/sh", "-c", script, "MacAgentHelper", "--only-on", uuid, "--json", "--peer", me, "raw"] }
    static func callOn(_ uuid: String, _ me: String) -> [String] { ["/bin/sh", "-c", onlyOn + agentbarScript, "MacAgentHelper", uuid, "--json", "--peer", me, "raw"] }
    static func follow(_ uuid: String?, _ me: String, _ after: Double?) -> [String] {
        ["/bin/sh", "-c", (uuid == nil ? "" : onlyOn) + agentbarScript, "MacAgentHelper"] + (uuid.map { [$0] } ?? []) + ["--json", "--peer", me, "follow"] + (after.map { ["--after", String($0)] } ?? [])
    }
    static func asking(_ script: String, _ id: String) -> [String] { ["/bin/sh", "-c", script, "sh", id] }
    static func listing(_ path: String) -> [String] { ["/bin/sh", "-c", listScript, "sh", path] }
    static func hashing(_ root: String) -> [String] { ["/bin/sh", "-c", hashScript, "sh", root] }
}

@Suite struct PeerScriptsTests {
    private func same(_ a: String, _ b: String) -> Bool { Array(a.utf8) == Array(b.utf8) }
    private func same(_ a: [String], _ b: [String]) -> Bool { a.map { Array($0.utf8) } == b.map { Array($0.utf8) } }

    @Test func scriptsAreTheOnesSentBeforeByteForByte() {
        let pairs: [(String, String)] = [(PeerScripts.probe, Before.probe), (PeerScripts.onlyOn, Before.onlyOn), (PeerScripts.factsFile, Before.factsFile), (PeerScripts.factsFolder, Before.factsFolder),
                                         (PeerScripts.asksName, Before.name), (PeerScripts.ask, Before.ask), (PeerScripts.look, Before.look), (PeerScripts.withdraw, Before.withdraw),
                                         (PeerScripts.agentbar, Before.agentbarScript), (PeerScripts.near, Before.nearScript), (PeerScripts.port, Before.port), (PeerScripts.cable, Before.cable), (PeerScripts.list, Before.listScript), (PeerScripts.hash, Before.hashScript),
                                         // and the names SyncKit and its tests still use
                                         (MacProbe.script, Before.probe), (MacProbe.onlyOn, Before.onlyOn), (SyncEngine.agentbarScript, Before.agentbarScript), (SyncEngine.nearScript, Before.nearScript), (FarPort.ask, Before.port), (CableWay.ask, Before.cable), (Copier.listScript, Before.listScript),
                                         (Copier.hashScript, Before.hashScript), (Asks.ask, Before.ask), (Asks.look, Before.look), (Asks.withdraw, Before.withdraw), (Asks.name, Before.name),
                                         (SharedFacts.file, Before.factsFile), (SharedFacts.folder, Before.factsFolder)]
        for (i, (now, then)) in pairs.enumerated() { #expect(same(now, then), "pair \(i)") }
    }
    @Test func commandsAreTheOnesSentBefore() {
        let uuid = UUID().uuidString, id = UUID().uuidString.lowercased(), me = "pro", path = "~/.claude/projects", root = "/Users/x/it's é/projects"
        #expect(same(PeerScripts.alive, Before.alive) && same(PeerScripts.probing, Before.probing) && same(PeerScripts.echo, Before.echo) && same(PeerScripts.count, Before.count))
        #expect(same(PeerScripts.readFacts, Before.readFacts))
        #expect(same(PeerScripts.call(me: me), Before.call(me)) && same(PeerScripts.call(on: uuid, me: me), Before.callOn(uuid, me)))
        #expect(same(PeerScripts.call(only: uuid, me: me, near: true), Before.callOnly(Before.nearScript, uuid, me)) && same(PeerScripts.call(only: uuid, me: me, near: false), Before.callOnly(Before.agentbarScript, uuid, me)))
        for (u, a) in [(nil, nil), (uuid, nil), (nil, 1_767_100_000.25), (uuid, 1_767_100_000)] as [(String?, Double?)] { #expect(same(PeerScripts.following(on: u, me: me, after: a), Before.follow(u, me, a))) }
        #expect(same(PeerScripts.askingPort, ["/bin/sh", "-c", Before.port]) && same(PeerScripts.askingCable, ["/bin/sh", "-c", Before.cable]))
        for s in [PeerScripts.ask, PeerScripts.look, PeerScripts.withdraw] { #expect(same(PeerScripts.asking(s, id: id), Before.asking(s, id))) }
        #expect(same(PeerScripts.listing(path), Before.listing(path)) && same(PeerScripts.hashing(root), Before.hashing(root)))
        for (r, b) in [(false, Int64(1)), (true, 4 * 1_048_576), (false, SpeedCaps.macBytes), (true, 0)] { #expect(same(PeerScripts.zeros(random: r, bytes: b), Before.zeros(r, b))) }
    }
    @Test(arguments: ["plain", "it's", "''", "a'\u{301}; echo broken; echo '\u{301}b", "é ü \u{1F468}\u{200D}\u{1F469} \\ \" $HOME `id`", "line\nbreak", ""])
    func quotingIsUnchanged(_ s: String) {
        #expect(same(Quote.word(s), Before.word(s)) && same(Quote.command([s, "x y", s]), Before.command([s, "x y", s])))
        #expect(same(Quote.ascii(Quote.command([s, s])), Before.ascii(Before.command([s, s]))))
    }
    @Test(arguments: ["plain", "it's", "''", "a'\u{301}; echo broken; echo '\u{301}b", "é ü \u{1F468}\u{200D}\u{1F469} \\ \" $HOME `id`", "line\nbreak", ""])
    func wordsReadBackExactlyWhatWasWritten(_ s: String) throws {
        let w = ["/bin/sh", "-c", PeerScripts.list, "sh", s, "x y"]
        for line in [PeerScripts.command(w), PeerScripts.ascii(PeerScripts.command(w))] {
            let back = try #require(PeerScripts.words(line)); #expect(same(back, w)); #expect(PeerScripts.isSent(line, as: back))
        }
    }

    /// Every command a sync, a forced sync, a word to the other Mac and a speed test send has a shape the gate on the other Mac knows.
    @Test func everyCommandTheEngineSendsIsOneTheGateKnows() async throws {
        let b = try await Bench(); defer { b.done() }
        try b.write("one\n", b.chat("p/a.jsonl", on: b.home)); try b.write("far\n", b.chat("p q/it's é.jsonl", on: b.peerHome))
        _ = try await b.engine.sync(force: false) { _ in }
        try b.share(library: try #require(b.read(b.drive.appending(path: "chats/.library-id"))), copied: Date())
        try b.installAgentbar(.init(req: "r", text: "A sync is already running.", data: Wire.value(MacSnapshot(id: "mini", title: "far"))))
        _ = try await b.engine.sync(force: true) { _ in }
        _ = await b.engine.tell(LifeWord(n: 1, state: .asleep, because: .lid, uuid: FakeLink.uuid(b.home)), within: 1)
        b.link.closed = true; _ = await b.engine.tell(LifeWord(n: 2, state: .asleep, because: .lid, uuid: FakeLink.uuid(b.home)), within: 1)
        _ = try await b.engine.linkSpeed(peer: "mini", bytes: 2 * 1_048_576, seconds: 2)
        // The question about chat sharing: FakeLink stands in for it with a script of its own (ChatPermissionReceiptTests); SSHTransport sends
        // PeerScripts.call(only:me:near:), which is checked in commandsAreTheOnesSentBefore.
        let all = (b.link.sent + b.link.streamed).filter { !($0.count > 3 && $0[3] == "sync-permission") }
        var seen = Set<String>()
        for w in all {
            let shape = PeerScripts.shape(w); #expect(shape != nil, "\(w.prefix(2)) \(w.dropFirst(3))")
            if let shape { seen.insert(String(describing: shape).prefix { $0 != "(" }.description) }
            for line in [PeerScripts.command(w), PeerScripts.ascii(PeerScripts.command(w))] { #expect(PeerScripts.words(line).map { same($0, w) } == true && PeerScripts.isSent(line, as: w)) }
        }
        // "alive" is sent by SSHTransport.open itself, which FakeLink stands in for: see commandsAreTheOnesSentBefore.
        #expect(seen.isSuperset(of: ["probe", "facts", "callOnly", "ask", "look", "withdraw", "list", "hash", "echo", "count", "zeros"]), "\(seen.sorted())")
    }

    /// rsync writes the command for the far Mac itself. This is what it writes, through the very arguments `fetch` uses.
    @Test func theFetchIsOneTheGateKnows() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "gate-fetch-\(UUID().uuidString.prefix(8))"); defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appending(path: "into"), withIntermediateDirectories: true)
        let fake = dir.appending(path: "ssh"), said = dir.appending(path: "said"), list = dir.appending(path: "list")
        try Data("#!/bin/sh\nshift\nprintf '%s' \"$*\" > \"\(said.path)\"\nexit 1\n".utf8).write(to: fake); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        try Data("./a.jsonl\n".utf8).write(to: list)
        let folder = "/Users/x/it's é chats"
        // A fetch, and one that goes on where it stopped.
        for how in [[], SSHTransport.goOn] {
            try? FileManager.default.removeItem(at: said)
            _ = await Shell.run("/usr/bin/rsync", SSHTransport.fetchArguments(list: list, ssh: fake.path, host: "mini", folder: folder, into: dir.appending(path: "into"), how: how), timeout: 20)
            let line = try String(contentsOf: said, encoding: .utf8), w = try #require(PeerScripts.words(line), "\(line)")
            #expect(PeerScripts.shape(w) == .fetch(folder + "/") && PeerScripts.isSent(line, as: w), "\(line)")
        }
    }

    /// The gate on the other Mac checks names by PeerScripts.kept. The copier lists by it too, so the two cannot differ.
    @Test func theRulesTheGateKeepsAreTheOnesTheCopierListsBy() {
        let names = ["a.jsonl", "p q/it's é.jsonl", "settings.json", "x/auth.json", "secrets/a.jsonl", "Secrets/x", ".env.local", "k.pem", "my-token.txt", "a.sqlite", "a.db-wal",
                     ".DS_Store", "._a", ".agenthelper-part-1", "../x", "a/../x", "/etc/passwd", "./a.jsonl", "a//b", "a/", "", "a\nb", "a\tb", "a\u{0}b", "..\u{301}/x",
                     "c1/.system_generated/logs/transcript.jsonl", "c1/.system_generated/logs/transcript_full.jsonl", "c1/picture.png", "c1/.system_generated/logs/other.jsonl"]
        let gemini = ["p/chats/session-2026-12-30T10-00-a1b2c3d4.jsonl", "p/chats/session-1.json", "p/chats/session-p1/h1.jsonl", "p/.project_root", "p/logs.json", "p/checkpoint-tag.json",
                      "p/tool-outputs/s/out.json", "p/shell_history", "p/chats/notes.json", "p/chats/session-p1/deeper/h2.jsonl", "p/chats/session-p1/h1.json", "bin/rg", "bin/chats/session-x.jsonl", "top.json", "p/chats/session-secrets.jsonl"]
        for store in ["claude-projects", "x", ChatStore.transcripts, ChatStore.transcripts + "-ide", "gemini-tmp", "gemini-sandbox-tmp"] {
            for n in names + gemini { var l = Left(); #expect(Copier.usable(n, &l, store) == (PeerScripts.kept(n, store: store) == nil), "\(store) \(n.debugDescription)") }
        }
        #expect(PeerScripts.kept("c1/picture.png", store: ChatStore.transcripts) == .notChat && PeerScripts.kept("settings.json", store: "x") == .login && PeerScripts.kept("../x", store: "x") == .name)
        // Of Gemini CLI's folders, only its chats and the marker naming their project. Logs, tool output, checkpoints and its programs stay.
        for store in ChatStore.usual.filter({ $0.kind == Provider.gemini.rawValue }).map(\.id) {
            #expect(gemini.filter { PeerScripts.kept($0, store: store) == nil } == Array(gemini.prefix(4)), "\(store)")
            #expect(PeerScripts.kept("p/logs.json", store: store) == .notChat && PeerScripts.kept("p/chats/session-token.jsonl", store: store) == .login)
        }
        #expect(Set(ChatStore.usual.filter { $0.kind == Provider.gemini.rawValue }.map(\.id)) == ["gemini-tmp", "gemini-sandbox-tmp"])
        #expect(ChatStore.transcripts == PeerScripts.transcriptStores && FileCopy.skip("a.sqlite") == .database && FileCopy.skip("a/.netrc") == .login && FileCopy.isShut(".Credentials-x"))
    }
    /// The hash's input is written once, in PeerScripts, and read back there by the gate.
    @Test func theHashInputIsWrittenAsBeforeAndReadBack() {
        let files: [(size: Int64, rel: String)] = [(4, "a.jsonl"), (0, "p q/it's é.jsonl"), (123_456_789_012, "b/c.jsonl")]
        let before = files.map { "\($0.size)\t\($0.rel)" }.joined(separator: "\n") + "\n"
        #expect(same(PeerScripts.hashInput(files), before))
        let back = PeerScripts.hashLines(Array(before.utf8)); #expect(back.map { $0.map(\.size) } == files.map(\.size) && back.map { same($0.map(\.rel), files.map(\.rel)) } == true)
        #expect(PeerScripts.hashLines(Array("\n".utf8))?.isEmpty == true && PeerScripts.hashLines([]) == nil && PeerScripts.hashLines(Array("4\ta\n\n".utf8)) == nil && PeerScripts.hashLines(Array("+4\ta\n".utf8)) == nil)
    }
    /// What this Mac's openrsync sent first, captured from a real fetch: version 29, no filter rules, the names, an empty name, and then the rest.
    @Test func theStartOfAFetchIsReadAsOpenrsyncSendsIt() {
        let seen: [UInt8] = [0x1d, 0, 0, 0, 0, 0, 0, 0] + Array("a b.jsonl".utf8) + [0] + Array("sub/c.jsonl".utf8) + [0, 0] + [0, 0, 0, 0, 0, 0, 0xa0, 0, 0, 0]
        #expect(PeerScripts.FetchStart.read(seen) == .done(version: [0x1d, 0, 0, 0], names: ["a b.jsonl", "sub/c.jsonl"], used: 8 + 10 + 12 + 1))
        #expect(PeerScripts.FetchStart.bytes(version: [0x1d, 0, 0, 0], names: ["a b.jsonl", "sub/c.jsonl"]) == Array(seen.prefix(31)))
        for n in 0..<31 { #expect(PeerScripts.FetchStart.read(Array(seen.prefix(n))) == .more, "\(n)") }
        #expect(PeerScripts.FetchStart.read([28, 0, 0, 0]) == .bad && PeerScripts.FetchStart.read([29, 0, 0, 0, 1, 0, 0, 0]) == .bad && PeerScripts.FetchStart.read([29, 0, 0, 0, 0, 0, 0, 0, 0xff, 0]) == .bad)
        #expect(PeerScripts.FetchStart.read([29, 0, 0, 0, 0, 0, 0, 0, 0]) == .done(version: [29, 0, 0, 0], names: [], used: 9))
    }
    /// `links` is only read on the other Mac. A call that gets no answer is "no usable answer", never "may or may not have happened".
    @Test func linksOnAnotherMacIsOnlyARead() async throws {
        let b = try await Bench(); defer { b.done() }
        try b.installAgentbar(.init(req: "r"), extra: "sleep 20")
        await #expect { _ = try await b.engine.call(peer: "mini", verb: "links", args: [:], caller: Caller(agent: "t", pid: 1), timeout: 2) } throws: { ($0 as? Failure)?.code == .peerDown }
    }

    @Test func theAppKeyAndItsHostsAreAddedOnlyOnceTheKeyIsThere() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "gate ssh \(UUID().uuidString.prefix(8))"), fm = FileManager.default; defer { try? fm.removeItem(at: dir) }
        let link = dir.appending(path: "Application Support/link"), key = link.appending(path: "mah_ed25519"), known = link.appending(path: "known_hosts"), home = dir.appending(path: "home")
        try fm.createDirectory(at: link, withIntermediateDirectories: true); try fm.createDirectory(at: home.appending(path: ".ssh"), withIntermediateDirectories: true)
        let t = SSHTransport(base: dir, key: key, knownHosts: known, sshHome: home.path)
        func value(_ o: [String], _ name: String) -> [String] { zip(o, o.dropFirst()).filter { $0.0 == "-o" && $0.1.hasPrefix(name + "=") }.map { String($0.1.dropFirst(name.count + 1)) } }
        var o = await t.options("mini")
        #expect(value(o, "IdentityFile").isEmpty && value(o, "UserKnownHostsFile").isEmpty)
        #expect(value(o, "BatchMode") == ["yes"] && value(o, "ConnectTimeout") == ["4"] && value(o, "ControlMaster") == ["auto"])

        try Data("stand-in, not a key".utf8).write(to: key); try Data("x".utf8).write(to: home.appending(path: ".ssh/id_ed25519"))
        o = await t.options("mini")
        #expect(value(o, "IdentityFile") == ["\"~/.ssh/id_ed25519\"", "\"\(key.path)\""])
        #expect(value(o, "UserKnownHostsFile") == ["\"~/.ssh/known_hosts\" \"~/.ssh/known_hosts2\" \"\(known.path)\""])
        #expect(value(o, "BatchMode") == ["yes"] && value(o, "ConnectTimeout") == ["4"] && value(o, "ControlMaster") == ["auto"] && value(o, "ControlPersist") == ["\(SSHTransport.keptOpen)"])
        #expect(value(o, "StrictHostKeyChecking").isEmpty && value(o, "IdentitiesOnly").isEmpty && !o.contains { $0.lowercased().contains("accept-new") })
        #expect(o.starts(with: SSHTransport.quiet))
        for args in [o, MacProbe.discoveryOptions, SSHTransport.quiet] {
            #expect(value(args, "KexAlgorithms") == ["^mlkem768x25519-sha256,sntrup761x25519-sha512"])
        }

        // ssh itself reads them as meant, paths with spaces whole. -F /dev/null: none of the owner's settings are read, and nothing connects.
        let g = await Shell.run("/usr/bin/ssh", ["-F", "/dev/null", "-G"] + o + ["mini"], timeout: 10)
        let lines = g.out.split(separator: "\n").map(String.init)
        #expect(lines.contains("identityfile \(key.path)") && lines.contains("identityfile ~/.ssh/id_ed25519"), "\(g.out) \(g.err)")
        // ssh shows ~ filled in, and the app's file whole, spaces and all.
        let known3 = lines.filter { $0.hasPrefix("userknownhostsfile ") }; #expect(known3.count == 1 && known3[0].hasSuffix("/.ssh/known_hosts2 " + known.path) && known3[0].contains("/.ssh/known_hosts "), "\(known3)")
        #expect(lines.contains("batchmode yes") && !lines.contains { $0 == "stricthostkeychecking false" || $0 == "stricthostkeychecking accept-new" }, "\(lines.filter { $0.hasPrefix("stricthost") })")

        // A folder ssh would read in its own way is left alone.
        let odd = dir.appending(path: "100%/link"); try fm.createDirectory(at: odd, withIntermediateDirectories: true); try Data("x".utf8).write(to: odd.appending(path: "mah_ed25519"))
        #expect(await SSHTransport(base: dir, key: odd.appending(path: "mah_ed25519"), knownHosts: odd.appending(path: "known_hosts"), sshHome: home.path).linkOptions().isEmpty)
    }
}
