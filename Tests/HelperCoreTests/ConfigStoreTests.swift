import Foundation
import Testing
@testable import HelperCore

@Suite struct ConfigStoreTests {
    private func folder() throws -> URL { let u = URL(fileURLWithPath: "/tmp/ahc-" + UUID().uuidString.prefix(8)); try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }

    @Test func aFileThatCannotBeReadIsNeverReplacedByNewSettings() async throws {
        let d = try folder(), u = d.appending(path: "config.json"); defer { try? FileManager.default.removeItem(at: d) }
        let first = try ConfigStore(url: u); _ = try await first.update { $0.peers = [PeerSpec(id: "mini", title: "Mini", hosts: ["mini"])] }
        let bytes = try Data(contentsOf: u)
        for e: Error in [CocoaError(.fileReadUnknown), CocoaError(.fileReadNoPermission), POSIXError(.EIO), CocoaError(.fileReadNoSuchFile)] {   // the last: gone for a moment, but there when looked at
            #expect(throws: (any Error).self) { try ConfigStore(url: u) { _ in throw e } }
        }
        #expect(try Data(contentsOf: u) == bytes)
        try Data("{\"macID\": ".utf8).write(to: u); #expect(throws: (any Error).self) { try ConfigStore(url: u) }
        try FileManager.default.removeItem(at: u); try FileManager.default.createSymbolicLink(at: u, withDestinationURL: d.appending(path: "gone")); #expect(throws: (any Error).self) { try ConfigStore(url: u) }
        try FileManager.default.removeItem(at: u); #expect(try await ConfigStore(url: u).value.peers.isEmpty)
    }
    @Test func aSavedPeerNeedsAHost() throws {
        let text = #"{"macID":"here","macTitle":"Here","peers":[{"id":"mini","title":"Mini","hosts":[],"syncChats":false,"uuid":"other"}]}"#
        let (d, u) = try file(text); defer { try? FileManager.default.removeItem(at: d) }
        #expect(throws: Failure.self) { try ConfigStore(url: u) }
        #expect(try Data(contentsOf: u) == Data(text.utf8))
    }
    @Test func aRefusedChangeSavesNothing() async throws {
        let d = try folder(), u = d.appending(path: "config.json"); defer { try? FileManager.default.removeItem(at: d) }
        let c = try ConfigStore(url: u); let v = await c.value; #expect(!v.syncEnabled && !v.backupEnabled && !v.notify)      // a new Mac: nothing until somebody chooses it
        _ = try await c.update { $0.notify = false }; let bytes = try Data(contentsOf: u)
        await #expect(throws: Failure.self) { try await c.update { $0.notify = true; throw Failure(.usage, "no") } }
        #expect(await !c.value.notify); #expect(try Data(contentsOf: u) == bytes)
    }

