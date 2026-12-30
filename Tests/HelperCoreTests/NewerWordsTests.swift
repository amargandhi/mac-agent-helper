import Foundation
import HelperCore
import Testing

@Test func newerWordsLeaveTheRestOfTheMacReadable() throws {
    func drive(_ id: String, _ kind: DriveInfo.Kind) -> DriveInfo { .init(id: id, name: id, kind: kind, mountPath: nil, totalBytes: 10, freeBytes: 5, keepFreeBytes: 1) }
    func account(_ p: Provider) -> AccountUsage { .init(id: p.rawValue, provider: p, displayName: "Test", limits: .unknown("", source: "test")) }
    func store(_ id: String, _ tool: Provider, _ phase: StorePhase) -> StoreStatus {
        .init(spec: .init(id: id, tool: tool, title: id, path: "/test"), phase: phase, rootID: nil, resolvedPath: "/test", bytes: 0, files: 0, keptOriginal: nil, progress: nil, health: .ok, message: "")
    }
    let root = StorageRoot(id: "r", title: "Test", kind: .local, driveID: nil, path: "/test")
    let storage = StorageStatus(roots: [root], stores: [store("a", .claude, .original), store("b", .codex, .away), store("c", .codex, .original)])
    let mac = MacSnapshot(id: "m", title: "Mini", drives: [drive("a", .external), drive("b", .internal)],
        awake: .init(mode: .timed, modeUntil: nil, holds: [], otherHolders: [], awake: true, note: nil), storage: storage, accounts: [account(.claude), account(.codex)])
    func newer(_ v: some Encodable) throws -> Data {
        var s = String(decoding: try Wire.encoder().encode(v), as: UTF8.self)
        for word in ["external", "claude", "timed", "local", "away"] { s = s.replacingOccurrences(of: "\"\(word)\"", with: "\"new\"") }
        return Data(s.utf8)
    }
    let read = try Wire.decoder().decode(MacSnapshot.self, from: newer(mac))
    #expect(read.id == "m" && read.title == "Mini"); #expect(read.drives.map(\.id) == ["b"]); #expect(read.accounts.map(\.id) == ["codex"]); #expect(read.awake == nil)
    #expect(read.storage?.roots.isEmpty == true); #expect(read.storage?.stores.map(\.id) == ["c"])
    let missing = String(decoding: try Wire.encoder().encode(mac), as: UTF8.self).replacingOccurrences(of: #""kind":"external","#, with: "")
    #expect(throws: DecodingError.self) { try Wire.decoder().decode(MacSnapshot.self, from: Data(missing.utf8)) }
    var config = Config(macID: "m", macTitle: "Mini"); config.roots = [root]
    #expect(throws: DecodingError.self) { try Wire.decoder().decode(Config.self, from: newer(config)) }
}
