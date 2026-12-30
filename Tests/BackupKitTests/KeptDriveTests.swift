import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// Real drives, as disk images made here and taken away again. Only where `~/AgentHelperBuild/kept-drives` says so, because each one takes a while.
@Suite(.serialized, .enabled(if: FileManager.default.fileExists(atPath: NSHomeDirectory() + "/AgentHelperBuild/kept-drives"))) struct KeptDriveTests {
    let t = KeptTests()
    final class Image: @unchecked Sendable {
        let file: URL, at: URL
        init(_ top: URL, _ fs: String, _ mb: Int) throws { let n = UUID().uuidString.prefix(6); file = top.appending(path: "d\(n).dmg"); at = top.appending(path: "m\(n)"); try FileManager.default.createDirectory(at: at, withIntermediateDirectories: true)
            try Self.run(["create", "-size", "\(mb)m", "-fs", fs, "-volname", "T\(n)", "-layout", "GPTSPUD", file.path]); try attach() }
        static func run(_ a: [String]) throws { let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); p.arguments = a + (a[0] == "create" ? ["-quiet"] : ["-quiet"]); try p.run(); p.waitUntilExit(); if p.terminationStatus != 0 { throw ArchiveError.unavailable } }
        func attach() throws { try Self.run(["attach", file.path, "-nobrowse", "-noautoopen", "-mountpoint", at.path]) }
        func pull() { try? Self.run(["detach", at.path, "-force"]) }
        deinit { pull() }
    }
    func same(_ a: [String: Data], _ b: [String: Data]) -> Bool { a == b }
    @Test(arguments: ["APFS", "Case-sensitive APFS", "ExFAT", "HFS+", "MS-DOS FAT32"]) func everyKindOfDriveThereAndBack(_ fs: String) async throws {
        let r = try await t.rig("all"), i = try Image(r.top, fs, 200), p = i.at.path; try await r.config.update { $0.roots.append(StorageRoot(id: "img", title: "IMG", kind: .local, driveID: nil, path: p)) }
        try r.write(".claude/projects/-work-film/s1/tool-results/注意 é.txt", "odd name"); let e = r.engine(); _ = await e.run("asked"); let was = t.tree(r.place.appending(path: "originals")), m = try await e.movePlan(to: "img"); print(fs, "plan", m.problem ?? "fine", m.files, m.seconds ?? -1)
        try await r.choose(["history.place": "img"]); r.clock += 60; let a = ContinuousClock.now, st = await e.run("asked"); print(fs, "moved in", ContinuousClock.now - a); #expect(st.place?.id == "img", "\(st.waitingFor?.text ?? "") \(st.problems.map(\.text))"); #expect(t.tree(i.at.appending(path: "originals")).mapKeys() == was.mapKeys())
        try r.append(r.chat, CopyRig.said("grew")); try r.write(KeptTests.two, CopyRig.said("short")); r.clock += 60; #expect(quiet(await e.run("asked"))); #expect(t.tree(i.at.appending(path: "originals/pro/claude/projects/-work-film"))["s1.jsonl"] == t.bytes(r.home.appending(path: r.chat)))
        let c = t.choice { $0.days = 30 }; let k = try await e.clear(c, mark: try await e.clearPlan(c).mark, now: false); #expect(k.state == "held", "\(fs)"); _ = try await e.putBack(k.id); #expect(t.tree(i.at).keys.contains { $0.hasSuffix("s0.jsonl") }); let d = t.choice { $0.what = [.older] }; _ = try await e.clear(d, mark: try await e.clearPlan(d).mark, now: true)
        let there = t.tree(i.at.appending(path: "originals")).mapKeys(); try await r.choose(["history.place": "hdd"]); r.clock += 60; let s2 = await e.run("asked"); #expect(s2.place?.id == "hdd", "\(s2.waitingFor?.text ?? "") \(s2.problems.map(\.text))"); #expect(t.tree(t.second(r).appending(path: "originals")).mapKeys() == there)
    }
    @Test func aFullDriveStopsCalmlyAndNothingChanges() async throws {
        let r = try await t.rig("all"), i = try Image(r.top, "APFS", 24), p = i.at.path; try await r.config.update { $0.roots.append(StorageRoot(id: "img", title: "IMG", kind: .local, driveID: nil, path: p)) }; for n in 0..<8 { var d = Data(count: 5_000_000); d.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }; try r.write(".claude/projects/-work-film/s1/tool-results/b\(n).txt", d) }
        let e = r.engine(); _ = await e.run("asked"); let was = t.tree(r.place); #expect(try await e.movePlan(to: "img").problem == "full"); try await r.choose(["history.place": "img"]); r.clock += 60; let st = await e.run("asked"); #expect(st.place?.id == "ssd" && st.move != nil && st.waitingFor?.what == "space", "\(st.waitingFor?.text ?? "") \(st.problems.map(\.text))"); #expect(t.tree(r.place) == was); #expect((freeBytes(i.at) ?? 0) >= 0)
        for n in t.tree(i.at.appending(path: "originals")) { #expect(n.value == was["originals/" + n.key]) }
    }
    @Test(arguments: [0.05, 0.2, 0.5, 1.0]) func pulledOutInTheMiddleAndPutBackIn(_ wait: Double) async throws {
        let r = try await t.rig("all"), i = try Image(r.top, "APFS", 400), p = i.at.path; try await r.config.update { $0.roots.append(StorageRoot(id: "img", title: "IMG", kind: .local, driveID: nil, path: p)) }; for n in 0..<600 { try r.write(".claude/projects/-work-film/s1/tool-results/b\(n).txt", String(repeating: "\(n) ", count: 20_000)) }
        let e = r.engine(); _ = await e.run("asked"); let was = t.tree(r.place.appending(path: "originals")); try await r.choose(["history.place": "img"]); r.clock += 60; let run = Task { await e.run("asked") }; try await Task.sleep(for: .seconds(wait)); i.pull(); let st = await run.value; print("pulled after \(wait): at \(st.place?.id ?? "") \(st.move?.done ?? -1) of \(st.move?.of ?? -1), \(st.waitingFor?.text ?? "")"); #expect(st.place?.id == "ssd" || st.move == nil); #expect(t.tree(r.place.appending(path: "originals")) == was)
        try i.attach(); r.clock += 60; let s2 = await r.engine().run("asked"); #expect(s2.place?.id == "img" && s2.move == nil, "\(s2.waitingFor?.text ?? "") \(s2.problems.map(\.text))"); #expect(t.tree(i.at.appending(path: "originals")) == was)
        // The same while clearing.
        let c = t.choice { $0.what = [.chats] }, q = try await e.clearPlan(c); let go = Task { try await e.clear(c, mark: q.mark, now: false) }; try await Task.sleep(for: .seconds(wait / 4)); i.pull(); let k = try? await go.value; try i.attach(); await e.tidyCleared(); print("clear pulled: \(k?.state ?? "refused")"); let left = await e.cleared(); #expect(left.allSatisfy { $0.state == "held" }); for l in left { _ = try await e.putBack(l.id) }; #expect(t.tree(i.at.appending(path: "originals")) == was)
    }
    @Test func twentyThousandSmallFiles() async throws {
        let r = try await t.rig("all"); for n in 0..<20_000 { try r.write(".claude/projects/-work-\(n % 200)/a\(n / 2000)/tool-results/f\(n).txt", "file \(n)") }; let e = r.engine(); let c = ContinuousClock(); var a = c.now; _ = await e.run("asked"); print("20,000: saved in \(c.now - a)"); let i = try Image(r.top, "APFS", 1200), p = i.at.path; try await r.config.update { $0.roots.append(StorageRoot(id: "img", title: "IMG", kind: .local, driveID: nil, path: p)) }
        a = c.now; let m = try await e.movePlan(to: "img"); print("plan in \(c.now - a): says \(m.seconds ?? -1) s for \(m.files) files"); try await r.choose(["history.place": "img"]); r.clock += 60; a = c.now; let st = await e.run("asked"); print("moved in \(c.now - a)"); #expect(st.place?.id == "img", "\(st.waitingFor?.text ?? "")"); a = c.now; _ = await e.run("asked"); print("nothing new in \(c.now - a)")
        let all = t.choice { $0.everything = true }; a = c.now; let q = try await e.clearPlan(all); print("clear plan in \(c.now - a)"); a = c.now; let k = try await e.clear(all, mark: q.mark, now: false); print("cleared in \(c.now - a)"); #expect(k.state == "held"); a = c.now; _ = try await e.putBack(k.id); print("put back in \(c.now - a)"); a = c.now; _ = try await e.clear(all, mark: try await e.clearPlan(all).mark, now: true); print("deleted in \(c.now - a)"); #expect(t.tree(i.at.appending(path: "originals")).isEmpty)
    }
}
private extension [String: Data] {
    /// Drives write accents in one of two ways.
    func mapKeys() -> [String: Data] { reduce(into: [:]) { $0[$1.key.precomposedStringWithCanonicalMapping] = $1.value } }
}
