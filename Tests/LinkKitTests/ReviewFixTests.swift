import Testing
import Foundation
import Darwin
@testable import HelperCore
@testable import LinkKit

// Tests for the review of 30 December 2026: who may decide, replays, contested addresses, failures that must be said, and the owner's files.

extension World {
    /// Writes `m`'s card again as `m` would sign it, dated now, changed by `change`. For what other Macs do with what a card says.
    func forge(_ m: Mac, _ change: (inout LinkCard) -> Void) async throws {
        var c = try Wire.decoder().decode(LinkCard.self, from: Data(contentsOf: m.card))
        c.at = Date(timeIntervalSince1970: floor(clock.now.timeIntervalSince1970)); change(&c); c.sig = nil
        let bytes = try LinkCard.signed(c)
        guard let sig = await LinkSigner(folder: m.setup.folder).sign(bytes) else { throw CocoaError(.fileWriteUnknown) }
        c.sig = sig
        try Wire.encoder(pretty: true).encode(c).write(to: m.card)
    }
}

extension Mac {
    var aside: URL { setup.folder.appending(path: "authorized_keys.before-mah") }
    func knownHosts() -> String { (try? String(contentsOf: setup.folder.appending(path: "known_hosts"), encoding: .utf8)) ?? "" }
    func writeOwnerKeys(_ d: Data) throws {
        try FileManager.default.createDirectory(at: authorizedKeys.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try d.write(to: authorizedKeys); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: authorizedKeys.path)
    }
}

/// True the first time only.
final class Once: @unchecked Sendable {
    private let lock = NSLock(); private var done = false
    func first() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

let ownerKeys = Data("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOwner owner@laptop\n# keep me\n".utf8)

// 1
@Suite struct AuthorityTests {
    @Test func aRemovedMacHasNoSayAboutTheOthers() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air"), c = try await w.mac("Studio")
        _ = await w.rounds([a, b, c])
        try await a.engine.remove(b.uuid)
        _ = await w.rounds([a, c])                              // not b: it would write its own card again
        w.clock.advance(10)
        // b, removed, signs a card that removes c and the Mac that removed it.
        try await w.forge(b) { $0.decisions[c.uuid] = .init(.removed, at: w.clock.now); $0.decisions[a.uuid] = .init(.removed, at: w.clock.now) }
        _ = await w.rounds([a, c])
        #expect(a.lets(in: c) && c.lets(in: a))
        #expect(await a.state(of: c) == .joining)
        #expect(await c.state(of: a) == .joining)
        #expect(await c.state(of: b) == .removed && !c.lets(in: b) && !a.lets(in: b))
    }

