import Darwin
import Foundation
import IOKit.pwr_mgt
import Testing
import HelperCore
@testable import PowerKit

/// Real processes, real claims, `kill -9`. Nothing here changes a setting or lets this Mac sleep.
enum Killed {
    /// Where in a hold the helper dies. `moment`: some thousandths of a second after it began.
    enum Step: String, CaseIterable, Sendable { case taking, taken, renewing, renewed, releasing, released, moment1, moment4, moment9, moment20 }
    static let place = "AWAKE_KILL_FOLDER", at = "AWAKE_KILL_STEP"
    static func die(_ d: URL) { try? Data("\(now())".utf8).write(to: d.appending(path: "died")); kill(getpid(), SIGKILL); sleep(5) }
    static func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }
    static func context(_ d: URL) throws -> HelperContext { HelperContext(config: try ConfigStore(url: d.appending(path: "config.json")), db: try Database(path: d.appending(path: "t.sqlite").path)) }
    /// Does any program hold a claim with this in its name?
    static func held(_ tag: String) -> Bool {
        var raw: Unmanaged<CFDictionary>?; guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess, let all = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
        return all.values.contains { $0.contains { ($0[kIOPMAssertionLevelKey] as? Int ?? 0) > 0 && ($0[kIOPMAssertionNameKey] as? String)?.contains(tag) == true } }
    }
    /// The other program: holds for real and dies at the chosen step.
    static func child() async throws {
        let env = ProcessInfo.processInfo.environment, d = URL(fileURLWithPath: env[place]!), step = Step(rawValue: env[at]!)!, tag = d.lastPathComponent, count = Counter()
        var claims = MacClaims.real; let real = claims
        claims.make = { k, n, s in
            let turn = k == .system ? count.next() : 0
            if turn == 1 && step == .taking || turn == 2 && step == .renewing { die(d) }
            let r = real.make(k, n, s); if turn == 1 && step == .taken || turn == 2 && step == .renewed { die(d) }; return r
        }
        let ending = Counter(); claims.drop = { if step == .releasing, ending.now > 0 { die(d) }; real.drop($0); if step == .released, ending.now > 0 { die(d) } }
        let watch = HardWatch(claims), e = PowerEngine(try context(d), watch: watch, label: tag); _ = await e.report()
        if step.rawValue.hasPrefix("moment") { let ms = Int(step.rawValue.dropFirst(6))!; Thread.detachNewThread { usleep(useconds_t(ms * 1000)); die(d) } }
        var s = AwakeStart(); s.seconds = 100; let id = try await e.act(.start(s), by: Hard.owner).id!; _ = try await e.act(.extend(id, seconds: 600), by: Hard.owner)      // a longer time takes a new claim before it drops the old one
        if step.rawValue.hasPrefix("moment") { while true { _ = try await e.act(.extend(id, seconds: 60), by: Hard.owner) } }
        _ = ending.next(); _ = try await e.act(.end(id), by: Hard.owner)
    }
    final class Counter: @unchecked Sendable { private let l = NSLock(); private var n = 0; func next() -> Int { l.withLock { n += 1; return n } }; var now: Int { l.withLock { n } } }
}

