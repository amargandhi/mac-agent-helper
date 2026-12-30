import Foundation
import Testing
@testable import HelperCore
@testable import HistoryKit

/// A made-up shared folder, written as SyncKit does, and the search of it on this Mac.
struct SharedSearchTests {
    static let mini = "11111111-2222-3333-4444-555555555555", air = "AAAAAAAA-2222-3333-4444-555555555555"
    final class Rig {
        let base: URL, drive: URL, ctx: HelperContext, search: SharedSearch, consent: ChatConsent, shared: SharedChats
        var dir: URL { drive.appending(path: "chats/mini-copied-by-pro") }
        init(step: Int = 2 << 20) async throws {
            base = URL(fileURLWithPath: "/private/tmp/ahsh-" + UUID().uuidString.prefix(8)); drive = base.appending(path: "drive")
            try FileManager.default.createDirectory(at: drive.appending(path: "chats/mini-copied-by-pro/claude-projects/-work"), withIntermediateDirectories: true)
            try Data("lib-1\n".utf8).write(to: drive.appending(path: "chats/.library-id"))
            ctx = HelperContext(config: try ConfigStore(url: base.appending(path: "config.json")), db: try Database(path: base.appending(path: "helper.sqlite").path))
            let path = drive.path
            try await ctx.config.update { c in
                c.macID = "pro"; c.syncEnabled = true; c.libraryRootID = "ssd"; c.roots = [StorageRoot(id: "ssd", title: "Studio SSD", kind: .local, driveID: nil, path: path)]
                c.peers = [PeerSpec(id: "mini", title: "Mini", hosts: ["mini"], syncChats: true, uuid: SharedSearchTests.mini), PeerSpec(id: "air", title: "Air", hosts: ["air"], syncChats: true, uuid: SharedSearchTests.air)]
            }
            consent = ChatConsent(ctx.db); shared = SharedChats(ctx.db)
            try await ctx.db.set(ChatConsent.switchKey, "1"); try await consent.keep([SharedSearchTests.mini, SharedSearchTests.air])
            try await shared.keep(SharedChatFolder(mac: SharedSearchTests.mini, root: "ssd", library: "lib-1", folder: "mini-copied-by-pro", at: Date(timeIntervalSince1970: 1_790_000_000)))
            search = SharedSearch(ctx, base: base, rest: 0, step: step)
        }
        deinit { try? FileManager.default.removeItem(at: base) }
        static func line(_ run: String, _ n: Int, _ who: String, _ text: String) -> String {
            let o: [String: Any] = ["type": who, "uuid": "\(run)-\(n)", "sessionId": run, "cwd": "/Users/x/work", "entrypoint": "cli", "timestamp": "2026-12-20T10:\(String(format: "%02d", n % 60)):00.000Z",
                                    "message": who == "user" ? ["role": "user", "content": text] as [String: Any] : ["role": "assistant", "id": "m\(run)\(n)", "model": "claude-opus-5", "content": [["type": "text", "text": text]]]]
            return String(decoding: try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]), as: UTF8.self) + "\n"
        }
        func file(_ name: String) -> URL { dir.appending(path: "claude-projects/-work/\(name).jsonl") }
        func write(_ run: String, _ said: [(String, String)], as name: String? = nil) throws { try Data(said.enumerated().map { Self.line(run, $0, $1.0, $1.1) }.joined().utf8).write(to: file(name ?? run)) }
        func add(_ run: String, _ n: Int, _ who: String, _ text: String) throws { let h = try FileHandle(forWritingTo: file(run)); try h.seekToEnd(); try h.write(contentsOf: Data(Self.line(run, n, who, text).utf8)); try h.close() }
        func ask(_ q: String, skip: String? = nil) async throws -> [PastChat] { try await search.past(q, of: "mini", project: nil, skip: skip, limit: 5)?.chats ?? [] }
        var index: URL { base.appending(path: "shared-search/\(SharedSearchTests.mini).sqlite") }
        /// Everything in the index file and its side files.
        var bytes: Data { ["", "-wal"].reduce(into: Data()) { $0 += (try? Data(contentsOf: URL(fileURLWithPath: index.path + $1))) ?? Data() } }
    }
    static let a = UUID().uuidString.lowercased(), b = UUID().uuidString.lowercased()

    @Test func findsAChatOfAMacThatIsAwayAndSaysHowOldTheCopyIs() async throws {
        let r = try await Rig()
        try r.write(Self.a, [("user", "Why does notarising fail over ssh"), ("assistant", "The keychain is locked, so notarising the heliotrope build fails.")])
        try r.write(Self.b, [("user", "Paint the shed"), ("assistant", "Done, it is green now.")])
        #expect(await r.search.index(deadline: 30))
        let f = try #require(try await r.search.past("notarising heliotrope", of: "mini", project: nil, skip: nil, limit: 5)), c = try #require(f.chats.first)
        #expect(f.chats.count == 1 && c.run == Self.a && c.mac == "mini" && c.macTitle == "Mini" && c.tool == "claude" && c.matched == 2, "\(f)")
        #expect(c.snippet.contains("heliotrope") && c.title.contains("notarising") && c.sharedAt == Date(timeIntervalSince1970: 1_790_000_000) && f.root == "Studio SSD" && f.isComplete)
        #expect(try await r.ask("notarising heliotrope", skip: Self.a).isEmpty)
        #expect(try await r.search.past("notarising", of: "air", project: nil, skip: nil, limit: 5) == nil, "nothing was copied from that one")
    }
    /// The whole point of it: the text is in the shared folder and nowhere else.
    @Test func keepsNoTextAndCountsNothing() async throws {
        let r = try await Rig()
        try r.write(Self.a, [("user", "Short title here"), ("assistant", "A sentence with vermilion giraffes in it, said once.")])
        #expect(await r.search.index(deadline: 30)); #expect(try await r.ask("vermilion giraffes").count == 1)
        #expect(!r.bytes.isEmpty && r.bytes.range(of: Data("vermilion giraffes".utf8)) == nil && r.bytes.range(of: Data("said once".utf8)) == nil)
        for t in ["usage_request", "history_runs", "history_files", "copies_version"] where try await !r.ctx.db.run("SELECT 1 FROM sqlite_master WHERE name=?", [.text(t)]).isEmpty { #expect(try await r.ctx.db.run("SELECT 1 FROM \(t) LIMIT 1").isEmpty) }
        #expect(try r.index.resourceValues(forKeys: [.fileSizeKey]).fileSize != nil && (try FileManager.default.attributesOfItem(atPath: r.index.path)[.posixPermissions] as? Int) == 0o600)
    }
    @Test(arguments: ["switch", "mac", "setting", "removed", "refused", "folder"]) func aNoEndsItAtOnceAndLeavesNothing(_ how: String) async throws {
        let r = try await Rig(); try r.write(Self.a, [("user", "Where is the saffron kettle")])
        #expect(await r.search.index(deadline: 30)); #expect(try await r.ask("saffron kettle").count == 1)
        switch how {
        case "switch": try await r.ctx.db.set(ChatConsent.switchKey, "0")
        case "mac": try await r.consent.remove(Self.mini)
        case "setting": try await r.ctx.config.update { $0.syncEnabled = false }
        case "removed": try await r.ctx.config.update { $0.peers.removeAll { $0.id == "mini" } }
        case "refused": try await r.shared.forget(Self.mini)
        default: try await r.ctx.config.update { $0.libraryRootID = nil }
        }
        #expect(try await r.search.past("saffron kettle", of: "mini", project: nil, skip: nil, limit: 5) == nil)
        #expect(!FileManager.default.fileExists(atPath: r.index.path) && !FileManager.default.fileExists(atPath: r.index.path + "-wal"))
        #expect(await r.search.index(deadline: 5)); #expect(!FileManager.default.fileExists(atPath: r.index.path))
        #expect(FileManager.default.fileExists(atPath: r.file(Self.a).path), "the shared copy itself is the owner's")
    }
    @Test func readsOnlyWhatWasAddedAndForgetsWhatChangedOrWent() async throws {
        let r = try await Rig(step: 4096)
        try r.write(Self.a, (0..<200).map { ($0 % 2 == 0 ? "user" : "assistant", "Message number \($0) about the harbour wall and the tide tables") })
        #expect(await r.search.index(deadline: 30)); let db = try Database(path: r.index.path)
        func rows() async throws -> Int64 { try await db.run("SELECT count(*) n FROM line").first?["n"]?.int ?? -1 }
        func first() async throws -> Int64 { try await db.run("SELECT min(seq) n FROM line").first?["n"]?.int ?? -1 }
        let n = try await rows(), was = try await first(); #expect(n == 200)
        try r.add(Self.a, 200, "user", "And then the periwinkle lantern")
        #expect(await r.search.index(deadline: 30)); #expect(try await rows() == 201); #expect(try await first() == was); #expect(try await r.ask("periwinkle lantern").first?.run == Self.a)
        try r.write(Self.a, [("user", "Written anew with an obsidian compass")])
        #expect(try await r.ask("periwinkle lantern").isEmpty, "the index is behind, and the copy says something else by now")
        #expect(await r.search.index(deadline: 30)); #expect(try await rows() == 1); #expect(try await r.ask("obsidian compass").count == 1)
        try FileManager.default.removeItem(at: r.file(Self.a)); #expect(try await r.ask("obsidian compass").isEmpty)
        #expect(await r.search.index(deadline: 30)); #expect(try await rows() == 0)
    }
    /// Another Mac writes in that folder, so nothing in it is trusted to stay inside it.
    @Test func followsNoLink() async throws {
        let r = try await Rig(), fm = FileManager.default, out = r.base.appending(path: "private/-work")
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        try Data(Rig.line(Self.b, 0, "user", "My own cobalt umbrella").utf8).write(to: out.appending(path: Self.b + ".jsonl"))
        try fm.createSymbolicLink(at: r.file("link"), withDestinationURL: out.appending(path: Self.b + ".jsonl"))
        try fm.createSymbolicLink(at: r.dir.appending(path: "claude-projects/-more"), withDestinationURL: out)
        try r.write(Self.a, [("user", "The magenta ladder")])
        #expect(await r.search.index(deadline: 30)); #expect(try await r.ask("cobalt umbrella").isEmpty); #expect(try await r.ask("magenta ladder").count == 1)
        // A folder that was read, and is a link by the time of the question.
        let store = r.dir.appending(path: "claude-projects/-work"), moved = r.base.appending(path: "moved")
        try fm.moveItem(at: store, to: moved); try fm.createSymbolicLink(at: store, withDestinationURL: moved)
        #expect(try await r.ask("magenta ladder").isEmpty)
        // The Mac's whole folder as a link, and a folder name that leads elsewhere.
        try fm.moveItem(at: r.dir, to: r.base.appending(path: "whole")); try fm.createSymbolicLink(at: r.dir, withDestinationURL: r.base.appending(path: "whole"))
        #expect(try await r.search.past("magenta", of: "mini", project: nil, skip: nil, limit: 5) == nil)
        for bad in ["../private", "a/b", ".hidden", "", "x y"] { #expect(!SharedChatFolder(mac: Self.mini, root: "ssd", library: "l", folder: bad, at: Date()).isPlain) }
    }
    @Test func anotherLibraryInItsPlaceIsNotRead() async throws {
        let r = try await Rig(); try r.write(Self.a, [("user", "The amber sextant")])
        #expect(await r.search.index(deadline: 30)); try Data("lib-2".utf8).write(to: r.drive.appending(path: "chats/.library-id"))
        #expect(try await r.search.past("amber sextant", of: "mini", project: nil, skip: nil, limit: 5) == nil); #expect(await !r.search.index(deadline: 5))
        try FileManager.default.removeItem(at: r.drive); #expect(try await r.search.past("amber sextant", of: "mini", project: nil, skip: nil, limit: 5) == nil)
    }
    @Test func aSecretIsNeitherFoundNorQuoted() async throws {
        let r = try await Rig(), key = "sk-ant-" + "api03-" + String(repeating: "aB3dE6gH", count: 8)
        try r.write(Self.a, [("user", "Use the turquoise account with \(key) please")])
        #expect(await r.search.index(deadline: 30)); let c = try #require(try await r.ask("turquoise account").first)
        #expect(!c.snippet.contains("aB3dE6gH") && !c.title.contains("aB3dE6gH")); #expect(r.bytes.range(of: Data("ab3de6gh".utf8), options: []) == nil && r.bytes.range(of: Data("aB3dE6gH".utf8)) == nil)
    }
    @Test func aDamagedIndexIsMadeAnewAndOtherLanguagesWork() async throws {
        let r = try await Rig(); try r.write(Self.a, [("user", "签名失败了，需要重新打开钥匙串"), ("assistant", "Der Schlüsselbund war gesperrt.")])
        #expect(await r.search.index(deadline: 30)); #expect(try await r.ask("钥匙串").count == 1); #expect(try await r.ask("Schlüsselbund").count == 1)
        let again = SharedSearch(r.ctx, base: r.base, rest: 0); try Data(repeating: 7, count: 9000).write(to: r.index); for e in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: r.index.path + e) }
        #expect(await again.index(deadline: 30)); #expect(try await again.past("钥匙串", of: "mini", project: nil, skip: nil, limit: 5)?.chats.count == 1)
    }
}
