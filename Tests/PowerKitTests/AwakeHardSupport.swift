import Foundation
import IOKit.pwr_mgt
import Testing
import HelperCore
@testable import PowerKit

/// A made-up Mac. Its clock moves only when told. Its macOS counts claims down and drops them as the real one does, and it can refuse, forget and say nothing.
/// It adds up every second in which the Mac should have been kept awake and no claim did it.
final class FakeMac: @unchecked Sendable {
    struct Claim: Sendable { var owner: Int, id: UInt32, kind: Assertion.Kind, name: String, ends: Double }
    private let lock = NSRecursiveLock()
    private var up = 50_000.0, wall = 1_800_000_000.0, ids: UInt32 = 100, all: [UInt32: Claim] = [:], timers: [UInt64: (at: Double, owner: Int, f: @Sendable () -> Void)] = [:], lastTimer: UInt64 = 0, dead: Set<Int> = [], owners = 0
    private var _refuses: Set<Assertion.Kind> = [], _silent = false, _needed = false, _bare = 0.0, _longest = 0.0, _made = 0, _apps: [AwakeOther] = []
    var refuses: Set<Assertion.Kind> { get { lock.withLock { _refuses } } set { lock.withLock { _refuses = newValue } } }
    var silent: Bool { get { lock.withLock { _silent } } set { lock.withLock { _silent = newValue } } }      // macOS does not say what it holds
    var apps: [AwakeOther] { get { lock.withLock { _apps } } set { lock.withLock { _apps = newValue } } }
    /// While this is true every second without a claim counts in `bare`.
    var needed: Bool { get { lock.withLock { _needed } } set { lock.withLock { _needed = newValue } } }
    var bare: Double { lock.withLock { _bare } }; var longest: Double { lock.withLock { _longest } }; var made: Int { lock.withLock { _made } }
    var steady: Double { lock.withLock { up } }; var date: Date { Date(timeIntervalSince1970: lock.withLock { up + wall - 50_000 }) }
    var claims: [Claim] { lock.withLock { all.values.sorted { $0.id < $1.id } } }; var waiting: Int { lock.withLock { timers.count } }
    var mac: Bool { claims.contains { $0.kind == .system } }; var screen: Bool { claims.contains { $0.kind == .display } }
    func has(_ kind: Assertion.Kind, _ part: String = "") -> Bool { claims.contains { $0.kind == kind && (part.isEmpty || $0.name.contains(part)) } }
    /// Somebody sets the clock.
    func set(clock by: Double) { lock.withLock { wall += by } }
    /// macOS drops them all, as it can after a wake.
    func forget() { lock.withLock { all = [:] } }

    /// What one helper sees. It dies with `kill`, and macOS drops what it held.
    func helper() -> (n: Int, claims: MacClaims) {
        let n = lock.withLock { owners += 1; return owners }
        return (n, MacClaims(
            make: { [self] kind, name, s in lock.withLock {
                guard !dead.contains(n), !_refuses.contains(kind) else { return (kIOReturnNotPermitted, 0) }
                ids += 1; _made += 1; _longest = max(_longest, s); all[ids] = Claim(owner: n, id: ids, kind: kind, name: name, ends: up + s); return (kIOReturnSuccess, ids)
            } },
            drop: { [self] id in lock.withLock { all[id] = nil } },
            read: { [self] in lock.withLock {
                if _silent { return nil }
                let others = all.values.filter { $0.owner != n && ($0.kind == .system || $0.kind == .display) }.map { AwakeOther(name: "Helper \($0.owner)", pid: Int32($0.owner), display: $0.kind == .display) }
                return .init(mine: Set(all.values.filter { $0.owner == n }.map(\.id)), others: _apps + others)
            } },
            steady: { [self] in steady },
            after: { [self] s, f in lock.withLock { lastTimer += 1; if !dead.contains(n) { timers[lastTimer] = (up + max(0, s), n, f) }; return lastTimer } },
            cancel: { [self] id in lock.withLock { timers[id] = nil } }))
    }
    func kill(_ n: Int) { lock.withLock { dead.insert(n); all = all.filter { $0.value.owner != n }; timers = timers.filter { $0.value.owner != n } } }

    private func to(_ t: Double) {
        let end = all.values.filter { $0.kind == .system }.map(\.ends).max() ?? 0
        if _needed { _bare += max(0, t - max(up, min(t, end))) }
        up = t; all = all.filter { $0.value.ends > t }
    }
    /// The next timer within that time, or none, and then the time is over.
    private func next(_ end: Double) -> (@Sendable () -> Void)? {
        lock.withLock {
            guard let (id, t) = timers.filter({ $0.value.at <= end }).min(by: { ($0.value.at, $0.key) < ($1.value.at, $1.key) }) else { to(max(up, end)); return nil }
            timers[id] = nil; to(max(up, t.at)); return t.f
        }
    }
    func pass(_ s: Double, _ settle: () async -> Void) async { let end = steady + s; while let f = next(end) { f(); await settle() } }
    func passNow(_ s: Double, _ settle: () -> Void) { let end = steady + s; while let f = next(end) { f(); settle() } }
    /// Nothing runs while it is asleep.
    func sleep(_ s: Double) { lock.withLock { let n = _needed; _needed = false; to(up + s); _needed = n } }
}

