import Foundation
import Testing
import HelperCore
@testable import agentbar

/// `agentbar peer-gate`: what another Mac may run here with the app's key. Temporary homes only; never the real ~/.ssh, and no sshd.
@Suite struct PeerGateTests {
    static let peer = "6F1C2D3E-4A5B-4C6D-8E7F-0123456789AB", stranger = "11111111-2222-4333-8444-555555555555", here = "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"

    /// A home with three shared chat folders: one by "~/", one by its full path with a quote, a space and an accent in it, and one of
    /// Antigravity's transcripts. Beside the chats: a file of settings, a link out of the folder, a linked folder, and files outside.
    /// `keys`: the lines between the app's marks in its own authorized_keys, which AGENTHELPER_SSH_DIR points at.
    /// The facts are as SyncKit writes them for the other Macs: chats "ask" while copying is on, and never a folder. The folders come only
    /// from the running helper's live answer (`live`), which `serve()` gives the program on the place's own socket.
    final class Place: @unchecked Sendable {
        let root: URL, home: URL, base: URL, facts: URL, near: URL, far: URL, brain: URL, outside: URL, ssh: URL
        /// Whether the helper here says yes for `PeerGateTests.peer` now: the owner shares chats with it.
        var live: Bool
        private var helper: FakeHelper?
        init(chats: String = "ask", with: [String] = [PeerGateTests.peer], facts write: Bool = true, keys: [String]? = nil, live: Bool = true, stores factStores: [[String: String]] = []) throws {
            self.live = live
            let fm = FileManager.default
            root = URL(fileURLWithPath: fm.temporaryDirectory.appending(path: "peer gate \(UUID().uuidString.prefix(8))").path).resolvingSymlinksInPath()
            home = root.appending(path: "home"); base = root.appending(path: "base"); facts = base.appending(path: PeerScripts.factsFile)
            near = home.appending(path: ".claude/projects"); far = root.appending(path: "it's é chats"); brain = root.appending(path: "brain"); outside = root.appending(path: "outside")
            ssh = root.appending(path: "ssh")
            for u in [near, far, base, outside, ssh, far.appending(path: "sub"), brain.appending(path: "c1/.system_generated/logs")] { try fm.createDirectory(at: u, withIntermediateDirectories: true) }
            try Data("one\n".utf8).write(to: far.appending(path: "a b.jsonl"))
            try Data("two\n".utf8).write(to: far.appending(path: "sub/c.jsonl")); try Data("sibling\n".utf8).write(to: far.appending(path: "sub/d.jsonl"))
            try Data("{\"key\":\"never\"}\n".utf8).write(to: far.appending(path: "settings.json"))
            try Data("far away\n".utf8).write(to: outside.appending(path: "f.jsonl"))
            try fm.createSymbolicLink(atPath: far.appending(path: "lnk").path, withDestinationPath: "../outside")
            try fm.createSymbolicLink(atPath: far.appending(path: "lx.jsonl").path, withDestinationPath: "../outside/f.jsonl")
            try Data("said\n".utf8).write(to: brain.appending(path: "c1/.system_generated/logs/transcript.jsonl")); try Data("png".utf8).write(to: brain.appending(path: "c1/picture.png"))
            let o: [String: Any] = ["macID": "mini", "chats": chats, "with": with, "stores": factStores]
            if write { try JSONSerialization.data(withJSONObject: o).write(to: facts) }
            try writeKeys(keys ?? [Self.line(PeerGateTests.peer)])
        }
        deinit { helper?.stop(); try? FileManager.default.removeItem(at: root) }
        /// What the helper shares with that Mac: three folders, one by "~/".
        var stores: [(id: String, path: String)] { [("claude-projects", "~/.claude/projects"), ("x", far.path), ("antigravity-transcripts", brain.path)] }
        func shares(_ uuid: String) -> [(id: String, path: String)]? { live && uuid == PeerGateTests.peer.uppercased() ? stores : nil }
        /// A stand-in helper on this place's socket, answering the gate's question as the real one does.
        func serve() throws {
            helper = try FakeHelper(socket: base.appending(path: "s").path) { [weak self] r in
                guard let self, r.verb == PeerScripts.gateVerb, let mac = r.args["mac"]?.string, let got = self.shares(mac) else {
                    return Answer(req: r.id, outcome: .notDone, error: Failure(.notYours, "No."))
                }
                return Answer(req: r.id, data: .object(["stores": .array(got.map { .object(["id": .string($0.id), "path": .string($0.path)]) })]))
            }
        }
        /// The helper stops: its socket goes.
        func stopHelper() { helper?.stop(); helper = nil }
        var keys: URL { ssh.appending(path: "authorized_keys") }
        /// How LinkKit writes a trusted Mac's line, with the owner's own lines around the block.
        static func line(_ uuid: String) -> String { "command=\"/Applications/Mac Agent Helper.app/Contents/MacOS/agentbar peer-gate \(uuid)\",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIStandIn mah:\(uuid)" }
        func writeKeys(_ lines: [String], marks: Bool = true) throws {
            let block = marks ? [LinkPaths.beginMark] + lines + [LinkPaths.endMark] : lines
            try Data((["ssh-ed25519 AAAAOwnersOwn owner@laptop"] + block + ["ssh-rsa AAAAAnother owner@desk"]).map { $0 + "\n" }.joined().utf8).write(to: keys)
        }
        /// As `pwd -P` gives it there.
        func real(_ u: URL) -> String { u.path.withCString { p in realpath(p, nil).map { defer { free($0) }; return String(cString: $0) } } ?? u.path }
        func decide(_ line: String?, as uuid: String? = PeerGateTests.peer) -> PeerGate.Decision { PeerGate.decide(uuid, line, facts: facts, keys: keys, home: home.path, shares: shares) }
        var env: [String: String] { ["HOME": home.path, "AGENTHELPER_HOME": base.path, "AGENTHELPER_SSH_DIR": ssh.path, "PATH": "/usr/bin:/bin"] }
        func store(_ root: String) -> String? { PeerGate.store(of: PeerGate.shared(facts, with: PeerGateTests.peer, shares) ?? [], root, home: home.path) }
    }

