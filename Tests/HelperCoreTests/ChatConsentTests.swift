import Foundation
import Testing
@testable import HelperCore

/// The owner's yes to sharing chats, with made-up Macs in a temporary folder.
@Suite struct ChatConsentTests {
    private static let mini = "11111111-1111-4111-8111-111111111111", air = "22222222-2222-4222-8222-222222222222"

    private struct Bench {
        let home: URL, file: URL, config: ConfigStore, db: Database, store: SetupStore, consent: ChatConsent
        init() async throws {
            home = FileManager.default.temporaryDirectory.appending(path: "consent-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            file = home.appending(path: "config.json")
            config = try ConfigStore(url: file, title: "Desk")
            db = try Database(path: home.appending(path: "test.sqlite").path)
            store = SetupStore(db)
            consent = ChatConsent(db)
            try await store.prepare(existing: false)
        }
        func done() { try? FileManager.default.removeItem(at: home) }
        /// The Macs whose chats would really be shared, as SyncKit works it out.
        func shared() async throws -> Set<String> {
            let c = await config.value
            guard c.syncEnabled, try await db.get(ChatConsent.switchKey) == "1" else { return [] }
            return Set(c.peers.filter(\.syncChats).compactMap(\.uuid))
        }
        func start(on: Bool, with: Set<String>) async throws {
            try await config.update { c in
                c.syncEnabled = on
                c.peers = [("mini", mini), ("air", air)].map { PeerSpec(id: $0.0, title: $0.0, hosts: [$0.0], syncChats: with.contains($0.1), uuid: $0.1) }
            }
            try await db.set(ChatConsent.switchKey, on ? "1" : "0")
            try await consent.keep(with)
        }
    }

    @Test func recoveredSettingsDoNotReinstateUpdates() async throws {
        let b = try await Bench(); defer { b.done() }
        try await b.start(on: true, with: [Self.air])
        let original = try await b.config.update { $0.updates = .init(check: true, auto: true, agents: true); $0.notify = true }
        let healthy = try ConfigStore(url: b.file)
        let intact = await healthy.value
        #expect(intact.updates == original.updates && intact.notify && intact.syncEnabled)
        try await b.store.begin("old", ["updates.check", "updates.auto", "updates.agents", "notify.on", "macs.others"], original)
        try await b.consent.resetForRestoredSettings()
        #expect(try await b.consent.state() == .init())
        let data = try ConfigStore.recoveredSettings(Data(contentsOf: b.file))
        try data.write(to: b.file)
        let restored = try ConfigStore(url: b.file)
        _ = try await b.store.recoverWithReport(restored)
        let now = await restored.value
        #expect(now.macID == original.macID)
        #expect(!now.syncEnabled && !now.notify && !now.peers.contains(where: { $0.syncChats }))
        #expect(now.peers.map { $0.id } == original.peers.map { $0.id })
        #expect(now.updates == UpdateChoices(check: false, auto: false, agents: false))
    }

    @Test func choicesSavedByAnOlderVersionShareNothing() async throws {
        let b = try await Bench(); defer { b.done() }
        try await b.config.update { c in
            c.syncEnabled = true
            c.peers = [PeerSpec(id: "mini", title: "Mini", hosts: ["mini"], syncChats: true, uuid: Self.mini), PeerSpec(id: "old", title: "Old", hosts: ["old"], syncChats: true)]
        }
        let first = try await b.store.recoverWithReport(b.config)
        #expect(first.notShared == ["mini", "old"] && first.messages.count == 2 && first.restored.isEmpty)
        #expect(await b.config.value.peers.allSatisfy { !$0.syncChats })
        #expect(try await b.consent.state() == .init())
        // Turned on later, it still covers no Mac that was not chosen since.
        try await b.db.set(ChatConsent.switchKey, "1")
        #expect(try await b.shared().isEmpty)
        let saved = try Data(contentsOf: b.file)
        #expect(try await b.store.recoverWithReport(b.config).notShared.isEmpty)
        #expect(try Data(contentsOf: b.file) == saved)
    }

