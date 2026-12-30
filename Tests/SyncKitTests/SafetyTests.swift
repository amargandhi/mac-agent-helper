import Foundation
import Testing
import HelperCore
@testable import SyncKit

private let env = ProcessInfo.processInfo.environment
/// AGENTHELPER_TEST_DRIVES: folders on real drives, split by ":". AGENTHELPER_TEST_HOST: an ssh name to try the real ssh and rsync on.
private let drives = [FileManager.default.temporaryDirectory] + (env["AGENTHELPER_TEST_DRIVES"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)) }

@Suite struct SafetyTests {
    @Test(arguments: drives) func growsAndKeepsBothOnThisKindOfDrive(_ drive: URL) async throws {
        let b = try await Bench(); defer { b.done() }
        let there = drive.appending(path: ".agenthelper-test-" + UUID().uuidString); defer { try? FileManager.default.removeItem(at: there) }
        try FileManager.default.createDirectory(at: there, withIntermediateDirectories: false)
        try await b.context.config.update { $0.roots[0].path = there.path; $0.roots[0].kind = .local }
        let chat = b.chat("p/a.jsonl", on: b.home), kept = there.appending(path: "chats/pro/claude-projects/p/a.jsonl")
        try b.write("1\n", chat); let one = try await b.engine.sync(force: false) { _ in }; #expect(b.read(kept) == "1\n", "\(one)")
        try b.write("1\n2\n", chat); _ = try await b.engine.sync(force: true) { _ in }; #expect(b.read(kept) == "1\n2\n")
        try b.write("other, longer\n", chat); let s = try await b.engine.sync(force: true) { _ in }
        #expect(b.read(kept) == "other, longer\n" && s.perPeer.first { $0.id == "pro" }?.conflicts == 1)
        let names = try FileManager.default.contentsOfDirectory(atPath: kept.deletingLastPathComponent().path).filter { !$0.hasPrefix("._") }
        #expect(names.count == 2 && names.allSatisfy { !$0.hasSuffix(".part") })
        #expect(b.read(kept.deletingLastPathComponent().appending(path: names.first { $0.contains(".conflict-") } ?? "none")) == "1\n2\n")
    }

    @Test func aKilledRunLeavesNothingBehindForLong() async throws {
        let b = try await Bench(); defer { b.done() }
        try b.write("a\n", b.chat("a.jsonl", on: b.home)); _ = try await b.engine.sync(force: false) { _ in }
        let me = try Library.writer(b.base), id = try #require(b.read(b.drive.appending(path: "chats/.library-id"))), name = "\(me)-\(UUID().uuidString.lowercased())", like = "\(me)-ABCDEFGH"
        let mine = b.drive.appending(path: "chats/.incoming/\(name)/0/x"), other = b.drive.appending(path: "chats/.incoming/\(like)/0/x")
        // Only what this Mac noted down as its own goes. One that merely has such a name stays.
        try b.write("x", mine); try b.write("x", other); try b.write("\(id)\t\(name)\n", b.base.appending(path: "sync-stages")); _ = try await b.engine.sync(force: false) { _ in }
        #expect(b.read(mine) == nil && b.read(other) == "x" && b.read(b.base.appending(path: "sync-stages")) == "")
    }

    @Test func aDriveThatIsNoLongerThereIsNotWrittenTo() async throws {
        let b = try await Bench(); defer { b.done() }
        let lib = Library(id: "x", folder: b.drive.appending(path: "chats"), root: b.drive, floor: 0, onInternalDisk: false, device: 12345)
        try FileManager.default.createDirectory(at: lib.folder, withIntermediateDirectories: false); try await SyncLedger.prepare(b.context.db); try b.write("a\n", b.chat("a.jsonl", on: b.home))
        let t = await Copier(library: lib, ledger: .init(db: b.context.db, library: "x"), mac: "pro", folder: "pro", force: false).copyOwn(ChatStore.usual[0], home: b.home.path) { _ in }
        let there = try FileManager.default.contentsOfDirectory(atPath: lib.folder.path)
        #expect(t.files == 0 && t.problems.first?.contains("disconnected") == true && there.isEmpty, "\(t)")
    }