    @Test func aReceivedCardThatAddsItsOwnMacBackIsIgnored() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air"), c = try await w.mac("Studio")
        _ = await w.rounds([a, b, c])
        try await a.engine.remove(b.uuid)
        _ = await w.rounds([a, c])
        w.clock.advance(10)
        try await w.forge(b) { $0.decisions[b.uuid] = .init(.added, at: w.clock.now) }        // signed by b, about b, newer than the removal
        _ = await w.rounds([a, c])
        #expect(await c.state(of: b) == .removed)
        #expect(await a.state(of: b) == .removed)
        #expect(!c.lets(in: b) && !a.lets(in: b))
    }

    @Test func decisionsDatedFarAheadDoNotCount() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air"), c = try await w.mac("Studio")
        _ = await w.rounds([a, b, c])
        w.clock.advance(5)
        try await w.forge(c) { $0.decisions[b.uuid] = .init(.removed, at: w.clock.now + 3600) }
        _ = await a.engine.round(listed: [])
        #expect(a.lets(in: b))
        #expect(await a.state(of: b) == .joining)
        w.clock.advance(5)
        try await w.forge(c) { $0.decisions[b.uuid] = .init(.removed, at: w.clock.now + 300) }   // within 10 minutes: counts
        _ = await a.engine.round(listed: [])
        #expect(!a.lets(in: b))
        #expect(await a.state(of: b) == .removed)
    }

    @Test func resolveRules() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        typealias S = [(signer: String, decisions: [String: LinkDecision])]
        // A removes B first; B's later word about A and C has no weight.
        var r = LinkDecisions.resolve([(signer: "A", decisions: ["B": .init(.removed, at: t)]), (signer: "B", decisions: ["A": .init(.removed, at: t + 5), "C": .init(.removed, at: t + 5)])] as S, now: t + 10)
        #expect(r["B"]?.kind == .removed && r["A"] == nil && r["C"] == nil)
        // B removed C before A removed B: B now has no say, so C is not removed.
        r = LinkDecisions.resolve([(signer: "B", decisions: ["C": .init(.removed, at: t)]), (signer: "A", decisions: ["B": .init(.removed, at: t + 5)])] as S, now: t + 10)
        #expect(r["B"]?.kind == .removed && r["C"] == nil)
        // B added back by C: its word counts again.
        r = LinkDecisions.resolve([(signer: "A", decisions: ["B": .init(.removed, at: t)]), (signer: "C", decisions: ["B": .init(.added, at: t + 2)]), (signer: "B", decisions: ["D": .init(.removed, at: t + 3)])] as S, now: t + 10)
        #expect(r["B"]?.kind == .added && r["D"]?.kind == .removed)
        // Ahead of the clock, and about itself.
        #expect(LinkDecisions.resolve([(signer: "A", decisions: ["B": .init(.removed, at: t + 601)])] as S, now: t)["B"] == nil)
        #expect(LinkDecisions.resolve([(signer: "A", decisions: ["B": .init(.removed, at: t + 599)])] as S, now: t)["B"]?.kind == .removed)
        #expect(LinkDecisions.resolve([(signer: "B", decisions: ["B": .init(.added, at: t)])] as S, now: t)["B"] == nil)
    }
}

// 2
@Suite struct ReplayTests {
    @Test func anOldCardPlayedAgainChangesNothing() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        _ = await w.rounds([a, b])
        let oldCard = try Data(contentsOf: b.card)
        w.clock.advance(10)
        let b2 = try await w.mac("MacBook Air", uuid: b.uuid, folder: "MacBook Air again", extra: ["air.new.example"])
        _ = await b2.engine.round(listed: [])
        _ = await a.engine.round(listed: [])
        #expect(await a.state(of: b) == .keyChanged)
        // The first key's old card, put back in the folder.
        try oldCard.write(to: b.card)
        _ = await a.engine.round(listed: [])
        #expect(await a.state(of: b) == .keyChanged)
        #expect(!a.lets(in: b))
        // The person says yes to the new key. The old card is still in the folder and must not bring the old key back as a change.
        try await a.engine.readd(b.uuid)
        #expect(a.lets(in: b))
        #expect(await a.state(of: b) == .joining)
        #expect(await a.engine.round(listed: []).filter { $0.kind == .keyChanged }.isEmpty)
        #expect(await a.state(of: b) == .joining)
        #expect(a.knownHosts().contains("air.new.example"))
        #expect(await a.engine.status().macs.first { $0.id == b.uuid }?.hosts.contains("air.new.example") == true)
    }
}

// 3
@Suite struct ContestedAddressTests {
    @Test func oneCardCannotClaimAnotherMacsAddress() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air"), c = try await w.mac("Studio")
        _ = await w.rounds([a, b, c])
        #expect(c.knownHosts().contains("mac-mini.local"))
        w.clock.advance(5)
        try await w.forge(b) { $0.hosts.append("Mac-Mini.local") }          // a's address, in other letters
        _ = await c.engine.round(listed: [])
        #expect(!c.knownHosts().lowercased().contains("mac-mini.local"))
        #expect(c.knownHosts().contains("macbook-air.local"))
        #expect(await c.engine.problems().contains("link.address_contested"))
        #expect(await c.engine.status().macs.allSatisfy { !$0.hosts.map { $0.lowercased() }.contains("mac-mini.local") })
        // b's card says only its own again: the address is a's alone.
        w.clock.advance(5)
        try await w.forge(b) { $0.hosts.removeAll { $0 == "Mac-Mini.local" } }
        _ = await c.engine.round(listed: [])
        #expect(c.knownHosts().contains("mac-mini.local"))
        #expect(!(await c.engine.problems().contains("link.address_contested")))
    }
}

