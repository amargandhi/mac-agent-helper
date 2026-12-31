import Testing
import Foundation
@testable import HelperCore
@testable import LinkKit

@Suite struct CardTests {
    @Test func aCardIsWrittenReadBackSignedAndVerified() async throws {
        let w = try World(); let a = try await w.mac("Mac mini", extra: ["mini.vpn.example"])
        let ev = await a.engine.round(listed: [])
        #expect(ev.map(\.kind) == [.cardRewritten])
        let d = try Data(contentsOf: a.card), card = try Wire.decoder().decode(LinkCard.self, from: d)
        #expect(card.uuid == a.uuid && card.title == "Mac mini" && card.user == "owner" && card.modelCode == "Mac16,10" && card.appVersion == "1.0" && card.remoteLogin == true)
        #expect(card.mahKey.hasPrefix("ssh-ed25519 ") && card.mahKey.hasSuffix(" mah:" + a.uuid))
        #expect(card.hostKeys.count == 1 && card.hostKeys[0].hasPrefix("ssh-ed25519 ") && !card.hostKeys[0].contains("fixture"))
        #expect(card.hosts.first == "mac-mini.local" && card.hosts.last == "mini.vpn.example")
        let sig = try #require(card.sig)
        let signer = LinkSigner(folder: a.setup.folder), bytes = try LinkCard.signed(card)
        #expect(await signer.verify(bytes, sig: sig, key: card.mahKey, identity: a.uuid))
        // One changed byte, anywhere in what is signed, fails.
        var b = [UInt8](bytes); b[b.count / 2] ^= 0x01
        #expect(!(await signer.verify(Data(b), sig: sig, key: card.mahKey, identity: a.uuid)))
        // Another key fails. The hardware ID is bound by the bytes themselves and by the key remembered for it.
        #expect(!(await signer.verify(bytes, sig: sig, key: card.hostKeys[0], identity: a.uuid)))
        // The key: 0600 in a 0700 folder.
        #expect(LinkFile.mode(a.setup.folder) == 0o700 && LinkFile.mode(a.setup.folder.appending(path: "mah_ed25519")) == 0o600)
        #expect(await a.engine.status().me?.sig == sig)
    }