    // MARK: A file changed by something else
    /// Somebody puts an earlier file back while the helper runs. The next change must not write the old settings over it, whenever it arrives.
    @Test func aFileThatChangedUnderneathIsKept() async throws {
        for when in [nil, WholeFile.Step.make, .check, .rename] {
            for mine in [Data(#"{"macID":"mini","macTitle":"Mini","syncEnabled":false}"#.utf8), nil] {
                let (d, u) = try file(#"{"macID":"mini","macTitle":"Mini","syncEnabled":true}"#); defer { try? FileManager.default.removeItem(at: d) }
                let c = try ConfigStore(url: u); _ = try await c.update { $0.notify = false }
                let arrive: @Sendable (WholeFile.Step?) -> Void = { s in guard s == when else { return }; if let mine { let n = d.appending(path: "theirs"); try? mine.write(to: n); rename(n.path, u.path) } else { unlink(u.path) } }
                if when == nil { arrive(nil) }
                await #expect(throws: Failure.self) { try await WholeFile.$before.withValue({ arrive($0) }) { try await c.update { $0.proxy.enabled = true } } }
                #expect((try? Data(contentsOf: u)) == mine, "\(String(describing: when))"); #expect(await !c.value.proxy.enabled)
                #expect(try FileManager.default.contentsOfDirectory(atPath: d.path).filter { $0 != "config.later.json" } == (mine == nil ? [] : ["config.json"]))
            }
        }
    }
    @Test func nothingNewIsNotSaved() async throws {
        let (d, u) = try file(#"{"macID":"mini","macTitle":"Mini"}"#); defer { try? FileManager.default.removeItem(at: d) }
        let c = try ConfigStore(url: u); _ = try await c.update { $0.notify = false }
        func node() throws -> Int? { try FileManager.default.attributesOfItem(atPath: u.path)[.systemFileNumber] as? Int }
        let was = try node(); _ = try await c.update { $0.notify = false }; #expect(try node() == was)
        _ = try await c.update { $0.notify = true }; #expect(try node() != was); #expect(try await ConfigStore(url: u).value.notify)
    }

    // MARK: Files from other versions
    private func file(_ text: String) throws -> (URL, URL) { let d = try folder(), u = d.appending(path: "config.json"); try Data(text.utf8).write(to: u); return (d, u) }
    private func object(_ u: URL) throws -> [String: JSONValue] { guard case .object(let o) = try Wire.decoder().decode(JSONValue.self, from: Data(contentsOf: u)) else { throw CocoaError(.fileReadCorruptFile) }; return o }

    @Test func aSettingTheFileDoesNotHaveYetGetsItsFirstValue() async throws {
        let (d, u) = try file(#"{"macID":"mini","macTitle":"Mini","notify":false,"libraryRootID":null,"proxy":{"kind":"none","title":"","domains":["openai.com"],"blockIfDown":true,"enabled":false}}"#); defer { try? FileManager.default.removeItem(at: d) }
        let v = try await ConfigStore(url: u).value
        #expect(v.macID == "mini" && !v.notify && !v.setupDone && v.libraryRootID == nil && v.defaultKeepFreeGB == 15 && v.proxy.domains == ["openai.com"] && v.proxy.localPort == ProxyConfig().localPort)
    }
    @Test func whatANewerVersionSavedIsWrittenBack() async throws {
        let (d, u) = try file(#"{"macID":"mini","macTitle":"Mini","tomorrow":{"a":[1,"x"]},"proxy":{"kind":"none","title":"","domains":["openai.com"],"blockIfDown":true,"enabled":false,"localPort":48731,"later":7}}"#); defer { try? FileManager.default.removeItem(at: d) }
        let c = try ConfigStore(url: u); _ = try await c.update { $0.notify = false; $0.proxy.title = "x" }
        let o = try object(u); #expect(o["tomorrow"] == .object(["a": .array([1, "x"])]) && o["proxy"]?["later"] == 7 && o["proxy"]?["title"] == "x" && o["notify"] == false)
        #expect(try await !ConfigStore(url: u).value.notify)
    }
    @Test func aWrongValueIsRefusedAndTheFileStays() throws {
        for bad in [#"{"macTitle":"Mini"}"#, #"{"macID":"mini","macTitle":"Mini","setupDone":"false"}"#, #"{"macID":"mini","macTitle":"Mini","setupDone":null}"#, #"{"macID":"mini","macTitle":"Mini","proxy":{"localPort":"x"}}"#, "[]"] {
            let (d, u) = try file(bad); defer { try? FileManager.default.removeItem(at: d) }
            #expect(throws: Failure.self, "\(bad)") { try ConfigStore(url: u) }; #expect(try Data(contentsOf: u) == Data(bad.utf8))
        }
    }
    // MARK: Names of added Claude folders
    /// The file as dffaa77 wrote it. The names below are the ones that version used, worked out apart from this code.
    @Test func addedFoldersKeepTheNamesOfTheInstalledVersion() async throws {
        let (d, u) = try file(#"{"macID":"mini","macTitle":"Mini","peers":[],"extraClaudeConfigDirs":["/x/Work","/y/Work","/Users/me/.claude-studio"],"libraryRootID":null}"#); defer { try? FileManager.default.removeItem(at: d) }
        let c = try ConfigStore(url: u), v = await c.value, f = v.claudeFolders
        #expect(f.map(\.path) == ["/x/Work", "/y/Work", "/Users/me/.claude-studio"])
        #expect(f.map(\.names.storage) == ["87094fa5b4", "cf9680a9ed", "6f39348d24"] && f.map(\.names.backup) == f.map(\.names.storage))
        // The first goes: the second keeps its name, also after a restart. Then another Work comes, and it gets one of its own.
        _ = try await c.update { $0.extraClaudeConfigDirs = ["/y/Work"] }; #expect(try await ConfigStore(url: u).value.claudeFolders.map(\.names) == [f[1].names])
        _ = try await c.update { $0.extraClaudeConfigDirs = ["/z/Work", "/y/Work", "/x/Work"] }; let now = await c.value.claudeFolders
        #expect(now[1].names == f[1].names && now[2].names == f[0].names && Set(now.map(\.names.storage)).count == 3 && Set(now.map(\.names.backup)).count == 3)
    }
    @Test func oneFolderWrittenTwiceIsOneFolder() throws {
        var c = Config(macID: "m", macTitle: "M"); c.extraClaudeConfigDirs = ["/x/Work", "/x/./Work/", "/x/a/../Work", "/X/work", "/x/工作"]; c.nameFolders()
        #expect(c.claudeFolders.map(\.path) == ["/x/Work", "/x/工作"] && Set(c.claudeFolders.map(\.names.storage)).count == 2)
        c.extraClaudeConfigDirs = []; c.nameFolders(); #expect(c.claudeFolders.isEmpty && c.folderNames?.count == 2)
    }
    // MARK: Going back to the installed version
    /// The installed version reads what this one saves, and writes it back without the settings it does not know. They return with this version.
    @Test func goingBackAVersionAndReturningLosesNothing() async throws {
        let d = try folder(), u = d.appending(path: "config.json"); defer { try? FileManager.default.removeItem(at: d) }; let end = Date(timeIntervalSince1970: 1_790_000_000)
        var c: ConfigStore? = try ConfigStore(url: u)
        let new = try await c!.update { v in
            var k = AwakeKept(); k.settings.battery = 35; k.rulesPaused = true; v.awake = k; v.terminal = "ghostty"; v.awakeMode = .timed; v.awakeUntil = end; v.notify = true; v.extraClaudeConfigDirs = ["/x/Work", "/y/Work"]
            v.peers = [PeerSpec(id: "mini", title: "Mini", hosts: ["mini"], uuid: "U-1"), PeerSpec(id: "air", title: "Air", hosts: ["air"], uuid: "U-2")]; v.proxy.kind = "ssh"; v.proxy.by = "apps"; v.proxy.apps = ["codex"]
        }
        let read = try Wire.decoder().decode(Old.Config.self, from: Data(contentsOf: u)); #expect(read.peers.map(\.id) == ["mini", "air"] && read.awakeMode == .timed && read.awakeUntil == end && read.proxy.kind == "ssh" && read.extraClaudeConfigDirs.count == 2)
        c = nil; let mine = try Data(contentsOf: u); #expect(try await ConfigStore(url: u).value.awake == new.awake); #expect(try Data(contentsOf: u) == mine)      // opening it changes nothing
        try Old.change(u) { $0.notify = false; $0.awakeMode = .auto; $0.awakeUntil = nil; $0.peers[1].hosts = ["other"]; $0.proxy.title = "Home"; $0.extraClaudeConfigDirs = ["/y/Work"] }
        #expect(try !String(contentsOf: u, encoding: .utf8).contains("ghostty"))
        for _ in 0..<2 {
            let v = try await ConfigStore(url: u).value
            #expect(v.awake == new.awake && v.terminal == "ghostty" && v.proxy.by == "apps" && v.proxy.apps == ["codex"] && v.peers[0].uuid == "U-1" && v.claudeFolders.map(\.names) == [new.claudeFolders[1].names])
            #expect(!v.notify && v.awakeMode == .auto && v.awakeUntil == nil && v.proxy.title == "Home" && v.peers[1].uuid == nil)       // what was changed there stays changed
        }
        // Something taken away here does not come back from beside the file.
        c = try ConfigStore(url: u); _ = try await c!.update { $0.awake = nil; $0.terminal = nil }; c = nil; #expect(try await ConfigStore(url: u).value.awake == nil)
        try Old.change(u) { $0.notify = true }; let v = try await ConfigStore(url: u).value; #expect(v.awake == nil && v.terminal == nil && v.notify && v.peers[0].uuid == "U-1")
        #expect(try FileManager.default.attributesOfItem(atPath: d.appending(path: "config.later.json").path)[.posixPermissions] as? Int == 0o600)
    }
    /// The copy beside it is only a copy. Damaged, or from a save that failed, it changes nothing.
    @Test func theCopyBesideTheSettingsNeverWins() async throws {
        let d = try folder(), u = d.appending(path: "config.json"), copy = d.appending(path: "config.later.json"); defer { try? FileManager.default.removeItem(at: d) }
        let c = try ConfigStore(url: u); _ = try await c.update { $0.terminal = "one" }; let bytes = try Data(contentsOf: u), first = try Data(contentsOf: copy)
        _ = try await c.update { $0.terminal = nil }; let beside = try Data(contentsOf: copy); try bytes.write(to: u); #expect(try await ConfigStore(url: u).value.terminal == "one")      // cut off between the two writes
        try beside.write(to: copy); try first.write(to: copy); #expect(try await ConfigStore(url: u).value.terminal == "one")
        try Data("{".utf8).write(to: copy); try Old.change(u) { $0.notify = true }; #expect(try await ConfigStore(url: u).value.notify)
    }
    // MARK: Space to keep free
    @Test func aDriveMinimumThatDoesNotFitNeverReachesTheHelper() async throws {
        let (d, u) = try file(#"{"macID":"mini","macTitle":"Mini","defaultKeepFreeGB":10000000000,"driveLabels":{"a":{"label":"A","keepFreeGB":1e300,"by":"owner","at":"2026-12-26T09:00:00Z"},"b":{"label":"B","keepFreeGB":-1,"by":"owner","at":"2026-12-26T09:00:00Z"},"c":{"label":"C","keepFreeGB":1.5,"by":"owner","at":"2026-12-26T09:00:00Z"}}}"#); defer { try? FileManager.default.removeItem(at: d) }
        let c = try ConfigStore(url: u), v = await c.value
        #expect(v.defaultKeepFreeGB == 100_000 && v.driveLabels["a"]?.keepFreeGB == 100_000 && v.driveLabels["b"]?.keepFreeGB == 0 && v.driveLabels["c"]?.keepFreeGB == 1.5)
        for bad in [-1, 1e10, Double.nan] { await #expect(throws: Failure.self) { try await c.update { $0.defaultKeepFreeGB = bad } }; await #expect(throws: Failure.self) { try await c.update { $0.driveLabels["a"]?.keepFreeGB = bad } } }
        #expect(await c.value.defaultKeepFreeGB == 100_000); _ = try await c.update { $0.defaultKeepFreeGB = 1.5 }; #expect(try await ConfigStore(url: u).value.defaultKeepFreeGB == 1.5)
    }
    // MARK: This Mac's id
    @Test func aMacWithNoLatinLettersInItsNameStillGetsAnID() async throws {
        for n in ["東京", "!!!", String(repeating: "a", count: 41)] {
            let d = try folder(), u = d.appending(path: "config.json"); defer { try? FileManager.default.removeItem(at: d) }
            let id = try await ConfigStore(url: u, title: n).value.macID; #expect(id.hasPrefix("mac-") && id.count == 12 && Text.slug(id) == id)
            // Renamed before any setting was changed: the same id after a restart.
            #expect(try await ConfigStore(url: u, title: "Another name").value.macID == id)
        }
        let (d, u) = try file(#"{"macID":"","macTitle":"東京"}"#); defer { try? FileManager.default.removeItem(at: d) }
        let id = try await ConfigStore(url: u).value.macID; #expect(!id.isEmpty); #expect(try await ConfigStore(url: u).value.macID == id)
        let (e, w) = try file(#"{"macID":"studio","macTitle":"東京"}"#); defer { try? FileManager.default.removeItem(at: e) }; #expect(try await ConfigStore(url: w).value.macID == "studio")
    }
    @Test func aSaveThatFailsAtAnyStepLeavesTheOldFileAndValue() async throws {
        let d = try folder(), u = d.appending(path: "config.json"); defer { try? FileManager.default.removeItem(at: d) }
        let c = try ConfigStore(url: u), bytes = try Data(contentsOf: u)
        for s in WholeFile.Step.allCases {
            await #expect(throws: Failure.self) { try await WholeFile.$breaks.withValue(s) { try await c.update { $0.notify = true } } }
            #expect(await !c.value.notify); #expect(try Data(contentsOf: u) == bytes); #expect(try FileManager.default.contentsOfDirectory(atPath: d.path).sorted() == ["config.json", "config.later.json"])
        }
        _ = try await c.update { $0.notify = false }; #expect(try FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? Int == 0o600)
    }
}