// 4
@Suite struct DecisionFailureTests {
    @Test func removeThrowsWhenTheKeysFileCannotBeWritten() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air"), c = try await w.mac("Studio")
        _ = await w.rounds([a, b, c])
        let dir = a.authorizedKeys.deletingLastPathComponent()
        chmod(dir.path, 0o500); defer { chmod(dir.path, 0o700) }
        let e = await #expect(throws: Failure.self) { try await a.engine.remove(b.uuid) }
        #expect(e?.said?.code == "link.authorized_keys_write")
        #expect(a.lets(in: b))                                  // still there, and said
        #expect(await a.engine.status().problems.contains("link.authorized_keys_write"))
    }

    @Test func removeThrowsWhenTheKeysFileCannotBeRead() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air"), c = try await w.mac("Studio")
        _ = await w.rounds([a, b, c])
        chmod(a.authorizedKeys.path, 0o000); defer { chmod(a.authorizedKeys.path, 0o600) }
        let e = await #expect(throws: Failure.self) { try await a.engine.remove(b.uuid) }
        #expect(e?.said?.code == "link.authorized_keys_unreadable")
    }

    @Test func removeThrowsWhenTheKeysFileIsALink() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air"), c = try await w.mac("Studio")
        _ = await w.rounds([a, b, c])
        let real = w.root.appending(path: "elsewhere"); try Data(contentsOf: a.authorizedKeys).write(to: real)
        try FileManager.default.removeItem(at: a.authorizedKeys)
        try FileManager.default.createSymbolicLink(at: a.authorizedKeys, withDestinationURL: real)
        let before = try Data(contentsOf: real)
        let e = await #expect(throws: Failure.self) { try await a.engine.remove(b.uuid) }
        #expect(e?.said?.code == "link.authorized_keys_link")
        #expect(try Data(contentsOf: real) == before && LinkFile.isSymlink(a.authorizedKeys))
    }

    @Test func removeThrowsWhenTheCardCannotBeWritten() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        _ = await w.rounds([a, b])
        chmod(w.cards.path, 0o555); defer { chmod(w.cards.path, 0o755) }
        let e = await #expect(throws: Failure.self) { try await a.engine.remove(b.uuid) }
        #expect(e?.said?.code == "link.card_write")
        #expect(e?.message.contains("other Macs were not told") == true)
        #expect(!a.lets(in: b))                                 // this Mac no longer lets it in
        #expect(await a.engine.problems().contains("link.card_write"))
    }
}

// 5
@Suite struct ConcurrentEditTests {
    let added = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAdded added@meanwhile\n"

    @Test func anEditMadeWhileTheFileIsWrittenIsKept() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        try a.writeOwnerKeys(ownerKeys)
        let path = a.authorizedKeys.path, once = Once(), line = added
        await LinkFile.$beforeRename.withValue({ u in
            guard u.path == path, once.first(), let h = FileHandle(forWritingAtPath: path) else { return }
            h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile()
        }) { _ = await w.rounds([a, b]) }
        let t = a.keys()
        #expect(t.hasPrefix(String(decoding: ownerKeys, as: UTF8.self) + line))
        #expect(a.lets(in: b))
    }

    @Test func anEditEveryTimeWaitsAndRemoveSaysSo() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        try a.writeOwnerKeys(ownerKeys)
        _ = await w.rounds([a, b])
        let path = a.authorizedKeys.path, line = added
        await LinkFile.$beforeRename.withValue({ u in
            guard u.path == path, let h = FileHandle(forWritingAtPath: path) else { return }
            h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile()
        }) {
            let e = await #expect(throws: Failure.self) { try await a.engine.remove(b.uuid) }
            #expect(e?.said?.code == "link.authorized_keys_changed")
        }
        #expect(a.keys().components(separatedBy: line).count == 3)      // both edits are there
        #expect(a.lets(in: b))
        #expect(await a.engine.problems().contains("link.authorized_keys_changed"))
        _ = await a.engine.round(listed: [])                    // nobody in the way now
        #expect(!a.lets(in: b) && a.keys().contains(line))
    }

    @Test func aLinkPutInPlaceAtTheLastMomentIsRefused() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        try a.writeOwnerKeys(ownerKeys)
        let real = w.root.appending(path: "elsewhere"); try Data("x\n".utf8).write(to: real)
        let path = a.authorizedKeys.path, target = real.path
        await LinkFile.$beforeRename.withValue({ u in
            guard u.path == path, !LinkFile.isSymlink(u) else { return }
            unlink(path); symlink(target, path)
        }) { _ = await w.rounds([a, b]) }
        #expect(try Data(contentsOf: real) == Data("x\n".utf8))
        #expect(await a.engine.problems().contains("link.authorized_keys_link"))
    }
}

