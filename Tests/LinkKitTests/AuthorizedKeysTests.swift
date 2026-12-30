import Testing
import Foundation
@testable import HelperCore
@testable import LinkKit

@Suite struct AuthorizedKeysTests {
    let owner = Data("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOwner owner@laptop\r\n# my note, with \u{00e9} and a tab\t\n\nfrom=\"10.0.0.1\" ssh-rsa AAAAB3Nza  spaced  \n".utf8)
    let lines = ["command=\"/x/agentbar peer-gate A\",restrict ssh-ed25519 AAAA mah:A"]

    func write(_ e: AuthorizedKeys.Edit) throws -> Data { guard case .write(let d) = e else { throw CocoaError(.fileWriteUnknown) }; return d }

    @Test func linesOutsideTheMarksAreKeptByteForByte() throws {
        let one = try write(AuthorizedKeys.edit(owner, lines: lines))
        #expect(one.prefix(owner.count) == owner)
        #expect(String(decoding: one.dropFirst(owner.count), as: UTF8.self) == LinkPaths.beginMark + "\n" + lines[0] + "\n" + LinkPaths.endMark + "\n")
        // Lines after the block too.
        let after = Data("ssh-ed25519 AAAAlater later@x".utf8)        // no newline at the end
        let both = one + after
        let two = try write(AuthorizedKeys.edit(both, lines: lines + ["command=\"/x/agentbar peer-gate B\",restrict ssh-ed25519 BBBB mah:B"]))
        #expect(two.prefix(owner.count) == owner && two.suffix(after.count) == after)
        #expect(AuthorizedKeys.edit(two, lines: lines + ["command=\"/x/agentbar peer-gate B\",restrict ssh-ed25519 BBBB mah:B"]) == .same)
        // An empty list takes the block away, marks and all, and leaves exactly what was there.
        #expect(try write(AuthorizedKeys.edit(two, lines: [])) == owner + after)
        #expect(try write(AuthorizedKeys.edit(one, lines: [])) == owner)
        #expect(AuthorizedKeys.edit(owner, lines: []) == .same)
    }

    @Test func aFileWithoutAFinalNewlineGetsOneBeforeTheBlock() throws {
        let d = Data("ssh-ed25519 AAAAx x@y".utf8)
        let one = try write(AuthorizedKeys.edit(d, lines: lines))
        #expect(one.prefix(d.count) == d && one[d.count] == 10)
        #expect(AuthorizedKeys.edit(nil, lines: []) == .same)
        #expect(try write(AuthorizedKeys.edit(nil, lines: lines)).first == UInt8(ascii: "#"))
    }

    static let broken: [String] = {
        let b = LinkPaths.beginMark + "\n", e = LinkPaths.endMark + "\n"
        return [b + "line\n", "line\n" + e, e + b, b + b + e, b + e + e]
    }()
    @Test(arguments: broken)
    func malformedMarksStopTheEdit(_ text: String) {
        #expect(AuthorizedKeys.edit(Data(text.utf8), lines: lines) == .malformed)
        #expect(AuthorizedKeys.edit(Data(text.utf8), lines: []) == .malformed)
    }

    @Test func theLineRunsTheGateWithRestrict() throws {
        let k = try #require(LinkCheck.mahKey("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAID1B505pEv8F1sjDhkQXJPa5h5PqThgrBeTfl/8BwvX/ mah:ABC"))
        #expect(AuthorizedKeys.line(agentbar: "/Users/me/.local/bin/agentbar", uuid: "U", key: k) == "command=\"/Users/me/.local/bin/agentbar peer-gate U\",restrict " + k.line)
        #expect(AuthorizedKeys.line(agentbar: World.gate, uuid: "U", key: k) == "command=\"'\(World.gate)' peer-gate U\",restrict " + k.line)
    }

    @Test func keysAndHostsInCardsAreCheckedStrictly() {
        let good = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAID1B505pEv8F1sjDhkQXJPa5h5PqThgrBeTfl/8BwvX/"
        #expect(LinkCheck.mahKey(good + " mah:X")?.comment == "mah:X")
        #expect(LinkCheck.mahKey(good + " evil\"comment")?.comment == nil)
        #expect(LinkCheck.mahKey(good + "\nssh-ed25519 AAAA other") == nil)
        #expect(LinkCheck.mahKey("ssh-rsa " + good.dropFirst(12)) == nil)             // the blob names another type
        #expect(LinkCheck.mahKey("ssh-ed25519 not-base64!!!!!!!!!!!!!!!!!") == nil)
        #expect(LinkCheck.isHost("mini.local") && LinkCheck.isHost("192.168.1.2"))
        #expect(!LinkCheck.isHost("*") && !LinkCheck.isHost("a,b") && !LinkCheck.isHost("-oProxyCommand") && !LinkCheck.isHost("a b"))
        #expect(LinkCheck.isGatePath(World.gate) && !LinkCheck.isGatePath("/x/agent\"bar") && !LinkCheck.isGatePath("/x/a'b") && !LinkCheck.isGatePath("agentbar"))
    }
}

