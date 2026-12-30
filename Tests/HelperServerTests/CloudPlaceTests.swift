import Foundation
import Testing
@testable import HelperServer
import HelperCore

/// A folder that a cloud company copies is never taken for saved chats without a person knowing it. Every folder is made up.
@Suite struct CloudPlaceTests {
    static let home = NSHomeDirectory()
    static let clouds = ["\(home)/Library/Mobile Documents/com~apple~CloudDocs/Chats", "\(home)/Library/CloudStorage/GoogleDrive-someone/My Drive/Chats", "\(home)/library/cloudstorage/OneDrive-Personal", "\(home)/Dropbox/Chats", "/Volumes/Shuttle/Dropbox (Studio)/Chats", "\(home)/OneDrive - Studio", "/Volumes/GoogleDrive/My Drive"]
    private func nothing(_ r: SetupRig, _ why: String) async throws { #expect(await r.config.roots.isEmpty, "\(why)"); #expect(try await r.server.hub.setupStore.choices()["history.place"] == nil, "\(why)") }

    @Test(arguments: clouds) func anAgentCannotChooseOne(path: String) async throws {
        let r = try await SetupRig(.manage); defer { r.done() }
        let a = await r.set(["history.place": .string(path)], ["owner_said": "keep my chats"]); #expect(a.error?.code == .ownerOnly && a.error?.message == CloudWords.agent, "\(a.text) \(a.error?.message ?? "")"); try await nothing(r, path)
        let c = await r.set(["history.place": .string(path)], ["cloud": true, "owner_said": "keep my chats"]); #expect(c.error != nil); try await nothing(r, "an agent cannot say the yes")
    }
    @Test func aPersonIsAskedAndLevelAllIsRefused() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let path = Self.clouds[0]
        #expect(await r.set(["history.place": .string(path)], as: Rig.app).error?.message == CloudWords.person); try await nothing(r, "not asked yet")
        #expect(await r.set(["history.place": .string(path), "history.level": "all"], ["cloud": true], as: Rig.app).error?.message == CloudWords.all); try await nothing(r, "all")
        let yes = await r.set(["history.place": .string(path)], ["cloud": true], as: Rig.app); #expect(yes.error == nil, "\(yes.error?.message ?? "")"); #expect(await r.config.roots.map(\.path) == [path])
        #expect(await r.set(["history.level": "all"], as: Rig.app).error?.message == CloudWords.all); #expect(await r.set(["history.level": "all"], ["cloud": true], as: Rig.app).error?.message == CloudWords.all)
        #expect(await r.set(["history.every_h": "12"], as: Rig.app).error == nil, "another choice is not held up")
    }
    @Test func aFolderOnTheListAlreadyIsLookedAtTooAndLinksAreFollowed() async throws {
        let r = try await SetupRig(.manage); defer { r.done() }; let real = r.folder.appending(path: "Library/CloudStorage/Box-Box"), link = r.folder.appending(path: "plain"); try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true); try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        try await r.ctx.config.update { $0.roots = [StorageRoot(id: "kept", title: "Kept", kind: .local, driveID: nil, path: link.path + "/Chats")] }
        #expect(await r.set(["history.place": "kept"], as: Rig.app).error?.message == CloudWords.person)
        #expect(await r.ask("set", ["libraryRootID": "kept"], as: Rig.app).error?.message == CloudWords.shared); #expect(await r.config.libraryRootID == nil)
    }
    @Test func anOrdinaryFolderIsTakenAsBefore() async throws {
        for path in ["/Volumes/Shuttle/AgentHelper", "/Volumes/Shuttle/Boxes/Chats", "/Volumes/Shuttle/Documents/Dropboxes", "/Volumes/UNAS/Library/Chats"] {
            let r = try await SetupRig(.manage); defer { r.done() }; let a = await r.set(["history.place": .string(path)], ["owner_said": "keep my chats"]); #expect(a.error == nil, "\(path): \(a.error?.message ?? "")")
        }
    }
}