// 6
@Suite struct AsideTests {
    @Test func aPartialCopyAlreadyThereIsNotCountedAndNotOverwritten() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        try a.writeOwnerKeys(ownerKeys)
        try FileManager.default.createDirectory(at: a.setup.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data("ssh-ed25519 AAAAC3Nza".utf8).write(to: a.aside)      // cut short
        _ = await w.rounds([a, b])
        #expect(try Data(contentsOf: a.aside) == Data("ssh-ed25519 AAAAC3Nza".utf8))
        let copies = try FileManager.default.contentsOfDirectory(atPath: a.setup.folder.path).filter { $0.hasPrefix("authorized_keys.before-mah-") }
        #expect(copies.count == 1)
        if let n = copies.first { #expect(try Data(contentsOf: a.setup.folder.appending(path: n)) == ownerKeys) }
        #expect(a.lets(in: b))
    }

    @Test func aGoodCopyAlreadyThereCounts() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        try a.writeOwnerKeys(ownerKeys + Data("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILater later@x\n".utf8))
        try FileManager.default.createDirectory(at: a.setup.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try ownerKeys.write(to: a.aside)
        _ = await w.rounds([a, b])
        #expect(try Data(contentsOf: a.aside) == ownerKeys)
        #expect(try FileManager.default.contentsOfDirectory(atPath: a.setup.folder.path).filter { $0.hasPrefix("authorized_keys.before-mah-") }.isEmpty)
        #expect(a.lets(in: b))
    }

    @Test func aCopyThatDoesNotReadBackLeavesNothingAndChangesNothing() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        try a.writeOwnerKeys(ownerKeys)
        _ = await b.engine.round(listed: [])
        _ = await a.engine.round(listed: [])                   // b waits: nothing to change yet, so nothing set aside
        try await a.engine.setOn(false)
        try? await a.engine.readd(b.uuid)                       // approved while off: kept, and no card to write it into
        await LinkFile.$breaks.withValue(.readBack) {
            let e = await #expect(throws: Failure.self) { try await a.engine.setOn(true) }
            #expect(e?.said?.code == "link.authorized_keys_aside")
        }
        #expect(try Data(contentsOf: a.authorizedKeys) == ownerKeys)
        let left = try FileManager.default.contentsOfDirectory(atPath: a.setup.folder.path).filter { $0.contains("authorized_keys") }
        #expect(left.isEmpty)                                   // no copy, no temporary file
        #expect(await a.engine.problems().contains("link.authorized_keys_aside"))
        _ = await a.engine.round(listed: [])
        #expect(try Data(contentsOf: a.aside) == ownerKeys && a.lets(in: b))
    }
}