    /// It uses the same place, so it copies its own chats. This Mac never does it for that one, and says so when it has not been done.
    @Test func chatsInASharedPlaceAreNeverCopiedTwice() async throws {
        let b = try await Bench(); defer { b.done() }; _ = try await b.engine.sync(force: false) { _ in }
        let id = try #require(b.read(b.drive.appending(path: "chats/.library-id"))); try b.write("far\n", b.chat("a.jsonl", on: b.peerHome))
        try b.installAgentbar(.init(req: "r", data: Wire.value(MacSnapshot(id: "mini", title: "far"))))
        for (copied, fine) in [(Date(), true), (Date().addingTimeInterval(-2 * 86400), false), (nil, false)] as [(Date?, Bool)] {
            try b.share(library: id, copied: copied); let s = try await b.engine.sync(force: false) { _ in }
            #expect((s.perPeer.first { $0.id == "mini" }?.error == nil) == fine && b.read(b.copy("a.jsonl", of: "mini")) == nil, "\(s)")
        }
    }

    /// An agent keeps adding to a chat while it is copied. The library always holds a true start of it, and no conflict appears.
    @Test func aChatBeingWrittenIsNeverTorn() async throws {
        let b = try await Bench(); defer { b.done() }
        for (h, m) in [(b.home, "pro"), (b.peerHome, "mini")] {
            let chat = b.chat("a.jsonl", on: h); try b.write(String(repeating: "0123456789\n", count: 1_000_000), chat)
            let w = Task.detached { let f = try FileHandle(forWritingTo: chat); defer { try? f.close() }; try f.seekToEnd(); while !Task.isCancelled { try f.write(contentsOf: Data("0123456789\n".utf8)); usleep(500) } }
            for _ in 0..<4 { let s = try await b.engine.sync(force: true) { _ in }; #expect(s.perPeer.first { $0.id == m }?.conflicts == 0, "\(s)") }
            w.cancel(); _ = try? await w.value
            let kept = try Data(contentsOf: b.copy("a.jsonl", of: m)); #expect(try Data(contentsOf: chat).starts(with: kept) && kept.count >= 11_000_000)
        }
    }

    /// Macs are updated one at a time, so a Mac still holding the earlier app name has to answer too.
    @Test func findsAgentbarUnderEitherAppName() async throws {
        let b = try await Bench(); defer { b.done() }
        func mac(_ name: String, _ files: [String]) throws {
            let home = b.root.appending(path: name); try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true); b.link.add(name, home)
            for f in files { let u = home.appending(path: f); try b.write("#!/bin/sh\necho \"\(f)|$*\"\n", u); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path) }
        }
        let new = "Applications/Mac Agent Helper.app/Contents/MacOS/agentbar", old = "Applications/Agent Helper.app/Contents/MacOS/agentbar", command = ".local/bin/agentbar"
        try mac("new", [new]); try mac("old", [old]); try mac("both", [old, new]); try mac("linked", [old, new, command]); try mac("none", [])
        // And the command has two names. A Mac from before has only `agentbar`; where both are, the present one is asked for.
        let named = "Applications/Mac Agent Helper.app/Contents/MacOS/MacAgentHelper", link = ".local/bin/MacAgentHelper"
        try mac("updated", [old, new, named, command, link]); try mac("without links", [new, named]); try mac("only the name", [link])
        for (host, file) in [("new", new), ("old", old), ("both", new), ("linked", command), ("updated", link), ("without links", named), ("only the name", link)] {
            let r = await b.link.run(host, ["/bin/sh", "-c", SyncEngine.agentbarScript, "MacAgentHelper", "--peer", "it's me", "raw"], input: nil, timeout: 10)
            #expect(r.ok && r.out == "\(file)|--peer it's me raw\n", "\(host): \(r)")
        }
        #expect(await b.link.run("none", ["/bin/sh", "-c", SyncEngine.agentbarScript, "MacAgentHelper", "raw"], input: nil, timeout: 10).status == 97)
    }

    @Test(.enabled(if: env["AGENTHELPER_TEST_HOST"] != nil)) func realSSHAndRsync() async throws {
        let host = env["AGENTHELPER_TEST_HOST"]!
        // Both folders are made fresh by this run, so taking them away can never touch anyone's files. Short, with a space, so the shared connection is used too.
        var name = Array("/tmp/ah ssh.XXXXXXXX".utf8CString); let ours = mkdtemp(&name) != nil; try #require(ours)
        let base = URL(fileURLWithPath: String(cString: name)); defer { try? FileManager.default.removeItem(at: base) }
        let here = base.appending(path: "Application Support"); try FileManager.default.createDirectory(at: here.appending(path: "in"), withIntermediateDirectories: true)
        let link = SSHTransport(base: base), opened = await link.open(host, timeout: 20); try #require(opened.ok)
        let far = "/tmp/agent helper's $(id) \(UUID().uuidString.prefix(6))"
        let made = await link.run(host, ["/bin/sh", "-c", "mkdir \"$1\" && mkdir \"$1/p q\" && printf 'one\\n' > \"$1/p q/it's \\$HOME.jsonl\" && printf 'two\\n' > \"$1/b.jsonl\"", "sh", far], input: nil, timeout: 20); try #require(made.ok, "\(made)")
        let listed = await link.run(host, ["/bin/sh", "-c", Copier.listScript, "sh", far], input: nil, timeout: 20); #expect(listed.out.hasSuffix("END\n") && listed.out.contains("p q/it's $HOME.jsonl"), "\(listed)")
        let r = await link.fetch(host, folder: far, files: ["p q/it's $HOME.jsonl", "b.jsonl"], into: here.appending(path: "in"), timeout: 60)
        #expect(r.ok, "\(r)"); #expect((try? String(contentsOf: here.appending(path: "in/p q/it's $HOME.jsonl"), encoding: .utf8)) == "one\n")
        // Again over a connection of our own, whose socket path has a space in it.
        let own = SSHTransport(base: base), again = here.appending(path: "again"); try FileManager.default.createDirectory(at: again, withIntermediateDirectories: true)
        let o = await own.fetch(host, folder: far, files: ["b.jsonl"], into: again, timeout: 60)
        #expect(o.ok && (try? String(contentsOf: again.appending(path: "b.jsonl"), encoding: .utf8)) == "two\n", "\(o)")
        #expect(FileManager.default.fileExists(atPath: base.path + "/c-" + Text.shortHash(host)))
        let h = await link.run(host, ["/bin/sh", "-c", Copier.hashScript, "sh", far], input: "4\tp q/it's $HOME.jsonl\n", timeout: 20)
        #expect(h.out == (try FileCopy.hash(here.appending(path: "in/p q/it's $HOME.jsonl"), 4)) + "\tp q/it's $HOME.jsonl\n")
        let bar = await link.run(host, ["/bin/sh", "-c", "mkdir -p \"$1/Mac Agent Helper.app\" && printf '#!/bin/sh\\necho \"$2\"' > \"$1/Mac Agent Helper.app/x\" && chmod +x \"$1/Mac Agent Helper.app/x\" && \"$1/Mac Agent Helper.app/x\" a \"b c\"", "sh", far], input: nil, timeout: 20)
        #expect(bar.out == "b c\n", "\(bar)")
        // Accents: a folder with é, once as one letter and once as e and an accent, and a store path with one in it. Process splits é, so the bytes that arrive are checked.
        let whole = "caf\u{e9}/un \u{e9}t\u{e9}.jsonl", split = "nai\u{308}ve/e\u{301}.jsonl", place = far + "/pr\u{e9}s", accents = here.appending(path: "accents")
        let put = await link.run(host, ["/bin/sh", "-c", #"mkdir -p "$1/${2%/*}" "$1/${3%/*}" && printf 'un\n' > "$1/$2" && printf 'deux\n' > "$1/$3" && printf '%s' "$1" | od -An -tx1"#, "sh", place, whole, split], input: nil, timeout: 20)
        #expect(put.ok && put.out.split(whereSeparator: \.isWhitespace).joined() == place.utf8.map { String(format: "%02x", $0) }.joined(), "\(put)")
        let names = await link.run(host, ["/bin/sh", "-c", Copier.listScript, "sh", place], input: nil, timeout: 20), found = Copier.lines(names.out).filter { $0.first?.isNumber == true }.map { String(Copier.fields($0, 5)[4].dropFirst(2)) }
        #expect(Set(found.map { Data($0.utf8) }) == [Data(whole.utf8), Data(split.utf8)], "\(names)")
        try FileManager.default.createDirectory(at: accents, withIntermediateDirectories: true); let came = await link.fetch(host, folder: place, files: found, into: accents, timeout: 60); #expect(came.ok, "\(came)")
        for (f, text) in [(whole, "un\n"), (split, "deux\n")] {
            #expect((try? String(contentsOf: accents.appending(path: f), encoding: .utf8)) == text)
            let sum = await link.run(host, ["/bin/sh", "-c", Copier.hashScript, "sh", place], input: "\(text.utf8.count)\t\(f)\n", timeout: 20); #expect(Data(sum.out.utf8) == Data((digestOf(text) + "\t" + f + "\n").utf8), "\(sum)")
        }
        _ = await link.run(host, ["/bin/rm", "-r", far], input: nil, timeout: 20)
        _ = await Shell.run("/usr/bin/ssh", ["-O", "exit", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ControlPath=\"\(base.path)/c-\(Text.shortHash(host))\"", host], timeout: 5)
    }
}
