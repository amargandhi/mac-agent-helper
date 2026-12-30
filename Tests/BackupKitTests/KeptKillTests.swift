import Darwin
import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// The helper is really killed in the middle, by the signal nothing can catch, and another one goes on. Made-up homes only.
@Suite(.serialized) struct KeptKillTests {
    static let name = "KEPT_KILL_TOP"
    /// The Mac as the child finds it, and the moment its process ends.
    static func guest() throws -> CopyRig {
        let e = ProcessInfo.processInfo.environment, v = (e[name] ?? "").split(separator: "|").map(String.init); let r = try CopyRig(at: URL(fileURLWithPath: v[0])); r.clock = Date(timeIntervalSince1970: Double(v[1])!)
        let ms = UInt32(v[2])!; Thread.detachNewThread { usleep(ms * 1000); kill(getpid(), SIGKILL) }; return r
    }
    /// The signal can arrive a moment after the call, and until then nothing else may end the process.
    static func end() -> Never { kill(getpid(), SIGKILL); while true { pause() } }
    func tell(_ r: CopyRig, _ ms: Int) { r.clock += 60; setenv(Self.name, "\(r.top.path)|\(r.clock.timeIntervalSince1970)|\(ms)", 1) }
    let k = KeptTests()
    func rig(_ level: String) async throws -> CopyRig { let r = try await k.rig(level); for n in 0..<400 { try r.write(".claude/projects/-work-film/m\(n).jsonl", CopyRig.said("chat \(n) " + String(repeating: "x", count: 4000))) }; #expect(quiet(await r.engine().run("asked"))); return r }
    static let after = [30, 80, 150, 250, 400, 600, 900, 1300]

    @Test(arguments: ["light", "all"]) func movingGoesOn(_ level: String) async throws {
        let r = try await rig(level), was = k.tree(r.place), n = try await r.copies().count; try await r.choose(["history.place": "hdd"]); var cut = 0
        for ms in Self.after { tell(r, ms)
            await #expect(processExitsWith: .signal(SIGKILL)) { let r = try KeptKillTests.guest(); _ = await r.engine().run("asked"); KeptKillTests.end() }; let s = await r.engine().status(), arrived = Int(try await r.db.run("SELECT (SELECT COUNT(*) FROM copies_version WHERE place='hdd' AND waiting=0)+(SELECT COUNT(*) FROM originals_file WHERE place='hdd') AS n").first?["n"]?.int ?? 0); if s.place?.id == "ssd" { cut += 1 }; print("killed after \(ms) ms: \(arrived) had arrived, in use: \(s.place?.id ?? "")") }
        r.clock += 60; let st = await r.engine().run("asked"); print("killed while moving, \(level): \(cut) of \(Self.after.count) before the place had changed"); #expect(st.place?.id == "hdd" && st.move == nil); #expect(quiet(st)); #expect(k.tree(r.place) == was); #expect(try await r.copies("hdd").count == n)
        if level == "all" { #expect(k.tree(k.second(r).appending(path: "originals")) == k.tree(r.place.appending(path: "originals"))) }; #expect(try await r.db.run("PRAGMA integrity_check").first?["integrity_check"]?.string == "ok")
        for c in try await r.copies("hdd") { _ = try r.text(c, k.second(r).appending(path: "history/pro")) }
    }
    @Test func clearingAndPuttingBackGoOn() async throws {
        for ms in Self.after {
            let r = try await rig("all"), was = k.tree(r.place.appending(path: "originals")), n = try await r.copies().count; tell(r, ms)
            await #expect(processExitsWith: .signal(SIGKILL)) { let r = try KeptKillTests.guest(), e = r.engine(); var c = ClearChoice(); c.everything = true; if let p = try? await e.clearPlan(c) { _ = try? await e.clear(c, mark: p.mark, now: false) }; KeptKillTests.end() }
            r.clock += 60; await r.engine().tidyCleared(); let all = await r.engine().cleared()
            guard let one = all.first else { #expect(k.tree(r.place.appending(path: "originals")) == was, "\(ms)"); continue }                     // killed before it was written down: nothing has moved
            #expect(all.count == 1 && one.state == "held" && one.stayed == 0, "\(ms) \(one.state)"); #expect(k.tree(r.place.appending(path: "originals")).isEmpty); #expect(try await r.copies().isEmpty); #expect(k.tree(r.place.appending(path: "history/pro/parts")).isEmpty); tell(r, ms)
            await #expect(processExitsWith: .signal(SIGKILL)) { let r = try KeptKillTests.guest(), e = r.engine(); if let x = await e.cleared().first { _ = try? await e.putBack(x.id) }; KeptKillTests.end() }
            r.clock += 60; let e = r.engine(); await e.tidyCleared(); if let x = await e.cleared().first { #expect(x.state == "held"); _ = try await e.putBack(x.id) }
            #expect(await e.cleared().isEmpty); #expect(k.tree(r.place.appending(path: "originals")) == was, "\(ms)"); #expect(try await r.copies().count == n); for c in try await r.copies() { _ = try r.text(c) }
        }
    }
    @Test func deletingGoesOn() async throws {
        for ms in Self.after {
            let r = try await rig("all"), e = r.engine(), c = k.choice { $0.everything = true }; _ = try await e.clear(c, mark: try await e.clearPlan(c).mark, now: false); tell(r, ms)
            await #expect(processExitsWith: .signal(SIGKILL)) { let r = try KeptKillTests.guest(), e = r.engine(); if let x = await e.cleared().first { _ = try? await e.deleteNow(x.id) }; KeptKillTests.end() }
            r.clock += 60; await e.tidyCleared(); if let x = await e.cleared().first { #expect(x.state == "held"); _ = try await e.deleteNow(x.id) }; #expect(await e.cleared().isEmpty); #expect(!FileManager.default.fileExists(atPath: r.place.appending(path: "originals/pro/.deleted").path)); #expect(k.tree(r.home).count >= 400)
        }
    }
}