    @Test func anotherMacReadsTheCardAndLetsItIn() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        let ev = await w.rounds([a, b])
        #expect(ev["MacBook Air"]?.filter { $0.kind == .joined }.map(\.mac) == [a.uuid])
        #expect(ev["Mac mini"]?.filter { $0.kind == .joined }.map(\.mac) == [b.uuid])
        #expect(a.lets(in: b) && b.lets(in: a))
        #expect(await b.state(of: a) == .joining)
        #expect(try await b.db.get("link.key." + a.uuid)?.hasPrefix("ssh-ed25519 ") == true)
        // Listed on Config.peers with a fresh card, but never reached over SSH: still joining, and no second joined event.
        #expect(await b.engine.round(listed: [a.uuid]).isEmpty)
        #expect(await b.state(of: a) == .joining)
        // It answered just now: ready.
        #expect(await b.engine.round(listed: [a.uuid], answered: [a.uuid: w.clock.now]).isEmpty)
        #expect(await b.state(of: a) == .ready)
        let m = try #require(await b.engine.status().macs.first)
        #expect(m.listed && m.title == "Mac mini" && m.macID == "mac-mini" && m.joinedAt != nil && m.hosts.first == "mac-mini.local")
        // known_hosts holds a's host key under each of its addresses.
        let kh = try String(contentsOf: b.setup.folder.appending(path: "known_hosts"), encoding: .utf8)
        let aCard = try Wire.decoder().decode(LinkCard.self, from: Data(contentsOf: a.card))
        #expect(kh == aCard.hosts.joined(separator: ",") + " " + aCard.hostKeys[0] + "\n")
        #expect(LinkFile.mode(b.setup.folder.appending(path: "known_hosts")) == 0o600)
    }

    @Test func aChangedByteInACardMakesItBadAndIgnoredButTrustStays() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        _ = await w.rounds([a, b])
        var t = try String(contentsOf: a.card, encoding: .utf8)
        t = t.replacingOccurrences(of: "\"Mac mini\"", with: "\"Mac maxi\""); try t.write(to: a.card, atomically: true, encoding: .utf8)
        let ev = await b.engine.round(listed: [])
        #expect(ev.map(\.kind) == [.badCard] && ev.first?.mac == a.uuid)
        #expect(await b.state(of: a) == .badCard)
        #expect(b.lets(in: a))                                  // a bad card is ignored: it unlinks nothing
        #expect(await b.engine.round(listed: []).isEmpty)        // reported once
        // Not JSON at all: bad too, reported once more because it is another card.
        try Data("{ not json".utf8).write(to: a.card)
        #expect(await b.engine.round(listed: []).map(\.kind) == [.badCard])
        // a writes its card again: good again.
        _ = await a.engine.round(listed: [])
        _ = await b.engine.round(listed: [])
        #expect(await b.state(of: a) == .joining)
    }

    @Test func unchangedCardsAreNotRewrittenUntilAnHourHasPassed() async throws {
        let w = try World(); let a = try await w.mac("Mac mini")
        _ = await a.engine.round(listed: [])
        let first = try Data(contentsOf: a.card)
        #expect(await a.engine.round(listed: []).isEmpty)
        #expect(try Data(contentsOf: a.card) == first)
        w.clock.advance(3601)
        #expect(await a.engine.round(listed: []).isEmpty)       // a routine rewrite is no event
        #expect(try Data(contentsOf: a.card) != first)
        // Somebody else changed it: written again, and said.
        try Data("{}".utf8).write(to: a.card)
        #expect(await a.engine.round(listed: []).map(\.kind) == [.cardRewritten])
        #expect(try Wire.decoder().decode(LinkCard.self, from: Data(contentsOf: a.card)).uuid == a.uuid)
    }

    @Test func placeholdersLargeFilesAndMisnamedCardsAreSkipped() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        _ = await a.engine.round(listed: [])
        let other = UUID().uuidString, big = UUID().uuidString
        try Data().write(to: w.cards.appending(path: ".\(other).json.icloud"))
        try Data(repeating: 0x20, count: 70_000).write(to: w.cards.appending(path: "\(big).json"))
        try Data(contentsOf: a.card).write(to: w.cards.appending(path: "\(UUID().uuidString).json"))      // a's card under another name
        try Data("{}".utf8).write(to: w.cards.appending(path: "notes.json"))
        let ev = await b.engine.round(listed: [])
        #expect(ev.map(\.kind).sorted { $0.rawValue < $1.rawValue } == [.cardRewritten, .waiting])      // a card nobody approved yet waits
        #expect(await b.engine.status().macs.map(\.id) == [a.uuid])
        #expect(await b.engine.problems().contains("link.card_unread"))         // the placeholder and the large file are said, not dropped
    }

    /// Files iCloud holds but this Mac does not have the bytes of (dataless), as on the mini on 30 December 2026.
    final class Cloud: @unchecked Sendable {
        private let l = NSLock(); private var away: Set<String> = [], asked: [String] = []
        func evict(_ u: URL) { l.withLock { _ = away.insert(u.lastPathComponent) } }
        func bringBack() { l.withLock { away = [] } }
        func isDataless(_ u: URL) -> Bool { l.withLock { away.contains(u.lastPathComponent) } }
        func fetch(_ u: URL) { l.withLock { asked.append(u.lastPathComponent) } }
        var fetched: [String] { l.withLock { asked } }
    }
    @Test func aCardOnlyInICloudIsFetchedAndSaidThenRead() async throws {
        let w = try World(), cloud = Cloud(); let a = try await w.mac("Mac mini")
        let b = try await w.mac("MacBook Pro") { $0.isDataless = { cloud.isDataless($0) }; $0.fetch = { cloud.fetch($0) } }
        _ = await a.engine.round(listed: [])
        cloud.evict(a.card)
        #expect(!(await b.engine.round(listed: []).map(\.kind).contains(.waiting)))
        let p1 = await b.engine.problems(), m1 = await b.engine.status().macs
        #expect(cloud.fetched == [a.card.lastPathComponent] && p1.contains("link.card_unread") && m1.isEmpty)
        // Downloaded by the next round: it is read, and waits for the owner.
        cloud.bringBack()
        #expect(await b.engine.round(listed: []).map(\.kind) == [.waiting])
        let p2 = await b.engine.problems(), m2 = await b.engine.status().macs
        #expect(!p2.contains("link.card_unread") && m2.map(\.id) == [a.uuid])
        // Taken away again later: what is known of it stays.
        cloud.evict(a.card)
        #expect(await b.engine.round(listed: []).isEmpty)
        let p3 = await b.engine.problems(), m3 = await b.engine.status().macs
        #expect(m3.map(\.id) == [a.uuid] && p3.contains("link.card_unread"))
    }
    @Test func thisMacsOwnCardOnlyInICloudIsNotRewritten() async throws {
        let w = try World(), cloud = Cloud()
        let a = try await w.mac("Mac mini") { $0.isDataless = { cloud.isDataless($0) }; $0.fetch = { cloud.fetch($0) } }
        _ = await a.engine.round(listed: [])
        let written = try Data(contentsOf: a.card)
        cloud.evict(a.card)
        for _ in 0..<3 { w.clock.advance(60); #expect(!(await a.engine.round(listed: []).map(\.kind).contains(.cardRewritten))) }
        #expect(try Data(contentsOf: a.card) == written && cloud.fetched.allSatisfy { $0 == a.card.lastPathComponent } && !cloud.fetched.isEmpty)
        // An hour on it is written again as usual, still without saying somebody changed it.
        w.clock.advance(3600)
        #expect(!(await a.engine.round(listed: []).map(\.kind).contains(.cardRewritten)))
        #expect(try Data(contentsOf: a.card) != written)
    }

    @Test func remoteLoginOffAndOldCardsShowInTheState() async throws {
        let w = try World(); let a = try await w.mac("Mac mini", port: Listener.closedPort()), b = try await w.mac("MacBook Air")
        _ = await w.rounds([a, b])
        #expect(try Wire.decoder().decode(LinkCard.self, from: Data(contentsOf: a.card)).remoteLogin == false)
        let s = await b.engine.status().macs.first { $0.id == a.uuid }
        #expect(s?.state == .needsRemoteLogin && s?.why != nil)
        w.clock.advance(3 * 3600 + 60)
        _ = await b.engine.round(listed: [])                    // only b takes a round: a's card is older than 3 hours
        #expect(await b.state(of: a) == .away)
        #expect(b.lets(in: a))
    }
}

