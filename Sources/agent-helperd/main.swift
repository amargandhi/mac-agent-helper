import Foundation
import Synchronization
import HelperCore
import HelperServer
import UsageKit
import MacKit
import PowerKit
import StorageKit
import SyncKit
import BackupKit
import HistoryKit
import ProxyKit
import LinkKit

LeanMemory.start()
Orphans.mark()
setvbuf(stdout, nil, _IOLBF, 0)
if CommandLine.arguments.dropFirst().contains("--version") { print("agent-helperd \(HelperServer.version)"); exit(0) }
if let odd = CommandLine.arguments.dropFirst().first { FileHandle.standardError.write(Data("agent-helperd takes only --version, not \(odd).\n".utf8)); exit(2) }

let repairNeeded = Atomic(false)
let answering = Atomic(false)       // from here on a failure is not a start that gave up
func failed() -> Never {
    StartLog.current?.ended(answering.load(ordering: .relaxed) || repairNeeded.load(ordering: .relaxed) ? .failed : .neverStarted)
    exit(repairNeeded.load(ordering: .relaxed) ? 75 : 1)
}

func fail(_ what: String, _ e: Error) -> Never {
    let why = (e as? Failure)?.message ?? "\(e)"
    FileHandle.standardError.write(Data("\(Date().formatted(.iso8601)) \(what) \(why)\n".utf8))
    if !answering.load(ordering: .relaxed) { StartWait.say(why) }
    failed()
}

do { try Paths.prepare() } catch { fail("Could not make the data folder.", error) }

// One helper per data folder. The lock goes with the process, so a crash never leaves it behind.
let lockFD: Int32
do {
    guard let fd = try HelperLock.take(Paths.base.appending(path: "helper.lock"), wait: 2) else {
        FileHandle.standardError.write(Data("Another Mac Agent Helper is already running here. This one stopped.\n".utf8)); exit(0)
    }
    lockFD = fd
} catch { fail("Mac Agent Helper did not start.", error) }
LogRoll.atStart()

let starts = StartLog.open(Paths.base.appending(path: "starts"))
starts.makeCurrent()
if !starts.off.isEmpty {
    print("\(Date().formatted(.iso8601)) start.parts.off \(starts.off.map(\.id).sorted().joined(separator: ","))")
}

signal(SIGPIPE, SIG_IGN); signal(SIGTERM, SIG_IGN); signal(SIGINT, SIG_IGN)
let signals = DispatchQueue(label: "com.agenthelper.signals")
enum HelperEvent { case stop, retryParts }
let events = AsyncStream<HelperEvent>.makeStream()
let askedToStop = Atomic(false), askedToTry = Atomic(false)
let sources = [SIGTERM, SIGINT].map { s in
    let d = DispatchSource.makeSignalSource(signal: s, queue: signals); d.setEventHandler { askedToStop.store(true, ordering: .relaxed); events.continuation.yield(.stop) }; d.resume(); return d
}
// The app sends this when somebody clicks Start. It means nothing to any other program, or to a helper that is not waiting.
let nudge = DispatchSource.makeSignalSource(signal: SIGCONT, queue: signals); nudge.setEventHandler { askedToTry.store(true, ordering: .relaxed) }; nudge.resume()

let waits = StartWait.seconds(after: starts.givenUp)
if waits > 0 {
    print("\(Date().formatted(.iso8601)) start.waits seconds=\(waits) failed=\(starts.givenUp)")
    if await !StartWait.hold(Double(waits), watching: Paths.config, told: { askedToStop.load(ordering: .relaxed) ? .stop : askedToTry.load(ordering: .relaxed) ? .tryNow : nil }) {
        starts.ended(.well); exit(0)       // an update or a sign-out: the next one tries at once
    }
}

Task.detached(priority: .background) { await Orphans.end() }
Task.detached {
    let first = ContinuousClock.now
    for tick in 1...12 {
        try await Task.sleep(until: first.advanced(by: .seconds(tick * 10)), clock: .continuous)
        starts.beat()
    }
    if !starts.off.isEmpty {
        try await Task.sleep(until: first.advanced(by: .seconds(900)), clock: .continuous)
        events.continuation.yield(.retryParts)
    }
}

/// Somebody else may be at the database for a moment. launchd waits ten seconds between starts, so it is quicker to wait here.
func patiently<T: Sendable>(_ f: () async throws -> T) async throws -> T {
    let until = ContinuousClock.now.advanced(by: .seconds(25))
    while true {
        do { return try await f() } catch where DatabaseCare.isBusy(error) && ContinuousClock.now < until { try await Task.sleep(for: .seconds(1)) }
    }
}

