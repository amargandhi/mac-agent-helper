import Foundation
import Testing
import HelperCore
@testable import HelperServer

/// facts.json goes to the disk when a reader would have to know, and else once in a while, before it is a minute old.
@Suite struct FactsFileTests {
    static func fleet(_ at: Date, peersAt: Date? = nil) -> FleetSnapshot {
        var m = MacSnapshot(id: "pro", title: "Pro", takenAt: at), h = HostStats(cpuPercent: 6, load1: 2, cores: 10, memoryUsedPercent: 40, memoryPressure: "normal", onBattery: false, batteryPercent: 80, ownerIdleSeconds: 4)
        var r = MacReadings(at: at); r.performanceCorePercent = 5; r.efficiencyCorePercent = 30; r.gpuPercent = 3; r.gpuMemoryBytes = 1_000_000; r.memoryFreePercent = 50; r.swapBytesPerSecond = 10; r.swapUsedBytes = 2_000_000_000; r.compressedBytes = 9_000_000
        r.heat = "normal"; r.temperatureC = 50; r.lowPower = false; r.diskWaitMS = 2; r.diskBytesPerSecond = 1000; r.diskFullAt = at.addingTimeInterval(9000); r.openFilesPercent = 4; r.processesPercent = 12; r.simulators = 1
        r.room = Room(answer: .tight, reasons: [.init(what: "memory", text: "Memory is 91% used.", said: Said("room.memory", .percent(91), .decimal(41.2)))], since: Date(timeIntervalSince1970: 1_700_000_000)); h.readings = r; m.host = h
        let peersAt = peersAt ?? at
        m.can = [CanCheck("space", "disk", "Disk space", .yes, "100.0 GB free on the startup disk.", at: at, from: "helper"), CanCheck("space", "load", "Room for a large job", .no, "This Mac is already busy: Memory is 91% used.", next: "Wait.", at: at, from: "helper"),
                 CanCheck("macs", "mini", "The Mac \"Mini\"", .yes, "Last reply to this Mac at 12:00.", at: peersAt, from: "helper")]
        var a = AgentRun(id: "b", pid: 9, tool: "claude", host: "Terminal", project: "x", startedAt: at.addingTimeInterval(-600), cpuPercent: 5, busy: true); a.startedAt = Date(timeIntervalSince1970: 1_700_000_100)
        a.load = AgentLoad(memoryBytes: 1_000_000_000, gpuPercent: 1, diskBytesPerSecond: 100, processes: 4, mostly: "node", waiting: false); m.agents = [a]
        m.drives = [DriveInfo(id: "int", name: "Macintosh HD", kind: .internal, mountPath: "/", totalBytes: 1_000_000_000_000, freeBytes: 100_000_000_000, keepFreeBytes: 60_000_000_000)]
        var n = NetworkInfo(online: true, interface: "en0", vpnActive: false, unasReachable: true); n.connection = Connection(.wifi); n.connection?.linkMbps = 800; m.network = n
        let until = Date(timeIntervalSince1970: 1_900_000_000)
        var w = AwakeStatus(mode: .auto, modeUntil: nil, holds: [Hold(id: "h1", reason: "", by: "claude", proof: "process", pid: 9, startedAt: Date(timeIntervalSince1970: 1_700_000_200), until: until)], otherHolders: [], awake: true, note: "Until 12:30.")
        w.report = AwakeReport(at: at, state: .active, word: "Awake", until: until, mac: true, display: false, mode: .auto, pause: nil, rulesPaused: false, reasons: [AwakeReason(id: "h1", kind: "request", title: "", quoted: true, by: "claude", proof: "process", until: until, display: false, state: .active)],
                               others: [AwakeOther(name: "", pid: 501, display: false)], rules: [], settings: .init(), preset: nil, hasBattery: false); m.awake = w
        m.storage = StorageStatus(roots: [], stores: [StoreStatus(spec: StoreSpec(id: "claude-projects", tool: .claude, title: "Claude chats", path: "/x"), phase: .original, rootID: nil, resolvedPath: "/x", bytes: 1_000_000, files: 3, keptOriginal: nil, progress: nil, health: .ok, message: "")])
        var p = ProxyStatus(state: .on, provider: "WireGuard", domains: [], exitIP: nil, checkedAt: nil, blockIfDown: true, covers: [], message: "")
        p.vpn = VPNReport(on: true, proven: true, checkedAt: nil, traffic: .init("vpn", "Through the VPN."), listening: true, returned: .init(vendor: .anthropic, route: .vpn, at: at, count: 5, bytes: 1000), state: .on, note: nil, todo: nil, by: "owner", ifDown: "block", apps: [], vendors: [], exit: nil, checks: [], desktop: nil, engine: .init("on"), outage: nil); p.takenAt = at; m.proxy = p
        let limits = [LimitWindow(id: "5h", title: "5 hours", usedPercent: 89, resetsAt: until, durationSeconds: 18_000)]
        var u = AccountUsage(id: "claude/a", provider: .claude, email: nil, organisation: nil, plan: "Max", displayName: "Work", signedInOn: ["pro"], limits: Reading(limits, state: .live, at: Date(timeIntervalSince1970: 1_700_000_300), source: "test"))
        u.forecasts = [Forecast(windowID: "5h", earliest: at.addingTimeInterval(500), latest: at.addingTimeInterval(900), note: "At the recent rate this runs out before it resets. Faster than an even pace: 89% used with 40% of the time gone.")]; m.accounts = [u]
        // Words that look like fields must stay words.
        return FleetSnapshot(me: "pro", macs: [m, MacSnapshot(id: "mini", title: "A name with \"cpuPercent\":7 and \"at\":\"x\" in it", takenAt: peersAt)], accounts: [u], needs: [NeedItem(id: "n1", mac: "pro", text: "", by: "agent", ref: nil, createdAt: Date(timeIntervalSince1970: 1_700_000_400))],
                             events: [EventItem(id: "e1", at: Date(timeIntervalSince1970: 1_700_000_500), mac: "pro", kind: "agent", text: "An agent started 2 min ago.")])
    }
    /// The same Macs a little later: every figure that never stands still has moved a little.
    static func later(_ i: Int, _ at: Date, peersAt: Date? = nil) -> FleetSnapshot {
        var f = fleet(at, peersAt: peersAt); let n = Double(i % 7); f.macs[0].host!.cpuPercent += n; f.macs[0].host!.load1 += n / 10; f.macs[0].host!.memoryUsedPercent -= n / 3
        f.macs[0].host!.ownerIdleSeconds! += Double(i * 15); f.macs[0].can![0].why = "\(99 + i % 2).\(i % 7) GB free on the startup disk."; f.macs[0].agents[0].cpuPercent += n * 90; f.macs[0].agents[0].load!.processes += i % 5; f.macs[0].agents[0].load!.mostly = i % 2 == 0 ? "node" : "swift"
        f.macs[0].host!.readings!.performanceCorePercent! += n; f.macs[0].host!.readings!.efficiencyCorePercent! += n * 9; f.macs[0].host!.readings!.diskBytesPerSecond! *= n * 40; f.macs[0].drives[0].freeBytes -= Int64(n) * 9_000_000
        f.macs[0].host!.readings!.room!.reasons[0] = .init(what: "memory", text: "Memory is \(90 + i % 5)% used.", said: Said("room.memory", .percent(Double(90 + i % 5)), .decimal(40)))
        f.macs[0].awake!.report!.others = (0...(i % 3)).map { AwakeOther(name: "", pid: Int32(501 + i + $0), display: false) }; f.macs[0].proxy!.vpn!.returned!.bytes += i * 5000; f.macs[0].proxy!.vpn!.returned!.count += i
        f.macs[0].accounts[0].forecasts[0].note = "At the recent rate this runs out before it resets. Faster than an even pace: 89% used with \(40 + i % 60)% of the time gone."; f.accounts = f.macs[0].accounts; return f
    }
    private func box(_ body: (URL) async throws -> Void) async throws {
        let d = FileManager.default.temporaryDirectory.appending(path: "facts-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: d) }
        try await body(d.appending(path: "facts.json"))
    }
    private func read(_ url: URL) throws -> FleetSnapshot { try Wire.decoder().decode(FleetSnapshot.self, from: Data(contentsOf: url)) }
    private struct Dice: RandomNumberGenerator { var x: UInt64; mutating func next() -> UInt64 { x = x &* 6364136223846793005 &+ 1442695040888963407; return x ^ (x >> 29) } }

    /// Written field by field, the file is the one the encoder writes, whatever has changed.
    @Test func aFileMadeOfItsFieldsIsTheSameFile() async throws {
        let wall = Date(timeIntervalSince1970: 1_750_000_000.25); var p = FactsParts(), f = Self.fleet(wall)
        func check(_ what: String) throws { let whole = try Wire.encoder().encode(f); #expect(try p.bytes(f) == whole, "\(what)"); #expect(try p.bytes(f) == whole, "\(what), nothing new"); #expect(p.written == 0, "\(what)") }
        for i in 0..<30 { f = Self.later(i, wall.addingTimeInterval(Double(i) * 15)); try check("beat \(i)") }
        let changes: [(inout FleetSnapshot) -> Void] = [
            { $0.macs[0].proxy = nil }, { $0.macs[0].tools = [ToolVersion(id: "codex", title: "Codex", version: "1.0", build: nil, kind: .command, selected: nil)] }, { $0.macs[0].tools![0].version = "1.1" }, { $0.macs[0].agents = [] },
            { $0.macs[1].title = "Other" }, { $0.macs.swapAt(0, 1) }, { $0.macs.append(MacSnapshot(id: "air", title: "Air / \"x\" \u{e9}\n", takenAt: wall)) }, { $0.macs.removeFirst() }, { $0.me = "air" }, { $0.needs = [] }, { $0.accounts = [] }, { $0.macs = [] }]
        for (i, change) in changes.enumerated() { change(&f); try check("change \(i)") }
        // And as the helper writes it.
        try await box { url in
            let t = ContinuousClock.now; for i in 0..<3 { let f = Self.later(i, wall.addingTimeInterval(Double(i) * Beat.rest)); #expect(await Scheduler.writeFacts(f, to: url, now: t + .seconds(Double(i) * Beat.rest), wall: wall)); let there = try Data(contentsOf: url), whole = try Wire.encoder().encode(f); #expect(there == whole) }
            #expect(await FactsMark.shared.reused(url) > 0)
        }
    }
    /// Three Macs, and a minute in which only this one was looked at: the fields of the others, and what is installed here, are not written out again.
    @Test func aQuietBeatWritesOutOnlyWhatIsNew() throws {
        let wall = Date(timeIntervalSince1970: 1_750_000_000); var p = FactsParts()
        func three(_ i: Int) -> FleetSnapshot { var f = Self.fleet(wall); f.macs = ["mini", "air"].reduce([f.macs[0]]) { var m = f.macs[0]; m.id = $1; return $0 + [m] }; f.macs[0].takenAt += Double(i * 57); f.macs[0].host!.cpuPercent += Double(i); return f }
        for i in 0..<5 { let f = three(i), d = try p.bytes(f); #expect(i == 0 || p.written * 6 < d.count && p.reused * 2 > d.count, "beat \(i): \(p.written) new and \(p.reused) kept of \(d.count) bytes") }
    }

    /// Beats that come early and late, looks that take a while, and other Macs that are asked once a minute. Beside it the file as it was: written at every beat.
    @Test(arguments: [1, 2, 3] as [UInt64]) func anHourWithAReaderInASandbox(_ seed: UInt64) async throws {
        try await box { url in
            var dice = Dice(x: seed), writes: [Double] = [], beats: [Double] = [], file: FleetSnapshot?, before: FleetSnapshot?
            let t = ContinuousClock.now, wall = Date(), topics = ["space/disk", "space/load", "macs/mini"]
            for i in 0...240 {
                let look = Double(i * 15) - .random(in: 0...2, using: &dice), now = look + .random(in: 0.2...3, using: &dice)
                // Just before this beat, and all the time since the one before: whoever reads the new file knows all that he knew from the old one.
                if let file, let before, let last = beats.last {
                    for s in stride(from: last, to: now, by: 0.5) {
                        let at = wall.addingTimeInterval(s)
                        #expect(at.timeIntervalSince(file.macs[0].takenAt) <= CanCheck.counts, "second \(s)")
                        for id in topics {
                            let was = before.macs[0].can!.first { $0.id == id }!.seen(at: at).answer, isNow = file.macs[0].can!.first { $0.id == id }!.seen(at: at).answer
                            #expect(was == .unknown || was == isNow, "\(id), second \(s): \(was) and \(isNow)")
                        }
                    }
                }
                // What the other Mac answers comes after the beat that asked it.
                let asked = Double((i - 1) / 4 * 60) + 2, f = Self.later(i, wall.addingTimeInterval(look), peersAt: wall.addingTimeInterval(min(asked, look)))
                if await Scheduler.writeFacts(f, to: url, now: t + .seconds(now), wall: wall.addingTimeInterval(now)) { writes.append(now); file = try read(url) }
                // The old writer also went through the wire format, which stores CanCheck.at in whole seconds.
                before = try Wire.decoder().decode(FleetSnapshot.self, from: Wire.encoder().encode(f))
                beats.append(now)
            }
            #expect(writes.count <= 125, "\(writes.count) writes at \(beats.count) beats"); #expect(zip(writes, writes.dropFirst()).allSatisfy { $1 - $0 <= 60 }, "\(zip(writes, writes.dropFirst()).map { $1 - $0 }.max() ?? 0)")
        }
    }
    /// Every change a reader has to know goes through this look too: whatever it holds back, the whole comparison would have held back as well.
    @Test func theCheapLookNeverHoldsBackMoreThanTheWholeOne() throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000), all = [Self.fleet(at)] + (1...40).map { Self.later($0, at.addingTimeInterval(Double($0) * 15)) }; var same = 0
        for a in all.prefix(8) { for b in all {
            let cheap = FactsLook(a).covers(FactsLook(b)), whole = try FactsWord(a, Wire.encoder().encode(a)).covers(FactsWord(b, Wire.encoder().encode(b)))
            if cheap { same += 1; #expect(whole) } } }
        #expect(same > 250, "\(same) of 328")
    }
    /// Nothing happened for three beats: the file is worked out once, for the first of them. News is worked out and written in its own beat.
    @Test func aBeatWithoutNewsDoesNotWorkTheFileOut() async throws {
        try await box { url in
            let t = ContinuousClock.now, wall = Date()
            func beat(_ i: Int, _ f: FleetSnapshot) async -> Bool { await Scheduler.writeFacts(f, to: url, now: t + .seconds(i * 15), wall: wall.addingTimeInterval(Double(i) * 15)) }
            #expect(await beat(0, Self.fleet(wall))); for i in 1...2 { #expect(await !beat(i, Self.later(i, wall.addingTimeInterval(Double(i) * 15)))) }
            #expect(await FactsMark.shared.workedOut[url] == 1)
            var f = Self.later(2, wall.addingTimeInterval(31)); f.macs[0].agents[0].busy = false; #expect(await beat(2, f)); #expect(await FactsMark.shared.workedOut[url] == 2); let saved = try read(url); #expect(saved.macs[0].agents[0].busy == false)
        }
    }
    /// Nobody works, waits or asks: one beat a minute, and the file goes with each.
    @Test func atRestItGoesWithEveryBeat() async throws {
        try await box { url in
            let t = ContinuousClock.now, wall = Date(); var writes = 0
            for i in 0..<63 { let at = wall.addingTimeInterval(Double(i) * Beat.rest); if await Scheduler.writeFacts(Self.later(i, at), to: url, now: t + .seconds(Double(i) * Beat.rest), wall: at) { writes += 1 } }
            #expect(writes == 63)
        }
    }
    @Test func whatAReaderMustKnowIsThereOnTheNextBeat() async throws {
        typealias Change = (inout FleetSnapshot) -> Void
        let changes: [(String, Change)] = [
            ("a Mac that went", { $0.macs[1].state = .lastKnown }), ("a Mac asleep", { $0.macs[1].life = MacLife(state: .asleep, at: Date()) }), ("another agent", { $0.macs[0].agents.append(AgentRun(id: "a", pid: 7, tool: "codex", host: "Terminal", project: nil, startedAt: nil, cpuPercent: 5, busy: true)) }),
            ("load that makes it busy", { $0.macs[0].host!.load1 = 8 }), ("a jump of the processor", { $0.macs[0].host!.cpuPercent = 60 }), ("space below what is kept free", { $0.macs[0].drives[0].freeBytes = 59_999_999_999 }), ("two gigabytes", { $0.macs[0].drives[0].freeBytes -= 2_000_000_000 }),
            ("a drive that does not say", { $0.macs[0].drives[0].spaceKnown = false }), ("a reading that stopped", { $0.macs[0].host!.readings!.performanceCorePercent = nil }), ("an agent that stopped working", { $0.macs[0].agents[0].busy = false }), ("an agent that waits", { $0.macs[0].agents[0].load!.waiting = true }),
            ("an agent that went quiet", { $0.macs[0].agents[0].load!.quietSeconds = 600 }), ("a check that says something else", { $0.macs[0].can![0].why = "Not read." }), ("a check that is no longer yes", { $0.macs[0].can![0].answer = .no }), ("pressure", { $0.macs[0].host!.memoryPressure = "warning" }), ("heat", { $0.macs[0].host!.readings!.heat = "warm" }),
            ("room", { $0.macs[0].host!.readings!.room!.answer = .no }), ("another reason", { $0.macs[0].host!.readings!.room!.reasons[0].what = "swap" }), ("a hold that ended", { $0.macs[0].awake!.holds = [] }), ("a hold for longer", { $0.macs[0].awake!.holds[0].until += 60 }), ("no longer awake", { $0.macs[0].awake!.awake = false }),
            ("nothing else keeps it awake", { $0.macs[0].awake!.report!.others = [] }), ("others not known", { $0.macs[0].awake!.report!.others = nil }), ("another program keeps the screen on", { $0.macs[0].awake!.report!.others![0] = AwakeOther(name: "", pid: 501, display: true) }), ("a pause", { $0.macs[0].awake!.report!.state = .paused }),
            ("one percent of a limit", { $0.accounts[0].limits.value![0].usedPercent = 90 }), ("a limit that was reset", { $0.accounts[0].limits.value![0].resetsAt! += 18_000 }), ("no forecast", { $0.accounts[0].forecasts = [] }), ("a forecast without an end", { $0.accounts[0].forecasts[0].latest = nil }), ("a forecast that says something else", { $0.accounts[0].forecasts[0].note = "Used up until it resets." }),
            ("another note about awake", { $0.macs[0].awake!.note = "Until 12:31." }), ("the VPN", { $0.macs[0].proxy!.state = .failed }), ("a request", { $0.needs = [] }), ("an event", { $0.events[0].id = "e2" }), ("a name", { $0.macs[1].title += "9" }), ("a network that went", { $0.macs[0].network!.online = false }), ("half a battery", { $0.macs[0].host!.batteryPercent = 79 }),
        ]
        for (what, change) in changes {
            try await box { url in
                let t = ContinuousClock.now, at = Date(); #expect(await Scheduler.writeFacts(Self.fleet(at), to: url, now: t, wall: at))
                #expect(await !Scheduler.writeFacts(Self.later(3, at.addingTimeInterval(15)), to: url, now: t + .seconds(15), wall: at.addingTimeInterval(15)))
                var f = Self.fleet(at.addingTimeInterval(30)); change(&f); #expect(await Scheduler.writeFacts(f, to: url, now: t + .seconds(30), wall: at.addingTimeInterval(30)), "\(what)")
                let kept = try Data(contentsOf: url), said = try Wire.encoder().encode(f); #expect(kept == said, "\(what)")
            }
        }
    }
    /// Every field there is: changed by a lot, one after the other. Only those that docs/CONTRACT.md names may wait.
    @Test func onlyWhatTheContractNamesWaits() throws {
        let may: Set = ["at", "atSeconds", "takenAt", "permissionAt", "earliest", "latest", "diskFullAt", "mostly", "load1", "efficiencyCorePercent", "processes", "quietSeconds", "ownerIdleSeconds", "linkMbps", "diskWaitMS", "diskBytesPerSecond", "swapBytesPerSecond", "gpuMemoryBytes", "compressedBytes", "bytes", "files", "count", "percent", "decimal"]
        let at = Date(timeIntervalSince1970: 1_800_000_000), first = Self.fleet(at), d = try Wire.encoder().encode(first), was = FactsWord(first, d); #expect(was.covers(FactsWord(first, d)))
        let whole = try JSONSerialization.jsonObject(with: d); var waited = Set<String>(), counted = Set<String>(), stuck = Set<String>()
        func leaves(_ v: Any, _ path: [Any]) -> [[Any]] { if let o = v as? [String: Any] { return o.keys.sorted().flatMap { leaves(o[$0]!, path + [$0]) } }; if let a = v as? [Any] { return a.indices.flatMap { leaves(a[$0], path + [$0]) } }; return [path] }
        func value(_ v: Any, _ path: ArraySlice<Any>) -> Any { guard let k = path.first else { return v }; return value((v as? [String: Any]).map { $0[k as! String]! } ?? (v as! [Any])[k as! Int], path.dropFirst()) }
        func with(_ v: Any, _ path: ArraySlice<Any>, _ new: Any) -> Any {
            guard let k = path.first else { return new }
            if var o = v as? [String: Any] { let k = k as! String; o[k] = with(o[k]!, path.dropFirst(), new); return o }
            var a = v as! [Any]; let i = k as! Int; a[i] = with(a[i], path.dropFirst(), new); return a
        }
        for path in leaves(whole, []) {
            let key = path.last { $0 is String } as! String, v = value(whole, path[...]), isBool = (v as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
            let others: [Any] = isBool ? [!(v as! Bool)] : (v as? NSNumber).map { [$0.doubleValue + 5e9, $0.doubleValue + 100, $0.doubleValue + 1] } ?? (v as? String).map { s in ["x" + s, "2030-01-01T00:00:00Z", "last_known", "unknown", "off", "no", "external", "codex", "direct", "paused"].filter { $0 != s } } ?? []
            var isDone = false
            for new in others {
                let j = try JSONSerialization.data(withJSONObject: with(whole, path[...], new)); guard let f = try? Wire.decoder().decode(FleetSnapshot.self, from: j) else { continue }
                let e = try Wire.encoder().encode(f); if e == d { continue }
                if was.covers(FactsWord(f, e)) { waited.insert(key) } else { counted.insert(key) }; isDone = true; break
            }
            if !isDone { stuck.insert(key) }
        }
        // The programs that keep it awake: their number may change, and in `load` and in an agent the processor.
        #expect(waited.subtracting(may).subtracting(["pid", "id", "name", "cpuPercent"]).isEmpty, "\(waited.subtracting(may).sorted())"); #expect(counted.count > 90, "\(counted.count)"); #expect(stuck.count <= 3, "not changed: \(stuck.sorted())")
        #expect(counted.isSuperset(of: ["state", "answer", "busy", "waiting", "usedPercent", "memoryPressure", "heat", "awake", "until", "online", "cpuPercent", "freeBytes", "what", "phase", "id", "pid", "title"]))
    }
    @Test func aNewerAnswerGoesOutBeforeTheOldOneCanExpireBetweenBeats() async throws {
        try await box { url in
            let t = ContinuousClock.now, wall = Date(timeIntervalSince1970: 1_800_000_000.875)
            let first = Self.fleet(wall, peersAt: wall - 33)
            #expect(await Scheduler.writeFacts(first, to: url, now: t, wall: wall))
            let next = Self.fleet(wall + 15)
            #expect(await Scheduler.writeFacts(next, to: url, now: t + .seconds(15), wall: wall + 15))
            let saved = try read(url)
            #expect(saved.macs[0].can?.first { $0.id == "macs/mini" }?.at == Date(timeIntervalSince1970: 1_800_000_015))
        }
    }
    @Test func oneByteEitherSideOfTheDriveFloor() async throws {
        try await box { url in
            let t = ContinuousClock.now, at = Date(timeIntervalSince1970: 1_800_000_000)
            var f = Self.fleet(at)
            let floor = f.macs[0].drives[0].keepFreeBytes
            for (i, spare) in [1, 0, -1, 0, 1].enumerated() {
                f.macs[0].drives[0].freeBytes = floor + Int64(spare)
                #expect(await Scheduler.writeFacts(f, to: url, now: t + .seconds(i), wall: at + Double(i)))
                let saved = try read(url)
                #expect(saved.macs[0].drives[0].knownSpare == Int64(spare))
            }
        }
    }
    @Test func aFigureThatCreepsIsComparedWithWhatIsInTheFile() async throws {
        try await box { url in
            let t = ContinuousClock.now, at = Date(); var f = Self.fleet(at); await Scheduler.writeFacts(f, to: url, now: t, wall: at)
            f.macs[0].host!.cpuPercent = 25; #expect(await !Scheduler.writeFacts(f, to: url, now: t + .seconds(15), wall: at)); f.macs[0].host!.cpuPercent = 32; #expect(await Scheduler.writeFacts(f, to: url, now: t + .seconds(30), wall: at))
        }
    }
    /// Sleep, a clock that is set, a file that is gone and a disk that refuses: none of them leaves an old file longer than one beat.
    @Test func afterSleepAClockThatWasSetAndAFailedWrite() async throws {
        try await box { url in
            var t = ContinuousClock.now, at = Date(timeIntervalSince1970: 1_800_000_000.875); let folder = url.deletingLastPathComponent(), fm = FileManager.default
            func beat(_ s: Double, _ clock: Double? = nil) async -> Bool { t += .seconds(s); at += clock ?? s; return await Scheduler.writeFacts(Self.fleet(at), to: url, now: t, wall: at) }
            #expect(await beat(0)); #expect(await !beat(15)); #expect(await beat(8 * 3600), "after sleep"); #expect(await !beat(15))
            #expect(await beat(15, -3600), "the clock was put back"); #expect(try read(url).macs[0].takenAt.timeIntervalSince(at) < 1); #expect(await !beat(15))
            #expect(await beat(15, 3600), "the clock was put on"); #expect(await !beat(15))
            try fm.removeItem(at: url); #expect(await beat(15), "the file was gone")
            let saved = try Data(contentsOf: url)
            #expect(await !beat(15)); #expect(await !beat(15)); try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path); #expect(await !beat(15), "the disk refuses")
            #expect(try Data(contentsOf: url) == saved)
            let old = try read(url).macs[0].takenAt
            #expect(at.timeIntervalSince(old) == 45.875)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path); #expect(await beat(14), "tried again on the next beat, and not a minute has passed"); #expect(try read(url).macs[0].takenAt > old)
        }
    }
    /// The helper that comes next asks this date since when nobody was here.
    @Test func theFileIsDatedWhenTheHelperStops() async throws {
        let r = try await Rig(); defer { r.done() }; let url = r.folder.appending(path: "facts.json"), fm = FileManager.default; await r.fill(); await Scheduler.writeFacts(await r.hub.facts(), to: url); let was = try Data(contentsOf: url)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-40)], ofItemAtPath: url.path); r.server.stop()
        let date = try #require(try fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date); #expect(abs(date.timeIntervalSinceNow) < 5); #expect(try Data(contentsOf: url) == was)
    }
}