@Suite(.serialized) struct AwakeKillTests {
    @Test(arguments: Killed.Step.allCases) func killedAnywhereItLosesNothingAndLeavesNothing(_ step: Killed.Step) async throws {
        let tag = "kill-\(UUID().uuidString.prefix(8))", d = FileManager.default.temporaryDirectory.appending(path: tag); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: d) }
        setenv(Killed.place, d.path, 1); setenv(Killed.at, step.rawValue, 1)
        // Looks at macOS all the time meanwhile, from a thread of its own.
        let last = Seen(), stop = Seen(); Thread.detachNewThread { while stop.value == 0 { let t = Killed.now(); if Killed.held(tag) { last.value = t }; usleep(2000) }; stop.value = 2 }
        await #expect(processExitsWith: .signal(SIGKILL)) { try await Killed.child() }
        let died = Double(String(decoding: (try? Data(contentsOf: d.appending(path: "died"))) ?? Data(), as: UTF8.self)), end = Killed.now() + 5
        while Killed.held(tag), Killed.now() < end { usleep(2000) }; #expect(!Killed.held(tag)); stop.value = 1; while stop.value != 2 { usleep(2000) }
        if last.value > 0, let died = try? #require(died) { print("KILLED \(step.rawValue): the claim was last seen \(Int((last.value - died) * 1000)) ms after kill -9"); #expect(last.value - died < 2) }
        // The next helper takes up what was saved, and only that.
        let context = try Killed.context(d), from = Killed.now(), e = PowerEngine(context, watch: FakeWatch(), label: tag), r = await e.report(); print("KILLED \(step.rawValue): held again \(Int((Killed.now() - from) * 1000)) ms after the next helper opened the database, \(r.reasons.count) requests")
        let rows = try await context.db.run("SELECT id FROM power_session").compactMap { $0["id"]?.string }; #expect(rows == r.reasons.map(\.id)); #expect(Killed.held(tag) == !rows.isEmpty); #expect(r.mac == !rows.isEmpty)
        switch step { case .taking, .taken, .renewing, .renewed: #expect(rows.count == 1); case .releasing, .released: #expect(rows.isEmpty); default: #expect(rows.count <= 1) }
        for id in rows { _ = try await e.act(.end(id), by: Hard.owner) }; #expect(!Killed.held(tag)); #expect(try await context.db.run("SELECT id FROM power_session").isEmpty)
    }
    /// What the helper does first of all, before it serves anybody: `status()`, with no feed and no round.
    @Test func theFirstQuestionAfterAStartTakesUpTheAutomaticHold() async throws {
        let tag = "first-\(UUID().uuidString.prefix(8))", d = FileManager.default.temporaryDirectory.appending(path: tag); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: d) }
        let context = try Killed.context(d)
        do { let old = PowerEngine(context, watch: FakeWatch(), label: tag); await old.feed(.init(working: ["codex"], readAt: .now, drives: nil, jobs: [])); _ = await old.status(); #expect(Killed.held(tag)) }
        let end = Date() + 5; while Killed.held(tag), Date() < end { try await Task.sleep(for: .milliseconds(10)) }; #expect(!Killed.held(tag))
        let new = PowerEngine(context, watch: FakeWatch(), label: tag), s = await new.status(); #expect(Killed.held(tag)); #expect(s.report?.reasons.map(\.id) == ["auto"])
    }
    /// As a person sees it: `pmset -g assertions` lists the claim, and no longer when it is let go.
    @Test func whatPmsetSays() async throws {
        let tag = "pmset-\(UUID().uuidString.prefix(8))"; func listed() throws -> Bool { let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); p.arguments = ["-g", "assertions"]; p.standardOutput = o; try p.run(); let t = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit(); return t.contains(tag) }
        var a: Assertion? = try Assertion(reason: tag, seconds: 60); #expect(a?.isLive == true); #expect(try listed()); a = nil; #expect(try !listed())
    }
    /// macOS counts the time itself, also when nobody lets go.
    @Test func macOSEndsAClaimThatNobodyRenews() async throws {
        let tag = "end-\(UUID().uuidString.prefix(8))", a = try Assertion(reason: tag, seconds: 2); #expect(Killed.held(tag)); let end = Date() + 8; while Killed.held(tag), Date() < end { try await Task.sleep(for: .milliseconds(20)) }; #expect(!Killed.held(tag)); #expect(!a.isLive)
    }
    /// All the threads that programs share are taken for good. Claims are renewed all the same.
    @Test func claimsGoOnWhenEveryThreadIsTaken() async {
        await #expect(processExitsWith: .success) {
            let h = try Hard(), mac = h.mac, a = h.helper(); await a.round(["codex"]); let settle = await a.besideNow(), gate = DispatchSemaphore(value: 0)
            for q in [DispatchQoS.QoSClass.background, .utility, .default, .userInitiated, .userInteractive] { for _ in 0..<80 { DispatchQueue.global(qos: q).async { gate.wait() } } }; for _ in 0..<64 { Task.detached { gate.wait() } }
            sleep(2); mac.needed = true; mac.passNow(1700, settle); exit(mac.bare == 0 && mac.mac ? 0 : 1)
        }
    }
}
private final class Seen: @unchecked Sendable { private let l = NSLock(); private var v = 0.0; var value: Double { get { l.withLock { v } } set { l.withLock { v = newValue } } } }