@Suite struct FolderTests {
    @Test func aDeletedFolderIsWrittenAgainAndNothingBecomesUntrusted() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        _ = await w.rounds([a, b])
        #expect(a.lets(in: b) && b.lets(in: a))
        try FileManager.default.removeItem(at: w.cards.deletingLastPathComponent())
        let ev = await a.engine.round(listed: [])
        #expect(ev.map(\.kind) == [.cardRewritten])
        #expect(await a.engine.status().folder == .missing)
        #expect(FileManager.default.fileExists(atPath: a.card.path))
        #expect(a.lets(in: b))
        #expect(await a.state(of: b) == .joining)
        _ = await b.engine.round(listed: [])
        #expect(FileManager.default.fileExists(atPath: b.card.path))
        _ = await a.engine.round(listed: [])
        #expect(await a.engine.status().folder == .ok)
        #expect(a.lets(in: b) && b.lets(in: a))
        #expect(await a.state(of: b) == .joining)
        #expect(await b.state(of: a) == .joining)
    }

    @Test func iCloudDriveOffIsNoICloudAndKeepsTheList() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        _ = await w.rounds([a, b])
        var s = b.setup; s.iCloudRoot = w.root.appending(path: "no-such-iCloud")
        let b2 = LinkEngine(HelperContext(config: try ConfigStore(url: b.home.appending(path: "config.json")), db: b.db), setup: s)
        _ = await b2.round(listed: [])
        let st = await b2.status()
        #expect(st.folder == .noICloud)
        #expect(st.macs.map(\.id) == [a.uuid])
        #expect(b.lets(in: a))
    }

    @Test func statusBeforeAnyRoundIsNotOk() async throws {
        let w = try World(); let a = try await w.mac("Mac mini")
        let s = await a.engine.status()
        #expect(s.folder == .unknown && s.on)
        #expect(s.remoteLoginHere == true)                      // asked of the port even before a round
    }
}