@Suite struct AuthorizedKeysFileTests {
    @Test func aMissingFileIsMade0600InA0700Folder() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        #expect(!FileManager.default.fileExists(atPath: a.authorizedKeys.deletingLastPathComponent().path))
        _ = await w.rounds([a, b])
        #expect(LinkFile.mode(a.authorizedKeys) == 0o600 && LinkFile.mode(a.authorizedKeys.deletingLastPathComponent()) == 0o700)
        #expect(a.lets(in: b))
        // Nothing to set aside: there was no file.
        #expect(!FileManager.default.fileExists(atPath: a.setup.folder.appending(path: "authorized_keys.before-mah").path))
    }

    @Test func theOriginalIsSetAsideOnceAndOutsideLinesStay() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        let original = Data("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOwner owner@laptop\n# keep me\n".utf8)
        try FileManager.default.createDirectory(at: a.authorizedKeys.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try original.write(to: a.authorizedKeys); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: a.authorizedKeys.path)
        _ = await w.rounds([a, b])
        let aside = a.setup.folder.appending(path: "authorized_keys.before-mah")
        #expect(try Data(contentsOf: aside) == original)
        #expect(LinkFile.mode(aside) == 0o600)
        #expect(try Data(contentsOf: a.authorizedKeys).prefix(original.count) == original)
        // Another Mac joins: the file changes again, the copy does not.
        let c = try await w.mac("Studio")
        _ = await w.rounds([c, a])
        #expect(a.lets(in: c))
        #expect(try Data(contentsOf: aside) == original)
        // Turning off leaves exactly the owner's lines.
        try await a.engine.setOn(false)
        #expect(try Data(contentsOf: a.authorizedKeys) == original)
        #expect(LinkFile.mode(a.authorizedKeys) == 0o600)
    }

    @Test func malformedMarksChangeNothingAndAreReportedOnce() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        let broken = Data(("ssh-ed25519 AAAAowner o@x\n" + LinkPaths.beginMark + "\nsomething\n").utf8)
        try FileManager.default.createDirectory(at: a.authorizedKeys.deletingLastPathComponent(), withIntermediateDirectories: true)
        try broken.write(to: a.authorizedKeys)
        _ = await b.engine.round(listed: [])
        let ev = await a.engine.round(listed: [])
        #expect(ev.filter { $0.title == "link.authorized_keys_marks" }.count == 1)
        #expect(try Data(contentsOf: a.authorizedKeys) == broken)
        #expect(await a.engine.problems().contains("link.authorized_keys_marks"))
        #expect(await a.engine.status().problems.contains("link.authorized_keys_marks"))
        #expect(ev.contains { $0.kind == .authorizedKeysMarks })
        #expect(await a.engine.round(listed: []).filter { $0.title == "link.authorized_keys_marks" }.isEmpty)
        await #expect(throws: Failure.self) { try await a.engine.remove(b.uuid) }
        #expect(try Data(contentsOf: a.authorizedKeys) == broken)
        #expect(!FileManager.default.fileExists(atPath: a.setup.folder.appending(path: "authorized_keys.before-mah").path))
    }

    @Test func withoutTheGateNoLineIsKept() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        _ = await w.rounds([a, b])
        #expect(a.lets(in: b))
        var s = a.setup; s.agentbar = "agentbar"                 // not a full path, so never used
        let a2 = LinkEngine(HelperContext(config: try ConfigStore(url: a.home.appending(path: "config.json")), db: a.db), setup: s)
        _ = await a2.round(listed: [])
        #expect(!a.lets(in: b) && !a.keys().contains(LinkPaths.beginMark))
        #expect(await a2.problems().contains("link.agentbar_missing"))
    }

    @Test func aSymlinkedFileIsNotReplaced() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        let real = w.root.appending(path: "elsewhere"); try Data("x\n".utf8).write(to: real)
        try FileManager.default.createDirectory(at: a.authorizedKeys.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: a.authorizedKeys, withDestinationURL: real)
        _ = await w.rounds([a, b])
        #expect(LinkFile.isSymlink(a.authorizedKeys))
        #expect(try Data(contentsOf: real) == Data("x\n".utf8))
        #expect(await a.engine.problems().contains("link.authorized_keys_link"))
    }
}