    /// Everything the helper sends, built from PeerScripts.
    private func sent(_ p: Place) -> [[String]] {
        let id = UUID().uuidString.lowercased()
        var o = [PeerScripts.alive, PeerScripts.probing, PeerScripts.call(me: "pro"), PeerScripts.call(on: Self.here, me: "mac-1a2b3c4d"), PeerScripts.readFacts,
                 PeerScripts.call(only: Self.here, me: "pro", near: true), PeerScripts.call(only: Self.here, me: "pro", near: false),
                 PeerScripts.following(on: nil, me: "pro", after: nil), PeerScripts.following(on: Self.here, me: "pro", after: 1_767_100_000.25), PeerScripts.askingPort, PeerScripts.askingCable,
                 PeerScripts.echo, PeerScripts.count, PeerScripts.zeros(random: false, bytes: SpeedCaps.macBytes), PeerScripts.zeros(random: true, bytes: 1)]
        o += [PeerScripts.ask, PeerScripts.look, PeerScripts.withdraw].map { PeerScripts.asking($0, id: id) }
        o += ["~/.claude/projects", p.far.path].map(PeerScripts.listing) + [p.real(p.near), p.real(p.far)].map(PeerScripts.hashing)
        return o
    }
    private func fetch(_ path: String, flags: [String] = PeerScripts.rsyncFetch) -> (line: String, words: [String]) {
        let w = PeerScripts.rsyncServer + flags + [".", path]
        return ((w.dropLast()).joined(separator: " ") + " " + PeerScripts.ascii(PeerScripts.word(path)), w)
    }