@Suite struct KeyTests {
    @Test func aChangedKeyIsIgnoredReportedOnceAndReaddAcceptsIt() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        _ = await w.rounds([a, b])
        let oldKey = try #require(try await a.db.get("link.key." + b.uuid))
        // b is set up again with the same hardware ID and a new app key.
        let b2 = try await w.mac("MacBook Air", uuid: b.uuid, folder: "MacBook Air again")
        _ = await b2.engine.round(listed: [])
        let ev = await a.engine.round(listed: [])
        #expect(ev.filter { $0.kind == .keyChanged }.map(\.mac) == [b.uuid])
        #expect(await a.state(of: b) == .keyChanged)
        #expect(!a.lets(in: b))
        #expect(try await a.db.get("link.key." + b.uuid) == oldKey)
        #expect(await a.engine.round(listed: []).isEmpty)        // once, not every round
        try await a.engine.readd(b.uuid)
        #expect(a.lets(in: b))
        let newKey = try #require(try await a.db.get("link.key." + b.uuid))
        #expect(newKey != oldKey && a.keys().contains(newKey))
        #expect(!a.keys().contains(oldKey))
        #expect(await a.state(of: b) == .joining)
    }
}

@Suite struct DecisionTests {
    @Test func theNewestDecisionWinsAcrossCards() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air"), c = try await w.mac("Studio")
        _ = await w.rounds([a, b, c])
        #expect(a.lets(in: c) && b.lets(in: c) && c.lets(in: a))
        try await a.engine.remove(c.uuid)
        #expect(!a.lets(in: c))
        _ = await w.rounds([a, b, c])
        #expect(!b.lets(in: c))
        #expect(await b.state(of: c) == .removed)
        w.clock.advance(10)
        try await b.engine.readd(c.uuid)                      // newer than a's removal, written in b's card
        _ = await w.rounds([a, b, c])
        #expect(a.lets(in: c) && b.lets(in: c) && c.lets(in: a) && c.lets(in: b))
        #expect(await a.state(of: c) == .joining)
        w.clock.advance(10)
        try await a.engine.remove(c.uuid)
        _ = await w.rounds([a, b, c])
        #expect(!a.lets(in: c) && !b.lets(in: c))
    }

    @Test func aRemovedMacStopsTrustingTheOthers() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air"), c = try await w.mac("Studio")
        _ = await w.rounds([a, b, c])
        try await a.engine.remove(b.uuid)
        let evB = await b.engine.round(listed: [])
        #expect(evB.filter { $0.kind == .removedHere }.count == 1)
        #expect(!b.lets(in: a) && !b.lets(in: c) && !b.keys().contains(LinkPaths.beginMark))
        #expect(await b.engine.round(listed: []).filter { $0.kind == .removedHere }.isEmpty)
        let evC = await c.engine.round(listed: [])
        #expect(evC.filter { $0.kind == .removed }.map(\.mac) == [b.uuid])
        #expect(!c.lets(in: b) && c.lets(in: a))
        #expect(await c.state(of: b) == .removed)
        // b's card cannot add b back.
        w.clock.advance(10)
        let card = try Wire.decoder().decode(LinkCard.self, from: Data(contentsOf: b.card))
        #expect(card.decisions[b.uuid] == nil)
    }

    @Test func removeAndReaddRefuseUnknownMacsAndThisMac() async throws {
        let w = try World(); let a = try await w.mac("Mac mini")
        _ = await a.engine.round(listed: [])
        await #expect(throws: Failure.self) { try await a.engine.remove(UUID().uuidString) }
        await #expect(throws: Failure.self) { try await a.engine.remove(a.uuid) }
        await #expect(throws: Failure.self) { try await a.engine.readd("../etc") }
    }

    @Test func decisionsMerge() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let x = LinkDecisions.newest([["M": .init(.removed, at: t)], ["M": .init(.added, at: t + 5)], ["M": .init(.removed, at: t + 2)]])
        #expect(x["M"]?.kind == .added)
        #expect(LinkDecisions.newest([["M": .init(.added, at: t)], ["M": .init(.removed, at: t)]])["M"]?.kind == .removed)
        #expect(LinkDecisions.after(t + 3, now: t) == t + 4)
        #expect(LinkDecisions.after(nil, now: t + 0.7) == t)
    }
}

