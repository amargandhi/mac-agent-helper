import Foundation
import HelperCore
import IOKit.pwr_mgt
import Synchronization
import Testing
@testable import PowerKit

struct AwakeWorkTests {
    @Test func oldSettingsStayTheSame() throws {
        let old = Data(#"{"battery":20,"display":false,"duration":3600,"low_power":false,"notify":false,"shortcuts":{}}"#.utf8)
        let s = try Wire.decoder().decode(AwakeSettings.self, from: old)
        #expect(s == AwakeSettings()); #expect(try Wire.encoder().encode(s) == old)
        #expect(s.after == 600 && s.answer == 3600 && s.quiet == 14400)
        #expect(s.commands && s.builds && s.remote && s.strong); #expect(s.mainsOnly == false && s.disks == false)
        var changed = s; changed.mainsOnly = true; changed.strong = false; changed.answer = 0
        let value = Wire.value(changed)
        #expect(value["mains_only"] == true); #expect(value["strong"] == false); #expect(value["answer"] == 0)
        #expect(try Wire.decode(AwakeSettings.self, from: value) == changed)
    }
    @Test func workIsNamedInOrderAndOnlyCommandsCountForTheirAgent() {
        var m = Made()
        let t = m.now, remote = AwakeWork(kind: .remote, since: t), build = AwakeWork(kind: .build, since: t)
        let command = AwakeWork(kind: .command, tool: "claude", since: t), answer = AwakeWork(kind: .answer, tool: "codex", since: t)
        m.logic.feed(["codex"], readAt: t, work: [command, remote, build])
        #expect(m.step().reasons.first?.said == Said("awake.work.agents", .text("Codex")))
        m.pass(1); m.logic.feed([], readAt: m.now, work: [command, remote, build, answer])
        #expect(m.step().reasons.first?.title == "A command from another Mac")
        m.kept.settings.remote = false; #expect(m.step().reasons.first?.said == Said("awake.work.build"))
        m.kept.settings.builds = false; #expect(m.step().reasons.first?.title == "A command Claude Code left running")
        m.pass(600); m.logic.feed([], readAt: m.now, work: [command, answer])
        m.rule("agent:claude"); m.rule("agent:codex")
        #expect(m.step().rules.map(\.state) == [.active, .waiting])
        m.kept.settings.commands = false; #expect(m.step().reasons.map(\.title) == ["Codex is waiting for your answer"])
        m.kept.settings.answer = 0; #expect(m.step().wants.isEmpty)
    }
    @Test(arguments: [AwakeWork.Kind.command, .remote, .build])
    func quietHasACapButBusyHasNone(_ kind: AwakeWork.Kind) {
        var m = Made(); m.kept.settings.quiet = 600
        var job = AwakeWork(kind: kind, since: m.now - 599)
        m.logic.feed([], readAt: m.now, work: [job]); #expect(m.step().next == m.now + 1)
        m.pass(1); m.logic.feed([], readAt: m.now, work: [job]); #expect(m.step().wants.isEmpty)
        job.busy = true; m.pass(50000); m.logic.feed([], readAt: m.now, work: [job]); #expect(m.step().wants.map(\.id) == ["auto"])
        m.pass(1); m.logic.feed([], readAt: m.now); #expect(m.step().reasons.first?.title == "Work just finished")
    }
    @Test func aQuietJobDoesNotBorrowAnotherJobsBusyTime() {
        var signs = WorkSigns()
        let now = Date()
        let quiet = AwakeWork(kind: .build, since: now - 50000)
        var busy = AwakeWork(kind: .build, name: "swift", since: now - 40000, busy: true)
        signs.feed([], at: now, work: [quiet, busy], complete: true)
        busy.name = "clang"
        busy.busy = false
        signs.feed([], at: now + 5, work: [quiet, busy], complete: true)
        #expect(signs.count(now + 5).live == [busy])
        #expect(signs.count(now + 600).all.isEmpty)
    }
    @Test func oneOldQuietJobDoesNotHideANewerOne() {
        var m = Made()
        m.logic.feed([], readAt: m.now, work: [.init(kind: .remote, since: m.now), .init(kind: .remote, since: m.now - 50000)])
        #expect(m.step().reasons.first?.said == Said("awake.work.remote"))
    }
    @Test func waitingStartsWhenSeenAndResetsAfterABreak() {
        var m = Made(); m.kept.settings.answer = 90
        func look() { m.logic.feed([], readAt: m.now, work: [.init(kind: .answer, tool: "claude", since: m.now - 5000)]) }
        look(); #expect(m.step().next == m.now + 90)
        m.pass(89); look(); #expect(m.step().reasons.first?.title == "Claude Code is waiting for your answer")
        m.pass(1); look(); #expect(m.step().wants.isEmpty)
        m.pass(1); m.logic.feed([], readAt: m.now); m.pass(1); look(); #expect(m.step().wants.count == 1)
    }
    @Test func theLastGoodLookDecidesWhenToLetGo() {
        var m = Made(); m.kept.settings.after = 60
        let t = m.now; m.logic.feed(["codex"], readAt: t); m.pass(30); m.logic.feed([], readAt: m.now)
        let reason = m.step().reasons.first
        #expect(reason?.title == "Codex just finished"); #expect(reason?.until == t + 60)
        m.pass(1799); m.logic.feed([], readAt: t + 30); #expect(m.step().wants.count == 1)
        m.pass(1); #expect(m.step().wants.isEmpty)
        m.logic.feed(["codex"], readAt: m.now); m.pass(61); m.logic.feed([], readAt: m.now); #expect(m.step().wants.isEmpty)
    }
    @Test func aPartialLookCanAddWorkWithoutDeclaringAnAgentIdle() {
        var m = Made(); m.logic.feed(["codex"], readAt: m.now)
        m.pass(700); m.logic.feed([], readAt: m.now, work: [.init(kind: .remote, since: m.now)], complete: false)
        #expect(m.step().reasons.first?.title == "Codex working")
        m.pass(1); m.logic.feed([], readAt: m.now, work: [.init(kind: .remote, since: m.now)])
        #expect(m.step().reasons.first?.title == "A command from another Mac")
    }
    @Test func mainsOnlyRequiresKnownPowerOnALaptop() {
        var m = Made(); m.mode = .on; m.kept.settings.mainsOnly = true
        for mains in [false, nil] as [Bool?] { m.world.power?.mains = mains; let o = m.step(); #expect(o.pause?.why == "mains"); #expect(o.wants.isEmpty) }
        m.world.power?.mains = true; #expect(m.step().wants.count == 1)
        m.world.power = .init(battery: false, mains: nil, charging: nil, percent: nil); #expect(m.step().wants.count == 1)
    }
    @Test func settingTheClockBackCannotExtendAFailedLook() {
        var m = Made(); m.logic.feed(["codex"], readAt: m.now)
        m.pass(-3600); m.logic.clockMoved(m.now)
        m.pass(1799); #expect(m.step().wants.count == 1)
        m.pass(1); #expect(m.step().wants.isEmpty)
    }
}

extension AwakeEngineTests {
    @Test func newSettingsCanEachBeUndone() async throws {
        let edits: [(String, JSONValue)] = [("after", 60), ("answer", 0), ("quiet", 43200), ("commands", false), ("remote", false), ("builds", false), ("strong", false), ("mains_only", true), ("disks", true)]
        for (key, value) in edits {
            let done = try await e.act(.set(key, value), by: owner), id = try #require(done.change)
            #expect(done.text.hasSuffix(".")); #expect(await e.report().changes.first?.id == id)
            #expect(PowerEngine.part("set." + key, await context.config.value) == value)
            _ = try await e.act(.undo(id), by: owner); #expect(await e.report().settings == AwakeSettings())
        }
        for (key, value) in [("after", 59), ("after", 7201), ("answer", -1), ("answer", 14401), ("quiet", 599), ("quiet", 43201), ("strong", 3)] as [(String, JSONValue)] {
            #expect(await code { _ = try await e.act(.set(key, value), by: owner) } == .usage)
        }
        #expect(await code { _ = try await e.act(.set("lid", true), by: owner) } == .ownerOnly)
        #expect(try await e.act(.mode(.auto), by: owner).text.contains("10 minutes"))
    }
    @Test func automaticIsSavedOnlyAtItsEndsAndOnlyForThisBoot() async throws {
        await e.feed(.init(working: ["codex"], readAt: .now, drives: nil, jobs: []))
        #expect(await e.mayRefuseSleep())
        let saved = try #require(try await context.db.get("power.automatic"))
        await e.feed(.init(working: ["claude"], readAt: .now, drives: nil, jobs: []))
        #expect(await e.report().mac); #expect(try await context.db.get("power.automatic") == saved)
        let again = PowerEngine(context, watch: FakeWatch())
        #expect(await again.report().mac)
        let reboot = PowerEngine(context, watch: FakeWatch(), boot: "another")
        #expect(await reboot.mayRefuseSleep() == false)
        try await e.setMode(.off, until: nil)
        #expect(await e.mayRefuseSleep() == false)
        let later = PowerEngine(context, watch: FakeWatch())
        try await later.setMode(.auto, until: nil); #expect(await later.report().mac == false)
    }
    @Test func wakeGivesTheNextLookTimeAndRecordsWork() async throws {
        let at = Date() - 4000, job = AwakeWork(kind: .remote, name: "privateProgram", since: at - 60)
        let time = Mutex(at)
        let e = PowerEngine(context, watch: watch, clock: { time.withLock { $0 } })
        await e.feed(.init(working: [], readAt: at, drives: nil, jobs: [], work: [job]))
        #expect(await e.mayRefuseSleep())
        await e.asleep(lid: false, asked: true, at: at)
        let sleep = try #require(await e.report().slept?.first)
        #expect(sleep.why == .idle && sleep.held && sleep.work == [job] && sleep.until == nil)
        let redacted = await e.report().redacted
        #expect(redacted.work?.first?.name == nil); #expect(redacted.slept?.first?.work.first?.name == nil)
        time.withLock { $0 += 3600 }
        await e.awoke(at: at + 3600)
        #expect(await e.mayRefuseSleep())
        let woke = try #require(await e.report().slept?.first); #expect(woke.until == at + 3600); #expect(woke.ran.map { $0 >= 0 && $0 < 60 } == true)
        var m = Made(); m.logic.feed(["codex"], readAt: m.now); m.pass(3600)
        m.logic.signs.woke(at: m.now); #expect(m.step().wants.count == 1)
        m.pass(1800); #expect(m.step().wants.isEmpty)
    }
    @Test func heatBeatsBatteryAndAnIdleQuestion() async throws {
        watch.w.heat = .serious; watch.w.power?.percent = 3; watch.w.power?.mains = false
        await e.asleep(lid: false, asked: true, at: .now)
        #expect(await e.report().slept?.first?.why == .heat)
    }
    @Test func onlyCurrentRisksAreShown() async throws {
        watch.w.lid = .init(closed: false, display: true, disabled: false)
        _ = try await e.act(.set("low_power", true), by: owner)
        _ = try await e.act(.set("battery", .null), by: owner)
        await e.feed(.init(working: [], readAt: .now, drives: nil, jobs: [], work: [.init(kind: .remote, since: .now - 30)]))
        let first = Set(await e.report().risks ?? [])
        #expect(first == ["heat", "sleep_menu", "logout", "quiet", "low_power"])
        watch.w.power?.mains = false; watch.w.lid?.disabled = true
        let next = Set(await e.report().risks ?? [])
        #expect(next == first.union(["battery_empty"]))
        try await e.setMode(.off, until: nil); #expect(await e.report().risks == [])
    }
    @Test func aRestartCannotFinishSomeEarlierSleep() async throws {
        let now = Date()
        await e.asleep(lid: true, asked: true, at: now)
        let again = PowerEngine(context, watch: FakeWatch())
        await again.awoke(at: now + 10)
        let row = try #require(await again.report().slept?.first)
        #expect(row.until == nil && row.work.isEmpty && row.held == false && row.why == .lid)
        #expect(await again.mayRefuseSleep() == false)
    }
    @Test func afterWorkIsHeldButNeverRecordedAsWork() async throws {
        let now = Date()
        await e.feed(.init(working: ["codex"], readAt: now - 5, drives: nil, jobs: []))
        await e.feed(.init(working: [], readAt: now, drives: nil, jobs: []))
        #expect(await e.mayRefuseSleep())
        await e.asleep(lid: false, asked: false, at: now)
        let row = try #require(await e.report().slept?.first)
        #expect(row.why == .chosen && row.work.isEmpty && row.held)
    }
    @Test func fiftySleepsKeptAndTenShownNewestFirst() async throws {
        let store = AwakeStore(db: context.db); try await store.prepare()
        let start = Date()
        for i in 0..<55 {
            try await store.save(AwakeSlept(id: String(i), at: start + Double(i), why: .chosen, work: [], held: false, mains: nil, percent: nil))
        }
        #expect(try await context.db.run("SELECT id FROM power_sleep").count == 50)
        #expect(await e.report().slept?.map(\.id) == (45...54).reversed().map { String($0) })
    }
    @Test func extraClaimsFollowPowerAndTheSystemClaimSurvives() async throws {
        func has(_ type: String) -> Bool { really(type).contains { $0.contains(tag) } }
        watch.w.lid = .init(closed: false, display: false, disabled: false)
        #expect(await e.mayRefuseSleep() == false)
        _ = try await e.act(.set("disks", true), by: owner)
        _ = try await e.act(start { $0.seconds = 600 }, by: owner)
        #expect(has(kIOPMAssertNetworkClientActive)); #expect(has(kIOPMAssertPreventDiskIdle)); #expect(mac)
        #expect(await e.report().risks?.contains("lid_mains") == true)
        watch.w.power?.mains = false; #expect(await e.mayRefuseSleep())
        #expect(has(kIOPMAssertNetworkClientActive) == false); #expect(has(kIOPMAssertPreventDiskIdle) == false); #expect(mac)
        let risks = await e.report().risks ?? []
        #expect(risks.contains("lid_battery") && risks.contains("battery"))
        watch.w.power?.percent = 20; #expect(await e.mayRefuseSleep() == false); #expect(await e.report().risks == [])
        await e.asleep(lid: false, asked: true, at: .now); #expect(await e.report().slept?.first?.why == .battery)
        await e.awoke(at: .now); watch.w.power?.mains = true
        _ = try await e.act(.set("strong", false), by: owner)
        #expect(has(kIOPMAssertNetworkClientActive) == false); #expect(mac)
    }
    /// The screen in the owner's words: dark while agents run, beside Always too.
    @Test(arguments: [AwakeMode.auto, .on]) func theScreenStaysOnWhileAgentsWorkAndGoesFiveMinutesAfter(_ mode: AwakeMode) {
        var m = Made(); m.mode = mode; m.kept.settings.screen = .work
        func lit() -> Bool { m.step().wants.contains(where: \.display) }
        #expect(!lit()); m.logic.feed(["claude"], readAt: m.now); #expect(lit())
        m.pass(290); m.logic.feed([], readAt: m.now); #expect(lit())
        m.pass(20); #expect(lit())                                                       // nobody has looked since: nothing is let go
        m.logic.feed([], readAt: m.now); let o = m.step(); #expect(!o.wants.contains(where: \.display) && o.wants.count == (mode == .on ? 2 : 1))      // the Mac itself stays awake
        m.pass(1); m.logic.feed([], readAt: m.now, work: [.init(kind: .command, tool: "claude", since: m.now - 60)]); #expect(!lit())       // a quiet server
        m.pass(1); m.logic.feed([], readAt: m.now, work: [.init(kind: .remote, since: m.now - 60, busy: true)]); #expect(lit())
        m.world.power?.mains = false; m.world.power?.percent = 15; #expect(!lit())          // the battery limit counts for the screen as well
    }
    @Test func theScreenHasThreeChoicesAndOlderVersionsKnowOne() async throws {
        for (v, want) in [("work", AwakeScreen.Want.work), ("on", .on), ("off", .off)] {
            _ = try await e.act(.set("screen", .string(v)), by: owner); let r = await e.report()
            #expect(r.screen == AwakeScreen(want: want, on: r.display, offAfter: 600)); #expect(r.settings.display == (want == .on))
        }
        _ = try await e.act(.set("screen", "work"), by: owner); let id = try await e.act(.set("display", true), by: owner).change
        #expect(await e.report().screen?.want == .on); _ = try await e.act(.undo(id), by: owner); #expect(await e.report().screen?.want == .work)
        #expect(await code { _ = try await e.act(.set("screen", "dim"), by: owner) } == .usage)
        var s = AwakeSettings(); #expect(!String(decoding: try JSONEncoder().encode(s), as: UTF8.self).contains("screen_work"))
        s.screen = .work; #expect(try JSONDecoder().decode(AwakeSettings.self, from: JSONEncoder().encode(s)).screen == .work)
    }
    @Test func screenActionsNeedAccessAndASessionAndLeaveHoldsAlone() async throws {
        for action in [AwakeAct.lock, .saver] {
            for agent in [codex, boss] { #expect(await code { _ = try await e.act(action, by: agent) } == .ownerOnly) }
            watch.screenSession = false; #expect(await code { _ = try await e.act(action, by: owner) } == .notMet)
        }
        #expect(watch.screenActions.isEmpty); watch.screenSession = true
        _ = try await e.act(start { $0.seconds = 600 }, by: owner)
        _ = try await e.act(.saver, by: owner); _ = try await e.act(.lock, by: owner)
        #expect(watch.screenActions == ["saver", "lock"]); #expect(mac)
    }
}
