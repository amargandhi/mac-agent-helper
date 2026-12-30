import Foundation
import Testing
@testable import HelperServer
@testable import HelperCore

/// An added Claude folder cannot leave the list while its chats are somewhere else. the project’s own notes 11.
@Suite struct FolderTests {
    private func store(_ id: String, _ phase: StorePhase, root: String? = nil, kept: String? = nil) -> StoreStatus {
        StoreStatus(spec: StoreSpec(id: id, tool: .claude, title: "Claude chats", path: "/tmp/profile-a/projects"), phase: phase, rootID: root, resolvedPath: "/x", bytes: 0, files: 0, keptOriginal: kept, progress: nil, health: .ok, message: "")
    }
    @Test func aFolderWhoseChatsWereMovedStaysOnTheList() async throws {
        let r = try await Rig(); defer { r.done() }; let a = "/tmp/profile-a", b = "/tmp/profile-b"
        #expect(await r.ask("set", ["extraClaudeConfigDirs": .array([.string(a)])], as: Rig.app).error == nil)
        let id = "claude-projects@" + (try #require(await r.ctx.config.value.claudeFolders.first).names.storage)
        func refused(_ why: String) async {
            for x in [await r.ask("set", ["extraClaudeConfigDirs": .array([.string(b)])], as: Rig.app), await r.ask("setup-set", ["values": .object(["accounts.folders": .array([.string(b)])])], as: Rig.app)] {
                #expect(x.error?.message.contains("profile-a") == true && x.error?.fix?.contains("MacAgentHelper storage move \(id) original") == true, "\(why): \(x.text)")
            }
            #expect(await r.ctx.config.value.extraClaudeConfigDirs == [a], "\(why)")
        }
        for (why, s) in [("moved", store(id, .switched, root: "ssd")), ("copying", store(id, .copying)), ("unknown", store(id, .needsAttention)), ("original aside", store(id, .original, kept: "/x.aside"))] { r.w.stores = [s]; await refused(why) }
        r.w.stores = []; try await r.ctx.config.update { $0.storeRoots[id] = "ssd" }; await refused("only the settings know")
        try await r.ctx.config.update { $0.storeRoots = [:] }; r.w.moveSeconds = 1; #expect(try await r.server.router.moves.add(id, nil).new); await refused("asked for")
        #expect(try await soon { await !r.server.router.moves.busy }); r.w.stores = [store(id, .original)]
        // The same folder written another way is not taken away. Once the chats are home the folder may go.
        #expect(await r.ask("set", ["extraClaudeConfigDirs": .array([.string("/tmp/x/../profile-a/")])], as: Rig.app).error == nil)
        #expect(await r.ask("set", ["extraClaudeConfigDirs": .array([.string(b)])], as: Rig.app).error == nil); #expect(await r.ctx.config.value.extraClaudeConfigDirs == [b])
    }
}
