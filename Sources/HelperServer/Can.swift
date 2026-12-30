import Foundation
import HelperCore

/// Asks `MacAgentHelper can` about Xcode and drives, in a separate process, so a dead drive can never hold the helper up.
/// Room on the disk and the other Macs come from what the helper reads anyway: nothing here connects to a Mac.
actor CanWatch {
    typealias Probe = @Sendable () async -> [CanCheck]?
    private var probe = CanWatch.worker(CanWatch.topics), drives = CanWatch.drivesProbe(own: { CanWatch.isHelper ? CanWatch.ownDrives() : nil }, worker: CanWatch.worker(["drives"]))
    private var mark: @Sendable () -> String? = { CanWatch.isHelper ? XcodeMark.now() : nil }
    private var at: Date?, done: ContinuousClock.Instant?, held: HeldXcode?        // at: the oldest answer of the last whole check
    private struct Round: Sendable { let whole: Bool, checks: [CanCheck]? }
    private var running: Task<Round, Never>?

    func use(_ p: @escaping Probe) { use(all: p, drives: p, mark: { nil }) }        // for tests
    func use(all: @escaping Probe, drives: @escaping Probe, mark: @escaping @Sendable () -> String?) {
        probe = all; self.drives = drives; self.mark = mark; at = nil; done = nil; held = nil
    }

    private static var isHelper: Bool { Bundle.main.executableURL?.lastPathComponent == "agent-helperd" }
    /// The worker is a program of its own. It is only started for what the helper cannot say by itself.
    static func drivesProbe(own: @escaping @Sendable () -> [CanCheck]?, worker: @escaping Probe) -> Probe { { if let v = own() { return v }; return await worker() } }
    /// This Mac's own drives, from the list the kernel keeps, in the words of `MacAgentHelper can`. Reading that list touches no drive, so it needs no process of its own.
    /// nil: a network drive is there. Whether it answers only shows when it is tried, and that can hang, so the worker does it.
    static func ownDrives(_ mounts: [statfs] = CanWatch.mounts(), now: Date = Date()) -> [CanCheck]? {
        func text<T>(_ t: T) -> String { withUnsafeBytes(of: t) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
        let shown = mounts.filter { $0.f_flags & UInt32(MNT_DONTBROWSE) == 0 && $0.f_flags & UInt32(MNT_ROOTFS) == 0 && !["autofs", "devfs"].contains(text($0.f_fstypename)) }
        guard shown.allSatisfy({ $0.f_flags & UInt32(MNT_LOCAL) != 0 }) else { return nil }
        if shown.isEmpty { return [.none("drives", "Network and external drives", "No network or external drive is mounted.", from: "helper")] }
        return shown.map { m in
            let place = text(m.f_mntonname), name = (place as NSString).lastPathComponent, said = Text.safe(name).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            var c = CanCheck("drives", name, "Drive \"\(said)\"", .yes, "\(Text.bytes(Int64(m.f_bavail) * Int64(m.f_bsize))) free, on this Mac\(m.f_flags & UInt32(MNT_RDONLY) != 0 ? ", read only" : "").", at: now, from: "helper")
            c.place = place; return c
        }
    }
    static func mounts() -> [statfs] {
        let n = getfsstat(nil, 0, MNT_NOWAIT); guard n > 0 else { return [] }; var list = Array(repeating: statfs(), count: Int(n) + 8)
        return Array(list.prefix(max(0, Int(getfsstat(&list, Int32(list.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)))))
    }
    /// The app keeps both programs in one folder.
    private static func worker(_ asked: [String]) -> Probe {
        let args = ["can", "--probe", "machine"] + (asked == topics ? [] : [asked.joined(separator: ",")]) + ["6"]
        return {
            guard let me = Bundle.main.executableURL, me.lastPathComponent == "agent-helperd", let tool = CommandName.inside(me.deletingLastPathComponent()) else { return nil }
            return await withCheckedContinuation { c in Thread.detachNewThread {
                c.resume(returning: read(Abandon.run(tool, args, limit: 9, group: true).out, topics: asked))
            } }
        }
    }
    static let topics = ["xcode", "drives"]
    private static let trying = InFlight()
    /// Asked for by name only, and one at a time: it starts the owner's shell three times.
    static let ssh: Probe = {
        guard let me = Bundle.main.executableURL, me.lastPathComponent == "agent-helperd", let tool = CommandName.inside(me.deletingLastPathComponent()), trying.begin("ssh") else { return nil }
        return await withCheckedContinuation { c in Thread.detachNewThread {
            defer { trying.end("ssh") }
            let lines = Abandon.run(tool, ["can", "--probe", "machine", "ssh", "6"], limit: 9, group: true).out.split(separator: "\n")
            c.resume(returning: lines.contains("done ssh") ? lines.compactMap { l in l.hasPrefix("{") ? try? Wire.decoder().decode(CanCheck.self, from: Data(l.utf8)) : nil }.map { var x = $0; x.from = "helper"; return x } : nil)
        } }
    }
    static func read(_ out: String, topics: [String] = CanWatch.topics) -> [CanCheck]? {
        let lines = out.split(separator: "\n"), done = Set(lines.filter { $0.hasPrefix("done ") }.map { String($0.dropFirst(5)) }); guard !done.isEmpty else { return nil }
        let got = lines.compactMap { l in l.hasPrefix("{") ? try? Wire.decoder().decode(CanCheck.self, from: Data(l.utf8)) : nil }
        return topics.flatMap { t in done.contains(t) ? got.filter { $0.topic == t } : [.missing(t, nil, "The check did not finish in time.", next: "MacAgentHelper can \(t)", from: "helper")] }
    }
    /// Only a whole check starts the hour. Allow half a beat so a slightly early one still counts.
    struct HeldXcode: Sendable {
        let mark: String, finished: ContinuousClock.Instant, checks: [CanCheck]
        init?(_ all: [CanCheck]?, mark: String?, finished: ContinuousClock.Instant) {
            guard let mark, let x = all?.filter({ $0.topic == "xcode" }), !x.isEmpty, x.allSatisfy({ $0.answer == .yes }) else { return nil }
            self.mark = mark; self.finished = finished; checks = x
        }
        func matches(_ current: String?, now: ContinuousClock.Instant, every: Double, hour: Double) -> Bool {
            current == mark && now < finished + .seconds(hour - every / 2)
        }
    }

    @discardableResult func refresh(_ hub: Hub) async -> [CanCheck]? { await run(hub, beat: nil) }

    private func run(_ hub: Hub, beat: (every: Double, hour: Double)?) async -> [CanCheck]? {
        while let running {
            let round = await running.value
            if beat != nil || round.whole { return round.checks }
            // Somebody asked while only the drives ran. Join the next whole check or start it.
        }
        let task = Task(executorPreference: Lanes.look) { @Sendable [probe, drives, mark, held] in
            // A change during the check must be noticed on the next beat.
            let before = mark(), round: Round
            if let beat, let held, held.matches(before, now: .now, every: beat.every, hour: beat.hour) {
                let at = Date(), xcode = held.checks.map { var c = $0; c.at = at; return c }
                let fresh = await drives()
                round = Round(whole: false, checks: fresh.flatMap { $0.isEmpty ? nil : xcode + $0 })
            } else {
                round = Round(whole: true, checks: await probe())
            }
            await self.finish(round, mark: before, hub: hub)
            return round
        }
        running = task
        return await task.value.checks
    }
    /// Keep the run open until the snapshot has both topics, even if the caller stopped waiting.
    private func finish(_ round: Round, mark: String?, hub: Hub) async {
        let now = ContinuousClock.now
        if round.whole { held = HeldXcode(round.checks, mark: mark, finished: now); if let v = round.checks { at = v.map(\.at).min() ?? Date() } }
        if let checks = round.checks { done = now; await hub.set(can: checks) }
        running = nil
    }
    /// The whole check of under a minute ago, or a new one if that can be done quickly, or the last answers with their time.
    func recent(_ hub: Hub, wait: Double) async -> [CanCheck]? {
        if let at, (0..<60).contains(Date().timeIntervalSince(at)) { return await hub.can }
        if let new = try? await within(wait, { await self.refresh(hub) }) { return new }
        return await hub.can
    }
    /// Every ten minutes, for the app's screens and for agents in a sandbox. One that somebody asked for meanwhile counts.
    func keepFresh(_ hub: Hub, every: Double = 600, hour: Double = 3600) async {
        while !Task.isCancelled {
            if done.map({ $0 + .seconds(every) <= .now }) ?? true { _ = await run(hub, beat: (every, hour)) }
            await hub.refreshBlocked()
            let next = done.map { $0 + .seconds(every) } ?? .now, wait = next > .now ? next : .now + .seconds(every)      // one that failed is not tried again at once
            try? await Task.sleep(until: wait, tolerance: .seconds(every / 10))
        }
    }
}

extension Router {
    /// `patient` for a question from another Mac, which can wait. One from this Mac is answered inside its two seconds.
    func can(_ args: Args, _ who: Who, ssh: CanWatch.Probe = CanWatch.ssh) async throws -> Answer {
        if args["topic"]?.string == "ssh" {
            let v = await ssh() ?? [.missing("ssh", nil, "The check did not finish in time.", next: "MacAgentHelper can ssh", from: "helper")]
            return Answer(req: "", outcome: v.contains { $0.answer == .unknown } ? .partial : .complete, text: Say.fit(v.map { "\($0.answer == .yes ? "Yes" : $0.answer == .no ? "No" : "Unknown") · \($0.title): \($0.why)" }, tokens: 300, more: "Add --json for all of it."), data: Wire.value(v))
        }
        let wait = who.viaPeer == nil ? 0.7 : 9
        async let slow = hub.works.recent(hub, wait: wait)
        if await !hub.drives.fresh(60) { let h = hub; _ = try? await within(wait) { await h.refreshDrives() } }
        let probed = await slow ?? CanWatch.topics.map { .missing($0, nil, "This Mac has not been checked yet.", next: "MacAgentHelper can \($0)", from: "helper") }
        // An old answer is a record of then, not an answer for now, whoever asks.
        let all = (probed + (await hub.canFromReadings())).map { $0.seen() }, bad = all.filter { $0.answer != .yes }
        return Answer(req: "", outcome: all.contains { $0.answer == .unknown } ? .partial : .complete, text: bad.isEmpty ? "Xcode, drives, space, GitHub and other Macs: nothing is wrong." : Say.fit(bad.map { "\($0.answer == .no ? "No" : "Unknown") · \($0.title): \($0.why)" }, tokens: 300, more: "Add --json for all of it."), data: Wire.value(all))
    }
}
extension Hub {
    func set(can v: [CanCheck]) { can = v }
    /// From the readings the helper takes anyway.
    func canFromReadings(now: Date = Date()) -> [CanCheck] {
        let d = drives.value?.startupDisk, space = CanCheck.space(free: d?.knownFree, keep: d?.keepFreeBytes, at: drives.at ?? now, from: "helper"), peersNow = currentConfig().peers
        let load = CanCheck.load(host.fresh(60) ? host.value?.readings : nil, at: host.at ?? now)
        let git = github ?? [.missing("github", nil, "GitHub was not asked yet.", next: "MacAgentHelper github", at: now, from: "helper")]
        // Said only while there is something to install.
        let new = update.flatMap { u in u.isBehind ? CanCheck("permissions", "update", "Install an update of Mac Agent Helper", u.agents ? .yes : .no, u.agents ? "The owner lets agents install version \(u.newest?.version ?? "")." : "An agent asks, and the owner clicks Update.", next: u.agents ? nil : "MacAgentHelper update", at: now, from: "helper") : nil }
        if peersNow.isEmpty { return [space, load] + (new.map { [$0] } ?? []) + [.none("macs", "Other Macs", "No other Macs are set up in Mac Agent Helper.", from: "helper")] + git }
        return [space, load] + (new.map { [$0] } ?? []) + git + peersNow.map { p in
            let title = "The Mac " + Say.quote(p.title, max: 40), m = peers.value?.first { $0.id == p.id }
            if let m, let at = lastReply(m, now: now) { return CanCheck("macs", p.id, title, .yes, "Last reply to this Mac at \(Say.clock(at, now: now)). A new sign-in by ssh was not tried.", at: at, from: "helper") }
            let last = m.flatMap { Say.isHeard($0) && $0.state != .unknown ? "Last reply at \(Say.clock($0.takenAt, now: now))." : nil }
            return CanCheck("macs", p.id, title, .unknown, last ?? "No recent reply recorded.", next: "MacAgentHelper show macs", at: peers.at ?? now, from: "helper")
        }
    }
}
