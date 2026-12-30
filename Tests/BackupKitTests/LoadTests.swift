import Foundation
import HelperCore
import Testing
@testable import BackupKit

/// A Mac full of working agents stands at a high load for hours. That slows saving down and never stops it.
@Suite struct LoadTests {
    @Test(arguments: ["asked", "schedule"], ["light", "core", "all"]) func aLoadedMacStillSavesEveryChat(_ why: String, _ level: String) async throws {
        let r = try await CopyRig(); try await r.on(["history.level": .string(level)])
        for i in 1...5 { try r.write(".claude/projects/-work-film/s\(i).jsonl", CopyRig.said("chat \(i)")) }
        let e = CopiesEngine(context: HelperContext(config: r.config, db: r.db), home: r.home, base: r.base, now: { [r] in r.clock }, writer: r.writer, isBusy: { true }, answers: r.answers), began = Date()
        let s = await e.run(why); #expect(quiet(s), "\(s.waitingFor?.text ?? "") \(s.problems)"); #expect(s.counts.versions == 5)
        if level != "light" { let o = try #require(s.originals); #expect(o.waitingFor == nil); #expect(o.tools.first { $0.saved > 0 }?.saved == 5, "\(o.tools)") }
        if why == "asked" { #expect(Date().timeIntervalSince(began) < 45, "it does not stand still first") }        // by itself it runs at the lowest priority, and a Mac that really is busy lets it wait
    }
    /// Too hot: only what a person asked for, and what Claude Code may soon delete, is still saved. The words say why.
    @Test(arguments: ["light", "core"]) func aMacThatIsTooHotWaitsAndSaysSo(_ level: String) async throws {
        let r = try await CopyRig(); try await r.on(["history.level": .string(level)]); let old = ".claude/projects/-work-film/old.jsonl"
        try r.write(r.chat, CopyRig.said("new")); let u = try r.write(old, CopyRig.said("old")); r.clock = Date(); try FileManager.default.setAttributes([.modificationDate: r.clock.addingTimeInterval(-20 * 86400)], ofItemAtPath: u.path)
        let e = CopiesEngine(context: HelperContext(config: r.config, db: r.db), home: r.home, base: r.base, now: { [r] in r.clock }, writer: r.writer, isBusy: { false }, isHot: { true }, answers: r.answers)
        let s = await e.run("schedule"); #expect(s.waitingFor == HistoryWait("heat", "Waiting for this Mac to cool down.")); #expect(s.problems.isEmpty && s.failed, "it is tried again by itself"); #expect(try await r.copies().map(\.name).allSatisfy { $0.contains("old") }); #expect(try await r.copies().count == 1)
        if level == "core" { #expect(s.originals?.waitingFor == "heat"); #expect(s.originals?.tools.first { $0.saved > 0 }?.saved == 1) }
        let t = await e.run("asked"); #expect(quiet(t), "\(t)"); #expect(t.counts.versions == 2)
    }
    /// Half of the time is rest, and no more, however small the pieces are. On a quiet Mac there is none.
    @Test func aRestIsShortAndSeldom() {
        func took(_ busy: Bool) -> Double { let t = ContinuousClock().measure { for _ in 0..<200_000 { Pace.rest { busy } } }; return Double(t.components.seconds) + Double(t.components.attoseconds) / 1e18 }
        #expect(took(false) < 5); #expect(took(true) < 10)
    }
    /// Waiting for a share is no work, so a busy Mac still sends a few files there at a time.
    @Test func aShareGetsMoreAtOnce() {
        func n(_ k: StorageRoot.Kind?, _ busy: Bool, _ hot: Bool = false) -> Int { Pace.lanes(k, isBusy: busy, isHot: hot, usual: 3) }
        #expect(n(.network, false) == 8 && n(.network, true) == 4 && n(.network, false, true) == 1); #expect(n(.external, false) == 3 && n(.external, true) == 1 && n(nil, true) == 1)
    }
    /// A picture stands in a chat as one word of millions of letters, with a sign between them now and then. Looking for its end again at each sign took minutes for one chat.
    @Test func aPictureAsTextIsReadOnce() {
        let word = "QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVphYmNkZWZnaGlqa2xtbm9wcXJzdHV2d3h5ej/", secret = CopyRig.secrets[2], big = String(repeating: word, count: 45_000), t = "see " + big + " password: \(secret) and\n" + big + "\nend password: \(secret)"
        var out = ""; let took = ContinuousClock().measure { out = Redact.text(t) }; #expect(took < .seconds(40), "\(took)"); #expect(!out.contains(secret) && out.contains(Redact.mark) && out.hasPrefix("see QUJD") && out.contains("\nend password"))
    }
    /// The small copies fit and the readable files do not. It says that the drive is full, and which one, and what still fits is saved.
    @Test(arguments: ["core", "all"]) func aDriveTooFullForTheReadableFilesSaysSo(_ level: String) async throws {
        let r = try await CopyRig(); try await r.on(["history.level": .string(level)]); for i in 0..<6 { try r.write(".claude/projects/-work-film/s\(i).jsonl", String(repeating: CopyRig.said("the same words \(i)"), count: 2000)) }
        let room = KeptTests.Room(); room.value = 100_000; try await r.config.update { $0.defaultKeepFreeGB = 0 }; let e = r.engine(free: { $0.path.contains("/history") ? 1_000_000_000_000 : room.value }), s = await e.run("asked"), more: Int64 = level == "all" ? 2_000_000_000 : 1_000_000          // a clone takes no room, but leaves the Mac a gigabyte
        #expect(s.waitingFor?.what == "space" && s.waitingFor?.text.contains("“SSD”") == true && s.failed && s.counts.items == 6, "\(s)"); #expect(s.place?.freeBytes == 100_000)
        // Room for two of them at a time: all of them go, a few at once.
        room.value = more; r.clock += 60; let t = await e.run("asked"); #expect(quiet(t) && t.originals?.tools.first { $0.id == "claude" }?.saved == 6, "\(t)"); #expect(t.place?.freeBytes == more)
    }
    /// Whatever it was just doing with the drive, it says that the drive is away, and it is whole when the drive is back.
    @Test(arguments: 1...14) func aDrivePulledAtAnyMomentIsSaidToBeAway(_ n: Int) async throws {
        let r = try await CopyRig(), off = r.top.appending(path: "off"); try await r.on(["history.level": "core"]); for i in 0..<6 { try r.write(".claude/projects/-work-film/s\(i).jsonl", CopyRig.said("chat \(i)")) }; if n % 2 == 0 { #expect(quiet(await r.engine().run("asked"))); r.clock += 60; for i in 6..<12 { try r.write(".claude/projects/-work-film/s\(i).jsonl", CopyRig.said("chat \(i)")) } }
        let left = KeptTests.Room(); left.value = Int64(n); let s = await r.engine(free: { [place = r.place] _ in left.value -= 1; if left.value == 0 { try? FileManager.default.moveItem(at: place, to: off) }; return 1_000_000_000_000 }).run("asked"); guard left.value <= 0 else { #expect(quiet(s)); return }
        #expect(s.waitingFor?.what == "drive" || quiet(s) || s.originals?.waitingFor == "away", "\(n): \(s)"); #expect(!s.problems.contains { $0.text.hasPrefix("Saving stopped") }, "\(n): \(s.problems)"); #expect(!FileManager.default.fileExists(atPath: r.place.path))
        try FileManager.default.moveItem(at: off, to: r.place); r.clock += 60; let t = await r.engine().run("asked"); #expect(quiet(t) && t.counts.waiting == 0 && t.originals?.tools.first { $0.id == "claude" }?.saved == (n % 2 == 0 ? 12 : 6), "\(n): \(t)")
    }
}