nonisolated(unsafe) var news: [String] = []       // what was put right during the start
/// Settings that are gone, or no JSON any more, come from the last backup. A damaged file is kept beside it. Without a backup it stays as it is and the start fails, as it must.
func openSettings(_ db: Database) async throws -> ConfigStore {
    var st = stat(); let gone = lstat(Paths.config.path, &st) == -1 && errno == ENOENT
    if let old = gone ? Data() : try? Data(contentsOf: Paths.config), gone || (try? JSONSerialization.jsonObject(with: old)) == nil,
       FileManager.default.fileExists(atPath: Paths.database.path), let saved = DatabaseCare.savedSettings(Paths.database) {
        let new = Paths.base.appending(path: "config.json.restored-\(UUID().uuidString)"), aside = Paths.base.appending(path: "config.json.damaged-\(Int(Date().timeIntervalSince1970))")
        try WholeFile.save(ConfigStore.recoveredSettings(saved), to: new); defer { unlink(new.path) }
        try await ChatConsent(db).resetForRestoredSettings()
        if !gone { guard link(Paths.config.path, aside.path) == 0, rename(new.path, Paths.config.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) } }
        else if link(new.path, Paths.config.path) != 0, errno != EEXIST { throw POSIXError(.init(rawValue: errno) ?? .EIO) }      // one that appeared meanwhile wins
        print("\(Date().formatted(.iso8601)) start.settings.restored"); news.append(StillWords.settings(from: DatabaseCare.backupDate(Paths.database) ?? Date()))
    }
    return try ConfigStore()
}

/// Stops in the ordinary way, and launchd starts it again.
@Sendable func startAgain() { repairNeeded.store(true, ordering: .relaxed); events.continuation.yield(.stop) }

func recoverProxy() async {
    do { try await ProxyEngine.recover() } catch { FileHandle.standardError.write(Data("Couldn’t restore network settings. Check permissions.\n".utf8)) }
}

do {
    if starts.off.contains(.vpn) { await recoverProxy() }
    if let r = try await patiently({ try DatabaseCare.healIfNeeded(Paths.database) }) {
        print("\(Date().formatted(.iso8601)) start.database.repaired rows=\(r.rows) backup=\(r.fromBackup) cut=\(r.cut.count)"); news.append(StillWords.repaired(r))
    }
    let db = try await patiently { try Database(path: Paths.database.path) }
    try await patiently { try await db.transaction { _ in } }        // the first thing that is written must not be the first to find somebody else at it
    db.damage.whenFound { code in if DatabaseCare.mark(Paths.database, code) { startAgain() } }
    let ctx = HelperContext(config: try await openSettings(db), db: db)
    for message in try await SetupStore(ctx.db).recoverWithReport(ctx.config).messages { print("\(Date().formatted(.iso8601)) \(message)") }
    let proxy = ProxyEngine(ctx)
    let sync = SyncEngine(ctx), mailbox = Mailbox(ctx) { peer, args, timeout in
        try await sync.call(peer: peer, verb: "mailbox-word", args: args, caller: Caller(agent: "agent-helper", pid: getpid(), proof: "process"), timeout: timeout)
    }
    var services = Services(usage: UsageEngine(ctx), mac: MacEngine(ctx), power: PowerEngine(ctx), storage: StorageEngine(ctx),
                            sync: sync, backup: BackupEngine(ctx), history: HistoryEngine(ctx), proxy: proxy, copies: CopiesEngine(context: ctx), mailbox: mailbox, carry: CarryEngine(context: ctx),
                            link: LinkEngine(ctx))        // its rounds: once a minute, after a wake and after a change of network, never while macs.icloud is off
    services.records = RecordsStore(db: ctx.db, base: Paths.base, macID: await ctx.config.value.macID, repairChats: { try HistoryEngine.repairRestoredChats($0, after: $1) })
    services.shared = SharedSearch(ctx)
    let server = try await HelperServer(ctx, services: services, news: news, restart: { why in print("\(Date().formatted(.iso8601)) restart \(why)"); startAgain() })
    try server.start()
    if !starts.off.contains(.vpn) { _ = await starts.during(.vpn) { await proxy.start() } }
    answering.store(true, ordering: .relaxed); StartWait.started()
    await server.acknowledgeRestart(starts)
    print("\(Date().formatted(.iso8601)) Mac Agent Helper \(HelperServer.version) is answering.")
    // After a crash or a power cut the whole file is read once, when the start is over. Damage found is put right by a new start.
    if starts.unclean {
        Task.detached(priority: .background) {
            try await Task.sleep(for: .seconds(60))
            if DatabaseCare.isSound(Paths.database) == false, DatabaseCare.mark(Paths.database, 11) { startAgain() }
        }
    }
    waiting: for await request in events.stream {
        switch request {
        case .stop: break waiting
        case .retryParts:
            if starts.turnOn().contains(.vpn) { _ = await starts.during(.vpn) { await proxy.start() } }
        }
    }

    await server.lastWord()

    // Leave the Mac as it was: tools must not be left pointing at a proxy that has gone.
    signals.asyncAfter(deadline: .now() + 15) { FileHandle.standardError.write(Data("Stopping took too long. Left without finishing.\n".utf8)); failed() }
    server.stop(); await server.settle(); await sync.settle()
    let left = await proxy.stop()
    Orphans.endOwn()
    if left.vpn?.state == .failed { FileHandle.standardError.write(Data("\(Date().formatted(.iso8601)) Cleanup incomplete. Check VPN settings. \(left.message)\n".utf8)); failed() }
    print("\(Date().formatted(.iso8601)) Stopped.")
    let repair = repairNeeded.load(ordering: .relaxed)
    starts.ended(repair ? .failed : .well, restarted: repair); exit(repair ? 75 : 0)
} catch {
    // Apps must not be left pointing at a port that nobody answers, whatever else is wrong.
    await recoverProxy()
    fail("Mac Agent Helper could not start.", error)
}