    /// Each command the helper sends, word for word: run as sent (several are fixed `/bin/sh -c` scripts, compared byte for byte), and the
    /// hash and the fetch with the store whose rules decide which names they may read.
    @Test func everyCommandTheHelperSendsIsLetThroughAsSent() throws {
        let p = try Place()
        for w in sent(p) {
            let want: PeerGate.Decision = w.count == 5 && w[2] == PeerScripts.hash ? .hash(words: w, root: w[4], store: w[4] == p.real(p.near) ? "claude-projects" : "x") : .run(path: w[0], words: w)
            for line in [PeerScripts.ascii(PeerScripts.command(w)), PeerScripts.command(w)] { #expect(p.decide(line) == want, "\(w.prefix(2)) \(w.dropFirst(3))") }
        }
        for (root, store) in [(p.real(p.near), "claude-projects"), (p.real(p.far), "x"), (p.real(p.brain), "antigravity-transcripts")] {
            let f = fetch(root + "/"); #expect(p.decide(f.line) == .fetch(words: f.words, root: root, store: store), "\(f.line)")
        }
        // The order openrsync on macOS 26 uses, and the same going on where it stopped.
        let root = p.real(p.far)
        for flags in [["-r", "-t", "--relative", "--dirs", "--files-from=-", "--from0"], ["--append", "--inplace", "-r", "-t", "--relative", "--dirs", "--files-from=-", "--from0"]] {
            let f = fetch(root + "/", flags: flags); #expect(p.decide(f.line) == .fetch(words: f.words, root: root, store: "x"), "\(flags)")
        }
        // Not the flags in another order, a part of them, or the file list left out.
        for flags in [["-t", "-r", "--relative", "--dirs", "--files-from=-", "--from0"], ["-r", "-t"], ["--append", "-r", "-t", "--relative", "--dirs", "--files-from=-", "--from0"]] {
            #expect(p.decide(fetch(p.real(p.far) + "/", flags: flags).line) == .refuse, "\(flags)")
        }
        // A follow whose time is not one this Mac would write, or with words after it.
        let me = PeerScripts.following(on: nil, me: "pro", after: nil)
        for w in [me + ["--after", "1e9"], me + ["--after", "-1.0"], me + ["--after", "1.0", "x"], me + ["x"]] { #expect(p.decide(PeerScripts.command(w)) == .refuse, "\(w.suffix(3))") }
    }

    /// The names of a fetch come over rsync's connection, so the gate can read them only when rsync is asked to take them from there.
    /// Without them rsync would send the whole folder. That every other flag is exactly the helper's is the shape table's to test.
    @Test func aFetchWhoseNamesTheGateCannotReadIsRefused() throws {
        let p = try Place(), root = p.real(p.far) + "/", all = ["-r", "-t", "--relative", "--dirs", "--files-from=-", "--from0"]
        for drop in ["--files-from=-", "--from0"] { #expect(p.decide(fetch(root, flags: all.filter { $0 != drop }).line) == .refuse, "without \(drop)") }
        #expect(p.decide(fetch(root, flags: ["-r", "-t", "--relative", "--dirs"]).line) == .refuse && p.decide(fetch(root, flags: ["-r"]).line) == .refuse)
        for extra in [["-r"], ["--files-from=/etc/passwd"], ["--from0"], ["-l"], ["-L"], ["--copy-links"], ["--files-from=-"]] { #expect(p.decide(fetch(root, flags: all + extra).line) == .refuse, "with \(extra)") }
        #expect(p.decide(fetch(root, flags: []).line) == .refuse)
    }

    @Test func anythingElseIsRefused() throws {
        let p = try Place(), alive = PeerScripts.ascii(PeerScripts.command(PeerScripts.alive)), call = PeerScripts.command(PeerScripts.call(me: "pro"))
        let c = PeerScripts.command, id = UUID().uuidString.lowercased(), root = p.real(p.far)
        let refused: [String?] = [
            nil, "", " ", "sh", "bash -i", "/bin/sh", "'/bin/sh'", "'/bin/sh' '-i'", "'/bin/bash' '-i'", "rm -rf ~", "'/bin/rm' '-rf' '~'", c(["/bin/rm", "-rf", p.home.path]),
            "/usr/bin/true", "'/usr/bin/true' 'extra'", alive + " extra", alive + " 'extra'", alive + "; rm -rf ~", alive + ";rm -rf ~", alive + " && rm -rf ~", alive + "&&id",
            alive + " | sh", alive + "|sh", alive + " `id`", alive + "`id`", alive + " $(id)", alive + "$(id)", alive + "\n" + alive, alive + "\n", alive + "\nrm -rf ~", " " + alive, alive + " ", alive + "  " + alive,
            alive + " > /tmp/x", alive + " & sh", call + " 'x'", call + "; sh", c(PeerScripts.call(me: "pro; rm -rf ~")), c(PeerScripts.call(me: "-x")), c(PeerScripts.call(me: "$(id)")), c(PeerScripts.call(me: "")),
            c(PeerScripts.call(on: Self.here.lowercased(), me: "pro")), c(PeerScripts.call(on: "x", me: "pro")),
            c(["/bin/sh", "-c", "id"]), c(["/bin/sh", "-c", PeerScripts.probe + "; id"]), c(["/bin/sh", "-c", PeerScripts.agentbar]), c(["/bin/sh", "-c", PeerScripts.agentbar, "agentbar", "--json", "--peer", "pro", "raw", "extra"]),
            c(["/bin/sh", "-c", PeerScripts.agentbar, "agentbar", "--json", "--peer", "pro", "install"]), c(["/bin/bash", "-c", PeerScripts.probe]), c(["/bin/sh", "-c", PeerScripts.probe + "\u{301}"]),
            c(PeerScripts.asking(PeerScripts.ask, id: "../x")), c(PeerScripts.asking(PeerScripts.ask, id: id.uppercased())), c(PeerScripts.asking("rm -rf ~", id: id)),
            c(PeerScripts.listing("/etc")), c(PeerScripts.listing("/")), c(PeerScripts.listing("~/.ssh")), c(PeerScripts.listing(p.far.path + "/..")), c(PeerScripts.listing(p.far.path + "\n")),
            c(PeerScripts.hashing("/private/etc")), c(PeerScripts.hashing(p.home.path)), c(PeerScripts.hashing("~/.claude/projects")), c(PeerScripts.hashing(root + "/sub")),
            c(["/bin/dd", "if=/dev/disk0", "bs=1048576", "count=1"]), c(["/bin/dd", "if=/dev/zero", "bs=1048576", "count=99999999"]), c(["/bin/dd", "if=/dev/zero", "bs=1048576", "count=0"]),
            c(["/bin/dd", "if=/dev/zero", "of=/tmp/x", "bs=1048576", "count=1"]), c(["/bin/dd", "if=/dev/zero", "bs=1048576", "count=01"]),
            c(["/bin/cat", "/etc/passwd"]), c(["/usr/bin/wc", "-c", "/etc/passwd"]), c(["/usr/bin/wc"]), c(["cat"]),
            "rsync --server -r . " + PeerScripts.word(root + "/"), "rsync --sender --server -r . " + PeerScripts.word(root + "/"), "rsync --server --sender -r " + PeerScripts.word(root + "/"),
            "rsync --server --sender -e sh -r . " + PeerScripts.word(root + "/"), "rsync --server --sender -r -e.LsfxC . " + PeerScripts.word(root + "/"), "rsync --server --sender --rsync-path=sh . " + PeerScripts.word(root + "/"),
            "rsync --server --sender --remove-source-files -r . " + PeerScripts.word(root + "/"), "rsync --server --sender -r -r . " + PeerScripts.word(root + "/"),
            "rsync --server --sender -r . " + PeerScripts.word(root), "rsync --server --sender -r . /etc/", "rsync --server --sender -r . " + PeerScripts.word("/private/etc/"),
            "rsync --server --sender -r . " + PeerScripts.word(p.home.path + "/"), "rsync --server --sender -r . " + PeerScripts.word(root + "/") + "; sh", "rsync --server . " + PeerScripts.word(root + "/"),
            "/usr/bin/rsync --server --sender -r . " + PeerScripts.word(root + "/"), "scp -f /etc/passwd", "internal-sftp", "/usr/libexec/sftp-server",
        ]
        for (i, line) in refused.enumerated() { #expect(p.decide(line) == .refuse, "\(i): \(line.map { String($0.prefix(80)) } ?? "no command")") }
        // The gate's own argument must be a hardware ID.
        #expect(p.decide(alive, as: nil) == .refuse && p.decide(alive, as: "x") == .refuse && p.decide(alive, as: "") == .refuse)
    }

    @Test func chatFoldersOnlyForAMacThisOneSharesWith() throws {
        func listed(_ p: Place) -> PeerGate.Decision { p.decide(PeerScripts.command(PeerScripts.listing("~/.claude/projects"))) }
        func fetched(_ p: Place) -> PeerGate.Decision { p.decide(fetch(p.real(p.far) + "/").line) }
        let alive = PeerScripts.command(PeerScripts.alive)
        // Not without both: the facts saying chats may be asked for by that Mac, and the running helper's yes now. Folders in the facts,
        // as an older version wrote them, count for nothing.
        let old = [["id": "x", "path": "~/.claude/projects"]]
        for p in [try Place(chats: "off"), try Place(chats: "away"), try Place(with: [Self.stranger]), try Place(with: []), try Place(facts: false),
                  try Place(live: false), try Place(chats: "on", live: false, stores: old)] {
            #expect(listed(p) == .refuse && fetched(p) == .refuse && p.decide(PeerScripts.command(PeerScripts.hashing(p.real(p.far)))) == .refuse)
            #expect(p.decide(alive) == .run(path: "/usr/bin/true", words: PeerScripts.alive))
        }
        let p = try Place(with: [Self.peer.lowercased()]); #expect(listed(p) != .refuse && fetched(p) != .refuse)
        #expect(try Place(chats: "on").decide(PeerScripts.command(PeerScripts.listing("~/.claude/projects"))) != .refuse)      // as an older version wrote it
        // The owner stops sharing with that Mac: the very next command is refused.
        p.live = false; #expect(listed(p) == .refuse && fetched(p) == .refuse); p.live = true
        #expect(p.decide(PeerScripts.command(PeerScripts.listing("~/.claude/projects")), as: Self.stranger) == .refuse)
        // A shared folder that is reached inside a folder for logins is not one the copying Mac would take either.
        let shut = p.near.appending(path: "secrets"); try FileManager.default.createDirectory(at: shut, withIntermediateDirectories: true)
        #expect(p.store(p.real(p.near)) == "claude-projects" && p.store(p.real(shut)) == nil)
    }

    /// The rules the copying Mac lists by (PeerScripts.kept), kept to here for each name a hash or a fetch asks for.
    @Test func theHashAndTheFetchReadOnlyFilesTheHelperShares() throws {
        let p = try Place(), far = p.real(p.far), brain = p.real(p.brain)
        #expect(PeerGate.check(["a b.jsonl", "sub/c.jsonl"], root: far, store: "x") == ["a b.jsonl", "sub/c.jsonl"])
        // Names the helper never asks for: the whole command is refused.
        for bad in ["settings.json", "../outside/f.jsonl", "sub/../settings.json", p.outside.path + "/f.jsonl", "/etc/passwd", "./a b.jsonl", "sub//c.jsonl", "sub/", "", "a\nb.jsonl", "a\tb", "x.sqlite", "secrets/a.jsonl", ".env"] {
            #expect(PeerGate.check(["a b.jsonl", bad], root: far, store: "x") == nil, "\(bad.debugDescription)")
        }
        #expect(PeerGate.check(["c1/picture.png"], root: brain, store: "antigravity-transcripts") == nil)
        #expect(PeerGate.check(["c1/.system_generated/logs/transcript.jsonl"], root: brain, store: "antigravity-transcripts") == ["c1/.system_generated/logs/transcript.jsonl"])
        // Gemini CLI's logs, tool output and checkpoints are never read for another Mac, whatever it asks.
        for store in ["gemini-tmp", "gemini-sandbox-tmp"] {
            for bad in ["p/logs.json", "p/checkpoint-tag.json", "p/tool-outputs/s/out.json", "bin/rg", "p/chats/notes.json"] { #expect(PeerGate.check(["p/chats/session-a.jsonl", bad], root: far, store: store) == nil, "\(store) \(bad)") }
        }
        // Names it may ask for that are not a plain file here now: a link, through a linked folder, a folder, or gone. Left out, the rest still read.
        #expect(PeerGate.check(["lx.jsonl", "lnk/f.jsonl", "sub", "gone.jsonl", "a b.jsonl"], root: far, store: "x") == ["a b.jsonl"])
        // The hash's own input, as the helper writes it.
        func hash(_ files: [(Int64, String)]) -> String? { PeerGate.hashInput(Array(PeerScripts.hashInput(files.map { (size: $0.0, rel: $0.1) }).utf8), root: far, store: "x").map { String(decoding: $0, as: UTF8.self) } }
        #expect(hash([(4, "a b.jsonl"), (4, "sub/c.jsonl")]) == "4\ta b.jsonl\n4\tsub/c.jsonl\n")
        #expect(hash([(4, "a b.jsonl"), (9, "lnk/f.jsonl")]) == "4\ta b.jsonl\n" && hash([]) == "\n")
        for bad: [(Int64, String)] in [[(4, "a b.jsonl"), (9, "../outside/f.jsonl")], [(9, p.outside.path + "/f.jsonl")], [(9, "settings.json")]] { #expect(hash(bad) == nil, "\(bad)") }
        for raw in ["4\ta b.jsonl", "-4\ta b.jsonl\n", "4 a b.jsonl\n", "\ta b.jsonl\n", "4\ta b.jsonl\n\n", "1234567890123456789\ta b.jsonl\n", "$(id)\ta b.jsonl\n"] {
            #expect(PeerGate.hashInput(Array(raw.utf8), root: far, store: "x") == nil, "\(raw.debugDescription)")
        }
    }

    /// sshd runs the gate for every session, also over a connection that stays open (ControlPersist), so each one looks again.
    @Test func aMacNoLongerInTheAppsBlockIsRefusedAtOnce() throws {
        let p = try Place(), alive = PeerScripts.command(PeerScripts.alive), yes = PeerGate.Decision.run(path: "/usr/bin/true", words: PeerScripts.alive)
        #expect(p.decide(alive) == yes)
        try p.writeKeys([Place.line(Self.stranger), Place.line(Self.peer)]); #expect(p.decide(alive) == yes)
        try p.writeKeys([Place.line(Self.stranger)]); #expect(p.decide(alive) == .refuse && p.decide(alive, as: Self.stranger) == yes)
        try p.writeKeys([]); #expect(p.decide(alive) == .refuse)
        // Only between the marks, only as LinkKit writes it, only with exactly one pair of marks.
        try p.writeKeys([Place.line(Self.peer)], marks: false); #expect(p.decide(alive) == .refuse)
        try p.writeKeys(["# " + Place.line(Self.peer)]); #expect(p.decide(alive) == .refuse)
        try p.writeKeys([Place.line(Self.peer).replacingOccurrences(of: "\",restrict", with: "\" ")]); #expect(p.decide(alive) == .refuse)
        try p.writeKeys([Place.line(Self.peer), LinkPaths.beginMark]); #expect(p.decide(alive) == .refuse)
        try p.writeKeys([Place.line(Self.peer), LinkPaths.endMark, LinkPaths.beginMark]); #expect(p.decide(alive) == .refuse)
        try p.writeKeys([Place.line(Self.peer)]); #expect(p.decide(alive) == yes)
        try FileManager.default.removeItem(at: p.keys); #expect(p.decide(alive) == .refuse)
    }

    /// `agentbar links --on MAC`: the helper sends it as one request to `agentbar … raw` there, which must take it, through a gate that lets the call by.
    @Test func linksAskedFromAnotherMacIsTakenThere() throws {
        let p = try Place(), q = Request(id: "r_7", verb: "links", args: [:], caller: Caller(agent: "codex", pid: 1, proof: "process"))
        let c = try Command.parse(["--json", "--peer", "air", "raw"]) { try Wire.encoder().encode(q) }
        #expect(c.request.verb == "links" && c.request.caller.viaPeer == "air")
        for w in [PeerScripts.call(me: "air"), PeerScripts.call(on: Self.here, me: "air")] { #expect(p.decide(PeerScripts.ascii(PeerScripts.command(w))) == .run(path: "/bin/sh", words: w)) }
    }

    // MARK: the program itself, as sshd starts it

    private final class Here {}
    private var agentbar: URL { Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appending(path: "agentbar") }
    /// The gate as sshd starts it. AGENTHELPER_SSH_DIR: the place's own authorized_keys, never the real ~/.ssh.
    private func gate(_ p: Place, _ line: String?, input: String = "", uuid: String = PeerGateTests.peer) throws -> (out: String, err: String, code: Int32) {
        let r = try gate(p, line, bytes: Array(input.utf8), uuid: uuid); return (String(decoding: r.out, as: UTF8.self), String(decoding: r.err, as: UTF8.self), r.code)
    }
    private func gate(_ p: Place, _ line: String?, bytes input: [UInt8], uuid: String = PeerGateTests.peer) throws -> (out: Data, err: Data, code: Int32) {
        let x = Process(), out = Pipe(), err = Pipe(), i = Pipe(); x.executableURL = agentbar; x.arguments = ["peer-gate", uuid]
        x.environment = p.env.merging(line.map { ["SSH_ORIGINAL_COMMAND": $0] } ?? [:]) { $1 }
        x.standardInput = i; x.standardOutput = out; x.standardError = err; try x.run()
        try? i.fileHandleForWriting.write(contentsOf: Data(input)); try? i.fileHandleForWriting.close()
        let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile(); x.waitUntilExit()
        return (o, e, x.terminationStatus)
    }

    @Test func theProgramRunsWhatIsAllowedAndRefusesTheRestWithOneLine() throws {
        let p = try Place(), mark = p.root.appending(path: "ran")
        try p.serve()
        #expect(try gate(p, PeerScripts.ascii(PeerScripts.command(PeerScripts.alive))) == ("", "", 0))
        #expect(try gate(p, PeerScripts.command(PeerScripts.echo), input: "hello é\n") == ("hello é\n", "", 0))
        #expect(try gate(p, PeerScripts.command(PeerScripts.count), input: "12345").out.trimmingCharacters(in: .whitespacesAndNewlines) == "5")
        let listed = try gate(p, PeerScripts.ascii(PeerScripts.command(PeerScripts.listing(p.far.path))))
        #expect(listed.code == 0 && listed.out.hasPrefix("ROOT\t\(p.real(p.far))\n") && listed.out.contains("./a b.jsonl") && listed.out.hasSuffix("END\n"), "\(listed)")
        for line in [nil, "", "sh", "bash -i", PeerScripts.command(PeerScripts.alive) + "; touch " + PeerScripts.word(mark.path), "touch " + PeerScripts.word(mark.path), PeerScripts.command(["/usr/bin/touch", mark.path])] {
            let r = try gate(p, line); #expect(r == ("", PeerGate.line + "\n", 126), "\(line ?? "login")")
        }
        #expect(try gate(p, PeerScripts.command(PeerScripts.alive), uuid: "not-an-id").code == 126)
        #expect(!FileManager.default.fileExists(atPath: mark.path))
        #expect(!PeerGate.line.contains("\n") && PeerGate.line.count < 120)
        // Once the Mac is taken out of the block, the very next command is refused, whatever it is.
        try p.writeKeys([Place.line(Self.stranger)])
        for w in [PeerScripts.alive, PeerScripts.echo, PeerScripts.listing(p.far.path)] { #expect(try gate(p, PeerScripts.command(w), input: "x") == ("", PeerGate.line + "\n", 126), "\(w.prefix(1))") }
    }

    /// The hash reads only the names the gate has checked: a name the helper never sends refuses it all; one through a link is left out.
    @Test func theHashProgramReadsOnlyCheckedNames() throws {
        let p = try Place(), far = p.real(p.far), line = PeerScripts.command(PeerScripts.hashing(far))
        try p.serve()
        func input(_ f: [(Int64, String)]) -> String { PeerScripts.hashInput(f.map { (size: $0.0, rel: $0.1) }) }
        let ok = try gate(p, line, input: input([(4, "a b.jsonl"), (9, "lnk/f.jsonl"), (9, "lx.jsonl"), (4, "sub/c.jsonl")]))
        let lines = ok.out.split(separator: "\n").map { $0.split(separator: "\t").last.map(String.init) ?? "" }
        #expect(ok.code == 0 && lines == ["a b.jsonl", "sub/c.jsonl"], "\(ok)")
        for bad: [(Int64, String)] in [[(9, "../outside/f.jsonl")], [(9, p.outside.path + "/f.jsonl")], [(4, "a b.jsonl"), (9, "settings.json")], [(9, "sub/../../outside/f.jsonl")]] {
            #expect(try gate(p, line, input: input(bad)) == ("", PeerGate.line + "\n", 126), "\(bad)")
        }
        #expect(try gate(p, line, input: "4\ta b.jsonl").code == 126)          // not as the helper writes it
    }

    /// The experiment for a fetch, by hand: a client that speaks rsync's start itself, so nothing on its side cleans the names. The far rsync
    /// lists each file it will send by name, so a name in its answer is one it would have sent.
    @Test func aHandMadeFetchGetsNothingTheHelperWouldNotSend() throws {
        let p = try Place(), root = p.real(p.far), line = fetch(root + "/").line
        try p.serve()
        func ask(_ names: [String]) throws -> (out: Data, err: String, code: Int32) {
            let r = try gate(p, line, bytes: PeerScripts.FetchStart.bytes(version: [29, 0, 0, 0], names: names)); return (r.out, String(decoding: r.err, as: UTF8.self), r.code)
        }
        func mentions(_ d: Data, _ s: String) -> Bool { d.range(of: Data(s.utf8)) != nil }
        // The way to tell: a name the helper does ask for is in rsync's answer.
        let good = try ask(["a b.jsonl"]); #expect(mentions(good.out, "a b.jsonl") && good.code != 126, "\(good.err)")
        // A file the helper never sends, outside by "..", by an absolute path: refused before rsync reads any name.
        for bad in ["settings.json", "../outside/f.jsonl", p.outside.path + "/f.jsonl", "sub/../settings.json", "./settings.json"] {
            let r = try ask(["a b.jsonl", bad]); #expect(r.code == 126 && r.err == PeerGate.line + "\n" && !mentions(r.out, "settings") && !mentions(r.out, "f.jsonl") && !mentions(r.out, "a b.jsonl"), "\(bad): \(r.code) \(r.err)")
        }
        // Through a link, or a whole folder: rsync never hears of them.
        for odd in ["lnk/f.jsonl", "lx.jsonl", "sub"] {
            let r = try ask([odd]); #expect(!mentions(r.out, "f.jsonl") && !mentions(r.out, "lx.jsonl") && !mentions(r.out, "d.jsonl") && !mentions(r.out, "c.jsonl"), "\(odd): \(r.code) \(r.err)")
        }
        // Filter rules the helper never sends, another start, a list that never ends.
        var rules = PeerScripts.FetchStart.bytes(version: [29, 0, 0, 0], names: ["a b.jsonl"]); rules.replaceSubrange(4..<8, with: [3, 0, 0, 0]); rules.insert(contentsOf: Array("+ *".utf8), at: 8)
        for raw in [rules, [1, 0, 0, 0, 0, 0, 0, 0, 0], Array(PeerScripts.FetchStart.bytes(version: [29, 0, 0, 0], names: ["a b.jsonl"]).dropLast())] {
            let r = try gate(p, line, bytes: raw); #expect(r.code == 126 && !mentions(r.out, "a b.jsonl"), "\(raw.prefix(12))")
        }
    }

    /// The real rsync of this Mac fetches through the gate, as sshd would start it: its command goes to SSH_ORIGINAL_COMMAND.
    @Test func aRealFetchGoesThroughTheGate() async throws {
        let p = try Place(), into = p.root.appending(path: "into"), ssh = p.root.appending(path: "fake-ssh"), list = p.root.appending(path: "list")
        try p.serve()
        try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
        try Data("#!/bin/sh\nshift\nSSH_ORIGINAL_COMMAND=\"$*\" exec \"$AGENTBAR\" peer-gate \"$PEER\"\n".utf8).write(to: ssh); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        try Data("./a b.jsonl\n".utf8).write(to: list)
        func fetch(_ folder: String, peer: String = PeerGateTests.peer) async -> ShellResult {
            await Shell.run("/usr/bin/rsync", ["-rt", "--timeout=60", "--files-from=\(list.path)", "-e", PeerScripts.word(ssh.path), "mini:" + PeerScripts.ascii(PeerScripts.word(folder + "/")), into.path + "/"],
                            env: p.env.merging(["AGENTBAR": agentbar.path, "PEER": peer]) { $1 }, timeout: 60)
        }
        let r = await fetch(p.real(p.far)); #expect(r.status == 0, "\(r.err)")
        #expect(try String(contentsOf: into.appending(path: "a b.jsonl"), encoding: .utf8) == "one\n")
        try FileManager.default.removeItem(at: into.appending(path: "a b.jsonl"))
        // Several at once, in folders, as a batch goes.
        try Data("./a b.jsonl\n./sub/c.jsonl\n".utf8).write(to: list)
        let two = await fetch(p.real(p.far)); #expect(two.status == 0, "\(two.err)")
        #expect(try String(contentsOf: into.appending(path: "sub/c.jsonl"), encoding: .utf8) == "two\n" && !FileManager.default.fileExists(atPath: into.appending(path: "sub/d.jsonl").path))
        try FileManager.default.removeItem(at: into); try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
        // The same real rsync asking for what the helper never would: a file of settings, a file through a linked folder, a link, a whole folder.
        for asked in ["./settings.json", "./lnk/f.jsonl", "./lx.jsonl", "./sub", "./a b.jsonl\n./settings.json"] {
            try Data((asked + "\n").utf8).write(to: list)
            let r = await fetch(p.real(p.far)); let got = FileManager.default.enumerator(atPath: into.path).map { $0.compactMap { $0 as? String } } ?? []
            #expect(!got.contains { $0.hasSuffix(".json") || $0.hasSuffix("f.jsonl") || $0.hasSuffix("lx.jsonl") || $0.hasSuffix("c.jsonl") || $0.hasSuffix("d.jsonl") }, "\(asked): \(got) \(r.err)")
        }
        try Data("./a b.jsonl\n".utf8).write(to: list)
        let no = await fetch(p.real(p.far), peer: Self.stranger); #expect(no.status != 0 && no.err.contains(PeerGate.line), "\(no.err)")
        let home = await fetch(p.home.path); #expect(home.status != 0 && !FileManager.default.fileExists(atPath: into.appending(path: "a b.jsonl").path))
    }

    /// The whole way, as two Macs that both said yes use it: the facts as SyncKit writes them (chats "ask", no folders) and the helper's
    /// live yes let a real fetch through. Without that yes, or with the helper down, the same fetch gets nothing.
    @Test func aFetchNeedsTheHelpersLiveYes() async throws {
        let p = try Place(), into = p.root.appending(path: "into"), ssh = p.root.appending(path: "fake-ssh"), list = p.root.appending(path: "list")
        try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
        try Data("#!/bin/sh\nshift\nSSH_ORIGINAL_COMMAND=\"$*\" exec \"$AGENTBAR\" peer-gate \"$PEER\"\n".utf8).write(to: ssh); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        try Data("./a b.jsonl\n".utf8).write(to: list)
        let o = try JSONSerialization.jsonObject(with: Data(contentsOf: p.facts)) as? [String: Any]
        #expect(o?["chats"] as? String == "ask" && (o?["stores"] as? [Any])?.isEmpty == true)
        func fetch() async -> ShellResult {
            await Shell.run("/usr/bin/rsync", ["-rt", "--timeout=60", "--files-from=\(list.path)", "-e", PeerScripts.word(ssh.path), "mini:" + PeerScripts.ascii(PeerScripts.word(p.real(p.far) + "/")), into.path + "/"],
                            env: p.env.merging(["AGENTBAR": agentbar.path, "PEER": Self.peer]) { $1 }, timeout: 60)
        }
        let got = into.appending(path: "a b.jsonl")
        // The helper down: nothing.
        let down = await fetch(); #expect(down.status != 0 && down.err.contains(PeerGate.line) && !FileManager.default.fileExists(atPath: got.path), "\(down.err)")
        try p.serve()
        let yes = await fetch(); #expect(yes.status == 0, "\(yes.err)")
        #expect(try String(contentsOf: got, encoding: .utf8) == "one\n")
        try FileManager.default.removeItem(at: got)
        p.live = false
        let no = await fetch(); #expect(no.status != 0 && no.err.contains(PeerGate.line) && !FileManager.default.fileExists(atPath: got.path), "\(no.err)")
        p.live = true; p.stopHelper()
        let gone = await fetch(); #expect(gone.status != 0 && !FileManager.default.fileExists(atPath: got.path), "\(gone.err)")
    }
}

/// One request and one answer per connection, as the helper's socket does. `stop` takes the socket away, as a helper that quit.
private final class FakeHelper: @unchecked Sendable {
    private let fd: Int32, path: String
    init(socket path: String, answer: @escaping @Sendable (Request) -> Answer) throws {
        self.path = path; unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0); self.fd = fd
        var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
        guard fd >= 0, path.utf8.count < 104 else { throw CocoaError(.fileWriteUnknown) }
        withUnsafeMutableBytes(of: &a.sun_path) { p in path.utf8CString.withUnsafeBytes { p.copyMemory(from: $0) } }
        let bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard bound == 0, listen(fd, 8) == 0 else { close(fd); throw CocoaError(.fileWriteUnknown) }
        Thread.detachNewThread {
            while true {
                let c = accept(fd, nil, nil); if c < 0 { if errno == EINTR { continue }; return }
                var got = Data(), buf = [UInt8](repeating: 0, count: 4096)
                while true { let n = read(c, &buf, buf.count); if n <= 0 { break }; got.append(buf, count: n); if buf[n - 1] == 10 { break } }
                if let r = try? Wire.decoder().decode(Request.self, from: got), var out = try? Wire.encoder().encode(answer(r)) {
                    out.append(10); _ = out.withUnsafeBytes { write(c, $0.baseAddress, $0.count) }
                }
                close(c)
            }
        }
    }
    func stop() { unlink(path); shutdown(fd, SHUT_RDWR); close(fd) }
}
