import Darwin
import Foundation
import HelperCore

/// New versions of the app: when to look, what was found, the checked copy of it, and one request to install at a time.
/// Both ways to update use it. The person's button (Sparkle) starts only after this has checked the same version, and `MacAgentHelper update` installs with our own installer.
actor Updates {
    struct State: Codable {
        var checkedAt: Date?, triedAt: Date?, failures = 0, failed: UpdateReason?, item: UpdateItem?
        var ready: UpdateItem?                // the version whose checked copy is in `ready`
        var putBack: [String] = []            // builds that did not work here. Never installed by themselves again
        var job: UpdateJob?
    }
    nonisolated let folder: URL, source: UpdateSource?, build: String, version: String, app: URL?, hands: UpdateHands
    private(set) var state = State(); private var fetching: (item: UpdateItem, task: Task<URL, Error>)?, looking: Task<UpdateReason?, Never>?, isBusy = false, again = false
    private var preparing: Task<UpdateItem?, Error>?
    /// The build is read once, at the start: the app beside a running helper can be replaced, and then the file says another one.
    init(base: URL, info: [String: Any]? = Bundle.main.infoDictionary, app: URL? = Bundle.main.bundleURL, hands: UpdateHands = RealUpdateHands()) {
        folder = base.appending(path: "updates", directoryHint: .isDirectory); source = UpdateSource(info); self.hands = hands
        build = info?["CFBundleVersion"] as? String ?? "0"; version = Text.safe(info?["CFBundleShortVersionString"] as? String ?? HelperServer.version, max: .max); self.app = app.flatMap { $0.pathExtension == "app" ? $0 : nil }
        if source != nil, let d = try? Data(contentsOf: folder.appending(path: "state.json")), d.count < 1_000_000, let s = try? Wire.decoder().decode(State.self, from: d) {
            state = s
            // A previous helper may have checked only Ed25519. The ZIP was
            // discarded after extraction, so never inherit its approval.
            if source?.mlDSA65Key != nil { state.ready = nil }
        }
    }
    nonisolated var zip: URL { folder.appending(path: "new.zip") }
    nonisolated var log: URL { folder.appending(path: "installer.jsonl") }
    /// The version that was here before Sparkle put a new one in its place. Our installer puts it back when the new helper does not answer.
    nonisolated var was: URL { folder.appending(path: "was.app") }
    /// Builds that did not start on this Mac, one on a line, as our installer wrote them down. Another Mac may have sent them, and then nobody here had asked.
    private nonisolated var back: URL { folder.appending(path: "put-back") }
    func wasPutBack(_ build: String) -> Bool { state.putBack.contains(build) || (try? String(contentsOf: back, encoding: .utf8))?.split(separator: "\n").suffix(100).contains { $0 == build } == true }
    private nonisolated var place: URL { folder.appending(path: "ready", directoryHint: .isDirectory) }

    private func make() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
    private func save() throws { try make(); try WholeFile.save(Wire.encoder().encode(state), to: folder.appending(path: "state.json")) }
    func change(_ f: (inout State) -> Void) throws { let old = state; f(&state); do { try save() } catch { state = old; throw error } }

    // MARK: Looking
    static let day = 86_400.0
    func isDue(_ now: Date = Date()) -> Bool {
        guard source != nil else { return false }
        if state.failed != nil, let t = state.triedAt, now >= t { return now.timeIntervalSince(t) >= min(Self.day, 3600 * pow(2, Double(min(state.failures, 6) - 1))) }
        return state.checkedAt.map { now < $0 || now.timeIntervalSince($0) >= Self.day } ?? true
    }
    /// Asks the feed. nil: it went well. Many askers at once make one request, and a reading of the last 20 seconds is used again.
    func check(_ now: Date = Date()) async -> UpdateReason? {
        guard let source else { return .feed }
        if let looking { return await looking.value }
        if let t = state.triedAt, (0..<20).contains(now.timeIntervalSince(t)) { return state.failed }
        let hands = hands, t = Task(executorPreference: Lanes.work) { () -> UpdateReason? in
            do { let i = try UpdateFeed.newest(await hands.feed(source), source: source, app: "com.agenthelper.app"); try await self.found(i, now); return nil }
            catch { let r = (error as? UpdateTrouble)?.reason ?? .feed; await self.missed(r, now); return r }
        }
        looking = t; let r = await t.value; looking = nil; return r
    }
    private func found(_ i: UpdateItem?, _ now: Date) throws {
        do { try change { $0.item = i; $0.checkedAt = now; $0.triedAt = now; $0.failed = nil; $0.failures = 0 } }
        catch { throw UpdateTrouble(Router.reason(error)) }
    }
    private func missed(_ r: UpdateReason, _ now: Date) { try? change { $0.triedAt = now; $0.failed = r; $0.failures += 1 } }
    /// The newest version, when it is newer than this one.
    var newer: UpdateItem? { state.item.flatMap { UpdateBuild.isNewer($0.build, than: build) ? $0 : nil } }

    // MARK: The checked copy
    /// Downloads once, checks the signature of the file, then who signed the app in it, that Apple has checked it and that it is the build the feed named.
    func ready(_ i: UpdateItem) async throws -> URL {
        if let f = fetching { if Self.same(f.item, i) { return try await f.task.value }; _ = try? await f.task.value }
        guard let source else { throw UpdateTrouble(.feed) }
        guard UpdateBuild.isNewer(i.build, than: build) else { throw UpdateTrouble(.lower) }
        guard (1...UpdateFeed.mostBytes).contains(i.length) else { throw UpdateTrouble(.feed) }
        let hands = hands, zip = zip, place = place, folder = folder, kept = state.ready.map { Self.same($0, i) } ?? false
        let t = Task(executorPreference: Lanes.work) { () throws -> URL in
            let fm = FileManager.default
            if kept, let a = try? UpdateBundle(in: place), (try? await hands.check(a, i, source)) != nil { return a.url }
            try? fm.removeItem(at: place); try await self.start()
            // The file, the app in it, and the copies the installer makes.
            guard (hands.room(at: folder) ?? .max) > i.length * 10 + 60_000_000 else { throw UpdateTrouble(.space) }
            do {
                try await hands.download(i, source, to: zip); defer { try? fm.removeItem(at: zip) }
                let app = try await hands.unpack(zip, to: place); try await hands.check(app, i, source); try await self.kept(i); return app.url
            } catch { try? fm.removeItem(at: zip); try? fm.removeItem(at: place); throw error }
        }
        fetching = (i, t); defer { fetching = nil }; return try await t.value
    }
    private func start() throws { try change { $0.ready = nil }; try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
    private func kept(_ i: UpdateItem) throws { try change { $0.ready = i } }
    /// The same signed bytes and the same expected bundle versions.
    static func same(_ a: UpdateItem, _ b: UpdateItem) -> Bool { a.build == b.build && a.version == b.version && a.signature == b.signature && a.mlDSA65Signature == b.mlDSA65Signature && a.length == b.length }
    /// What to send to another Mac: the installed app once it is that version, or else the checked copy.
    func copy(of i: UpdateItem) async throws -> URL { if i.build == build, let app { return app }; return try await ready(i) }
    /// A retry after a slow download joins the same handover, including the copy for rollback.
    func prepare() async throws -> UpdateItem? {
        if let preparing { return try await preparing.value }
        let task = Task { () throws -> UpdateItem? in
            if let trouble = await self.check() { throw UpdateTrouble(trouble) }
            guard let item = self.newer else { return nil }
            _ = try await self.ready(item)
            try await self.keepThisOne()
            return item
        }
        preparing = task; defer { preparing = nil }
        return try await task.value
    }
    private func keepThisOne() async throws {
        guard let app else { throw UpdateTrouble(.other) }
        let next = folder.appending(path: "was.new"), fm = FileManager.default
        if fm.fileExists(atPath: next.path) { try fm.removeItem(at: next) }
        defer { try? fm.removeItem(at: next) }
        try await hands.copy(app, to: next)
        guard RealUpdateHands.directory(next) else { throw UpdateTrouble(.other) }
        // Publish in one step. On a repeat, the previous rollback copy stays in place until the swap succeeds.
        if renamex_np(next.path, was.path, UInt32(RENAME_EXCL)) == 0 { return }
        guard errno == EEXIST, renamex_np(next.path, was.path, UInt32(RENAME_SWAP)) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }
    func clear() { try? change { $0.ready = nil }; for u in [place, zip, folder.appending(path: "was.new")] { try? FileManager.default.removeItem(at: u) } }

    // MARK: One request
    /// Check and save in one turn. An old download cannot start an install for a stopped or replaced row.
    func claimSwitch(_ job: UpdateJob, mac: String) -> Bool {
        guard let current = state.job, current.id == job.id, current.build == job.build,
              let approval = job.approval(for: mac), current.approval(for: mac) == approval,
              let n = current.macs.firstIndex(where: { $0.id == mac && $0.isGoing }) else { return false }
        do {
            try change { s in s.job!.macs[n].reason = .switching; s.job!.macs[n].at = Date() }
            return true
        } catch { return false }
    }

    func begin() -> Bool { if isBusy { again = true; return false }; isBusy = true; again = false; return true }
    /// true: something was asked for meanwhile, so there is one more round.
    func end() -> Bool { if again { again = false; return true }; isBusy = false; return false }
    /// Reads how our installer ended, if it ran for this Mac. The helper that reads it is the new one, or the earlier one that was put back.
    func settle(_ me: String, now: Date = Date()) -> UpdateMac? {
        guard var j = state.job, let n = j.macs.firstIndex(where: { $0.id == me && $0.reason == .switching }) else { return nil }
        var e = (try? String(contentsOf: log, encoding: .utf8)).flatMap(InstallerEnd.read)
        // An installer from before this file, or one that was stopped: which version answers is what counts.
        if e == nil, now.timeIntervalSince(j.macs[n].at) > 900 { e = build == j.build ? .init(result: .updated, reason: nil) : .init(result: .unfinished, reason: .other) }
        guard let e else { return nil }
        // Our script said how it went, and this helper is the proof of it: the version asked for, or the one from before.
        let isIt = build == j.build, r: InstallerEnd = switch e.result {
        case .updated, .current: isIt ? e : UpdateBuild.isNewer(build, than: j.build) ? .init(result: .current, reason: nil) : .init(result: .unfinished, reason: .noAnswer)
        case .putBack: isIt ? .init(result: .unfinished, reason: .other) : e
        default: e
        }
        j.macs[n].result = r.result; j.macs[n].reason = r.reason; j.macs[n].at = now; let bad = r.result == .putBack ? j.build : nil
        // Not saved is not settled: the next look reads the installer's lines again.
        guard (try? change { $0.job = j; if let bad, !$0.putBack.contains(bad) { $0.putBack = ($0.putBack + [bad]).suffix(20).map { $0 } } }) != nil else { return nil }
        if r.result != .waiting { clear() }; return j.macs[n]
    }
    func glance(_ c: UpdateChoices?) -> UpdateGlance {
        var g = UpdateGlance(build: build, version: version, hasSource: source != nil); g.check = c?.check ?? true; g.auto = c?.auto ?? false; g.agents = c?.agents ?? false
        g.checkedAt = state.checkedAt; g.failed = state.failed; g.newest = state.item; g.job = state.job; return g
    }
}
