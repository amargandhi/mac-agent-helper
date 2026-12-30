import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// A few of this Mac's own chats, to a real drive and back. Only where `~/AgentHelperBuild/kept-real` names a folder of ours to use. The tools' chats are copied first and never changed.
/// It prints counts, sizes and times, and never a name or a word. What it made is taken away again.
@Suite(.serialized, .enabled(if: FileManager.default.fileExists(atPath: NSHomeDirectory() + "/AgentHelperBuild/kept-real"))) struct KeptRealTests {
    let t = KeptTests()
    static func pick(_ home: URL) -> [(from: URL, to: String, bytes: Int)] {
        var out: [(URL, String, Int)] = [], sum = 0
        for (top, most) in [(".claude/projects", 60), (".codex/sessions", 15)] { var n = 0; let e = FileManager.default.enumerator(atPath: home.appending(path: top).path)
            while let p = e?.nextObject() as? String, n < most { guard p.hasSuffix(".jsonl") || p.contains("/tool-results/"), let s = (e?.fileAttributes?[.size] as? NSNumber)?.intValue, e?.fileAttributes?[.type] as? FileAttributeType == .typeRegular, s < 5_000_000, sum + s < 150_000_000 else { continue }; out.append((home.appending(path: top + "/" + p), top + "/" + p, s)); n += 1; sum += s } }
        return out
    }
    @Test func aFewRealChatsThereAndBack() async throws {
        let mark = NSHomeDirectory() + "/AgentHelperBuild/kept-real", folder = try String(contentsOfFile: mark, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), nas = URL(fileURLWithPath: folder); try #require(nas.lastPathComponent.hasPrefix("kept-test")); try #require(!FileManager.default.fileExists(atPath: folder))
        umask(0o077); try FileManager.default.createDirectory(at: nas, withIntermediateDirectories: false); defer { try? FileManager.default.removeItem(at: nas) }
        let r = try await CopyRig(); try await r.config.update { $0.roots.append(StorageRoot(id: "nas", title: "NAS", kind: .network, driveID: nil, path: folder)) }; r.clock = Date(); let files = Self.pick(FileManager.default.homeDirectoryForCurrentUser)
        for f in files { let to = r.home.appending(path: f.to); try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true); try FileManager.default.copyItem(at: f.from, to: to) }
        print("real: \(files.count) files, \(files.reduce(0) { $0 + $1.bytes } / 1_000_000) MB"); try #require(files.count > 10); let c = ContinuousClock(), e = r.engine()
        for l in ["core", "all"] { try await r.on(["history.level": .string(l)]); r.clock += 60; let a = c.now, st = await e.run("asked"); print("real: \(l) saved here in \(c.now - a), problems \(st.problems.count), \(l) takes \(t.tree(r.place.appending(path: l == "all" ? "originals" : l)).values.reduce(0) { $0 + $1.count } / 1_000_000) MB, small copies \(t.tree(r.place.appending(path: "history")).values.reduce(0) { $0 + $1.count } / 1_000_000) MB") }
        let was = t.tree(r.place.appending(path: "originals")), p = try await e.movePlan(to: "nas"); print("real: plan says \(p.files) files, \(p.bytes / 1_000_000) MB, \(p.seconds ?? -1) s, \(p.problem ?? "fine")"); try await r.choose(["history.place": "nas"]); r.clock += 60; var a = c.now; let st = await e.run("asked"); print("real: moved in \(c.now - a), problems \(st.problems.count)"); #expect(st.place?.id == "nas" && st.move == nil)
        let isSame = t.tree(nas.appending(path: "originals")) == was; #expect(isSame); let times = was.keys.allSatisfy { n in var x = stat(), y = stat(); return lstat(r.place.path + "/originals/" + n, &x) == 0 && lstat(nas.path + "/originals/" + n, &y) == 0 && x.st_mtimespec.tv_sec == y.st_mtimespec.tv_sec }; #expect(times)
        let all = t.choice { $0.everything = true }; a = c.now; let q = try await e.clearPlan(all); print("real: clear plan in \(c.now - a): \(q.goes.chats) chats, \(q.goes.files) files, \(q.goes.bytes / 1_000_000) MB, last \(q.last.chats), unknown \(q.unknown)"); a = c.now; let k = try await e.clear(all, mark: q.mark, now: false); print("real: set aside in \(c.now - a)"); #expect(k.state == "held" && k.stayed == 0); let isGone = t.tree(nas.appending(path: "originals")).isEmpty; #expect(isGone)
        a = c.now; let b = try await e.putBack(k.id); print("real: put back in \(c.now - a)"); #expect(b.state == "restored"); let isBack = t.tree(nas.appending(path: "originals")) == was; #expect(isBack); r.clock += 60; let s2 = await e.run("asked"); #expect(s2.problems.isEmpty)
        let q2 = try await e.clearPlan(all); a = c.now; let k2 = try await e.clear(all, mark: q2.mark, now: true); print("real: deleted for good in \(c.now - a)"); #expect(k2.state == "deleted"); let isEmpty = t.tree(nas.appending(path: "originals")).isEmpty && t.tree(nas.appending(path: "history/pro/parts")).isEmpty; #expect(isEmpty)
    }
}