@Suite struct SwitchTests {
    @Test func offTakesTheCardAndLinesAwayAndKeepsTheList() async throws {
        let w = try World(); let a = try await w.mac("Mac mini"), b = try await w.mac("MacBook Air")
        _ = await w.rounds([a, b])
        try await a.engine.setOn(false)
        #expect(!FileManager.default.fileExists(atPath: a.card.path))
        #expect(!a.keys().contains(LinkPaths.beginMark))
        let s = await a.engine.status()
        #expect(!s.on && s.folder == .off && s.macs.map(\.id) == [b.uuid])
        #expect(try await a.db.get("link.on") == "0")
        _ = await a.engine.round(listed: [])
        #expect(!FileManager.default.fileExists(atPath: a.card.path))
        try await a.engine.setOn(true)
        #expect(FileManager.default.fileExists(atPath: a.card.path) && a.lets(in: b))
    }
}

@Suite struct RemoteLoginTests {
    @Test func anOpenPortIsOn() {
        #expect(LinkHere.portAnswers(Listener.open.port, timeout: 1) == true)
    }
    @Test func aRefusedPortIsOff() {
        #expect(LinkHere.portAnswers(Listener.closedPort(), timeout: 1) == false)
    }
    @Test func noAnswerInTimeIsUnknown() throws {
        let l = try #require(Listener(backlog: 1, accepts: false)); defer { l.stop() }
        let filler = l.fill(); defer { close(filler) }
        let start = Date()
        #expect(LinkHere.portAnswers(l.port, timeout: 0.5) == nil)
        #expect(Date().timeIntervalSince(start) < 3)
    }
    @Test func theEngineAsksItsPort() async throws {
        let w = try World(); let a = try await w.mac("Mac mini", port: Listener.closedPort())
        #expect(await a.engine.remoteLoginHere() == false)
    }
}

@Suite struct AddressTests {
    @Test func bestFirstAtMostEight() {
        let i: [(name: String, ipv4: String)] = [("lo0", "127.0.0.1"), ("utun3", "100.64.0.2"), ("en0", "192.168.1.20"), ("en1", "8.8.8.8"), ("utun4", "10.8.0.2"), ("en5", "10.0.0.5"), ("utun5", "192.168.7.9"), ("en0", "169.254.169.254")]
        let a = LinkHere.addresses(localHostName: "Mac-mini", interfaces: i, tailscale: "mini.tail1234.ts.net.", extra: ["mini.vpn", "bad name", "MAC-MINI.local", "x1", "x2", "x3"])
        #expect(a == ["Mac-mini.local", "192.168.1.20", "10.0.0.5", "100.64.0.2", "10.8.0.2", "mini.tail1234.ts.net", "mini.vpn", "x1"])
    }
}