// 7
@Suite struct StateTests {
    @Test func aStateThatCannotBeSavedIsSaid() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air"), c = try await w.mac("Studio")
        _ = await w.rounds([a, b, c])
        for t in ["INSERT", "UPDATE"] { try await a.db.run("CREATE TRIGGER no_state_\(t) BEFORE \(t) ON kv WHEN NEW.k = 'link.state' BEGIN SELECT RAISE(ABORT, 'no'); END") }
        let e = await #expect(throws: Failure.self) { try await a.engine.remove(b.uuid) }
        #expect(e?.said?.code == "link.state_save")
        #expect(!a.lets(in: b))
        _ = await a.engine.round(listed: [])
        #expect(await a.engine.problems().contains("link.state_save"))
        for t in ["INSERT", "UPDATE"] { try await a.db.run("DROP TRIGGER no_state_\(t)") }
        _ = await a.engine.round(listed: [])
        #expect(!(await a.engine.problems().contains("link.state_save")))
        let saved = try #require(try await a.db.get("link.state"))
        #expect(try Wire.decoder().decode(LinkEngine.Memory.self, from: Data(saved.utf8)).decisions[b.uuid]?.kind == .removed)
    }

    @Test func stateThatDoesNotDecodeIsKeptAsideAndTheCardIsNotWrittenFromNothing() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air"), c = try await w.mac("Studio")
        _ = await w.rounds([a, b, c])
        try await a.engine.remove(c.uuid)
        let card = try Data(contentsOf: a.card)
        try await a.db.set("link.state", "{ broken")
        let a2 = LinkEngine(HelperContext(config: try ConfigStore(url: a.home.appending(path: "config.json")), db: a.db), setup: a.setup)
        _ = await a2.round(listed: [])
        #expect(try Data(contentsOf: a.card) == card)
        #expect(await a2.problems().contains("link.state_unreadable"))
        let kept = try await a.db.run("SELECT v FROM kv WHERE k LIKE 'link.state.bad.%'").compactMap { $0["v"]?.string }
        #expect(kept == ["{ broken"])
        #expect(!a.lets(in: c) && a.lets(in: b))
        // Written again later: the decision is still in it.
        w.clock.advance(3601)
        _ = await a2.round(listed: [])
        let back = try Wire.decoder().decode(LinkCard.self, from: Data(contentsOf: a.card))
        #expect(try back.at > Wire.decoder().decode(LinkCard.self, from: card).at)
        #expect(back.decisions[c.uuid]?.kind == .removed)
        #expect(await a2.status().macs.first { $0.id == c.uuid }?.state == .removed)
    }
}

// 8
@Suite struct ReaddTests {
    @Test func addingARemovedMacWithANewKeyBackOnlyTakesTheRemovalAway() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        _ = await w.rounds([a, b])
        let oldKey = try #require(try await a.db.get("link.key." + b.uuid))
        try await a.engine.remove(b.uuid)
        w.clock.advance(10)
        let b2 = try await w.mac("MacBook Air", uuid: b.uuid, folder: "MacBook Air again")
        _ = await b2.engine.round(listed: [])
        _ = await a.engine.round(listed: [])
        #expect(await a.state(of: b) == .removed)
        try await a.engine.readd(b.uuid)                        // Add again
        #expect(await a.state(of: b) == .keyChanged)
        #expect(!a.lets(in: b))
        #expect(try await a.db.get("link.key." + b.uuid) == oldKey)
        try await a.engine.readd(b.uuid)                        // Trust
        #expect(a.lets(in: b))
        #expect(try await a.db.get("link.key." + b.uuid) != oldKey)
        #expect(await a.state(of: b) == .joining)
    }
}

// 9
@Suite struct LiveRemoteLoginTests {
    @Test func statusAsksThePortEachTime() async throws {
        // Other tests start ssh-keygen meanwhile, and a child being started can hold a copy of the socket for a moment, even with close-on-exec.
        // So the port may answer a little after close: status is asked again until it says off. A value kept from the round never would.
        let (fd, port) = try #require(Self.listener())
        let w = try World(); let a = try await w.mac("Mac mini", port: port)
        _ = await a.engine.round(listed: [])
        #expect(await a.engine.status().remoteLoginHere == true)
        close(fd)
        let start = Date()
        var v = await a.engine.status().remoteLoginHere
        while v != false, Date().timeIntervalSince(start) < 3 { try await Task.sleep(for: .milliseconds(20)); v = await a.engine.status().remoteLoginHere }
        #expect(v == false)
    }

    static func listener() -> (Int32, UInt16)? {
        let fd = socket(AF_INET, SOCK_STREAM, 0); guard fd >= 0 else { return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var a = sockaddr_in(); a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET); a.sin_port = 0; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var l = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard withUnsafePointer(to: &a, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, l) } }) == 0, listen(fd, 16) == 0,
              withUnsafeMutablePointer(to: &a, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &l) } }) == 0 else { close(fd); return nil }
        return (fd, UInt16(bigEndian: a.sin_port))
    }
}