    @Test func aYesIsForOneMacByItsHardwareID() async throws {
        let b = try await Bench(); defer { b.done() }
        try await b.consent.add(Self.mini.lowercased())
        let yes = try await b.consent.state()
        func peer(_ id: String?, _ on: Bool = true) -> PeerSpec { PeerSpec(id: "mini", title: "Mini", hosts: ["mini"], syncChats: on, uuid: id) }
        #expect(yes.allows(peer(Self.mini)) && yes.allows(peer(Self.mini.lowercased())))
        #expect(!yes.allows(peer(Self.air)) && !yes.allows(peer(nil)) && !yes.allows(peer(Self.mini, false)))
        // Another Mac under the same name and address.
        try await b.config.update { $0.peers = [peer(Self.air)] }
        #expect(try await b.consent.settle(b.config) == ["mini"])
        try await b.consent.remove(Self.mini)
        #expect(try await b.consent.macs().isEmpty)
    }

    /// The helper stops after every one of the writes in turn. Never more is shared than before the change, and never more than it asked for once a no was written.
    @Test(arguments: [false, true], [false, true]) func aHelperThatStopsHalfWaySharesNoMore(_ from: Bool, _ to: Bool) async throws {
        let before: Set<String> = from ? [Self.mini] : [], after: Set<String> = to ? [Self.mini, Self.air] : [Self.air]
        for n in 0...5 {
            let b = try await Bench(); defer { b.done() }
            try await b.start(on: from, with: before)
            let was = await b.config.value, had = try await b.shared()
            try await b.store.begin("half", ["macs.others", "macs.share_chats"], was)
            // The order in SetupApply.
            let writes: [() async throws -> Void] = [
                { try await b.consent.keep(before.intersection(after)) },
                { try await b.config.update { c in for i in c.peers.indices { c.peers[i].syncChats = after.contains(c.peers[i].uuid!) } } },
                { try await b.consent.keep(after) },
                { if !to { try await b.db.set(ChatConsent.switchKey, "0") } },
                { try await b.config.update { $0.syncEnabled = to }; if to { try await b.db.set(ChatConsent.switchKey, "1") } }
            ]
            for w in writes.prefix(n) { try await w() }
            let restarted = try ConfigStore(url: b.file)
            let r = try await SetupStore(b.db).recoverWithReport(restarted)
            #expect(Set(r.restored) == ["macs.others", "macs.share_chats"], "\(n)")
            let on = try await b.db.get(ChatConsent.switchKey) == "1", now = await restarted.value
            let shared = on && now.syncEnabled ? Set(now.peers.filter(\.syncChats).compactMap(\.uuid)) : []
            #expect(shared.isSubset(of: had), "after \(n) writes")
            if !to, n >= 4 { #expect(shared.isEmpty, "a no that was written stays, after \(n) writes") }
            #expect(try await b.consent.macs().isSubset(of: before), "after \(n) writes")
        }
    }

    @Test func whatAnOlderVersionLeftHalfDoneNeverTurnsSharingOn() async throws {
        let b = try await Bench(); defer { b.done() }
        try await b.start(on: true, with: [Self.mini])
        struct Older: Codable { var fields: [String], config: Config }
        let old = Older(fields: ["macs.share_chats"], config: await b.config.value)
        try await b.db.run("INSERT INTO setup_pending VALUES(?,?)", [.text("older"), .text(String(decoding: try Wire.encoder().encode(old), as: UTF8.self))])
        #expect(try await b.store.recoverWithReport(b.config).restored == ["macs.share_chats"])
        #expect(try await b.shared().isEmpty)
        // And an older version can still read what this one writes down.
        try await b.store.begin("newer", ["macs.share_chats"], old.config)
        let body = try #require(try await b.db.run("SELECT body FROM setup_pending").first?["body"]?.string)
        #expect(try Wire.decoder().decode(Older.self, from: Data(body.utf8)).fields == ["macs.share_chats"])
    }

    @Test func aListThatCannotBeSavedSharesNothing() async throws {
        let b = try await Bench(); defer { b.done() }
        try await b.start(on: true, with: [Self.mini])
        try await b.config.update { $0.peers[1].syncChats = true }       // on the list, with no yes
        try Data(#"{"macID":"desk","macTitle":"Changed by hand"}"#.utf8).write(to: b.file)
        #expect(try await b.store.recoverWithReport(b.config).notShared.isEmpty)
        #expect(try await b.shared().isEmpty)
    }
}