/// The made-up conditions of `FakeWatch`, with the made-up macOS beside them.
final class HardWatch: AwakeWatching, @unchecked Sendable {
    let on = FakeWatch(), mac: MacClaims; private let lock = NSLock(); private var _tidied: [String] = [], _block: (@Sendable (Set<AwakeCondition>) -> Void)?
    init(_ mac: MacClaims) { self.mac = mac }
    var tidied: [String] { lock.withLock { _tidied } }
    /// Runs at every look, with what is asked for. It may hang, as a service of macOS can.
    var block: (@Sendable (Set<AwakeCondition>) -> Void)? { get { lock.withLock { _block } } set { lock.withLock { _block = newValue } } }
    func start(_ c: @escaping @Sendable () -> Void) { on.start(c) }
    func world(using c: Set<AwakeCondition>) -> AwakeWorld { block?(c); return on.world(using: c) }
    func choices() -> [AwakeChoice] { on.choices() }
    var moved: Int { 0 }
    func again(_ list: [AwakeChoice]) -> [AwakeChoice] { list }
    func sleepReading() -> (power: AwakeWorld.Power?, heat: AwakeWorld.Heat) { on.sleepReading() }
    var screenSession: Bool { on.screenSession }
    func screenOffAfter() -> Double? { 600 }
    @MainActor func saver() throws { try on.saver() }
    @MainActor func lockScreen() throws { try on.lockScreen() }
    func processes(named q: String) -> [AwakeChoice] { [] }
    func transfers(in folder: URL) async -> [AwakeChoice] { [] }
    func feed(_ f: AwakeFeed) {}
    func askForLocation() {}; func askForBluetooth() {}
    func keep(drives: [String]) { on.keep(drives: drives) }
    func tidy(drives: [String]) { lock.withLock { _tidied += drives } }
    func drive(_ id: String) -> AwakeDrive { on.drive(id) }
    func file(ofJob id: String) -> String? { on.file(ofJob: id) }
    func remember(job id: String, file: String) { on.remember(job: id, file: file) }
}

/// One run of the helper on the made-up Mac.
final class HardHelper: @unchecked Sendable {
    let mac: FakeMac, n: Int, watch: HardWatch, e: PowerEngine
    init(_ mac: FakeMac, _ context: HelperContext, boot: String) {
        self.mac = mac; let (n, claims) = mac.helper(); self.n = n; watch = HardWatch(claims)
        e = PowerEngine(context, watch: watch, boot: boot, clock: { mac.date }, steady: { mac.steady })
    }
    func kill() { mac.kill(n) }
    func pass(_ s: Double) async { await mac.pass(s) { await self.settle() } }
    func feed(_ tools: Set<String>? = [], _ work: [AwakeWork] = [], complete: Bool = true) async {
        var f = AwakeFeed(working: tools, readAt: mac.date, drives: nil, jobs: [], work: work); f.complete = complete; await e.feed(f)
    }
    /// What the helper does every 15 seconds.
    @discardableResult func round(_ tools: Set<String>? = [], _ work: [AwakeWork] = []) async -> AwakeReport { await feed(tools, work); _ = await e.tick(agentsBusy: false); return await e.status().report! }
    func run(_ s: Double, _ tools: Set<String>? = [], _ work: [AwakeWork] = [], every: Double = 15) async { var left = s; while left > 0 { await pass(min(every, left)); left -= every; await round(tools, work) } }
    func start(_ f: (inout AwakeStart) -> Void) async throws -> String { var s = AwakeStart(); f(&s); return try await e.act(.start(s), by: Hard.owner).id! }
}
struct Hard {
    static let owner = AwakeWho(key: "owner", by: "owner", proof: "owner", person: true, manage: true)
    static let codex = AwakeWho(key: "codex/1", by: "codex", proof: "process", person: false, manage: false), claude = AwakeWho(key: "claude/2", by: "claude", proof: "process", person: false, manage: false)
    let mac = FakeMac(), context: HelperContext, folder: URL
    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "hard-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        context = HelperContext(config: try ConfigStore(url: folder.appending(path: "config.json")), db: try Database(path: folder.appending(path: "t.sqlite").path))
    }
    func helper(boot: String = "B1") -> HardHelper { HardHelper(mac, context, boot: boot) }
    func rows(_ table: String) async throws -> Int { try await context.db.run("SELECT 1 FROM \(table)").count }
}
/// The database does not answer until `open`.
final class Stuck: @unchecked Sendable {
    private let gate = DispatchSemaphore(value: 0)
    init(_ db: Database) async {
        let gate = gate, inside = DispatchSemaphore(value: 0); Task.detached { try? await db.transaction { _ in inside.signal(); gate.wait() } }
        await withCheckedContinuation { c in Thread.detachNewThread { inside.wait(); c.resume() } }
    }
    func open() { gate.signal() }
}
/// Starts it, and says whether it is over within that time. It is not waited for any longer.
func inTime(_ s: Double = 3, _ f: @escaping @Sendable () async -> Void) async -> Bool {
    let done = DispatchSemaphore(value: 0); Task.detached { await f(); done.signal() }
    return await withCheckedContinuation { c in Thread.detachNewThread { c.resume(returning: done.wait(timeout: .now() + s) == .success) } }
}
