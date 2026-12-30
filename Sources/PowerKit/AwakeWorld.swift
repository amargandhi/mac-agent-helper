import Foundation
import HelperCore

/// Everything a condition or a limit is judged by, read at one moment. nil always means "not known", never "no".
struct AwakeWorld: Sendable, Equatable {
    struct Screens: Sendable, Equatable { var count: Int, external: Bool, mirrored: Bool }
    struct Net: Sendable, Equatable { var wifi: Bool, ethernet: Bool }
    struct Power: Sendable, Equatable { var battery: Bool, mains: Bool?, charging: Bool?, percent: Int? }      // battery: this Mac has one
    enum Heat: Int, Sendable { case normal, warm, serious, critical }
    var apps: Set<String>? = nil, front: String? = nil, frontKnown = false
    var drives: Set<String>? = nil, screens: Screens? = nil, net: Net? = nil, wifiName: String? = nil
    var vpns: [String: Bool?] = [:]                 // id -> connected. A missing one was not found
    var lid: AwakeLid?
    var power: Power? = nil, heat: Heat = .normal, lowPower = false
    var jobs: [String: Bool]? = nil                       // id -> still running
    var looking: Set<String> = []                         // copies asked for before a restart and not seen again yet
    struct Audio: Sendable, Equatable { var external: Bool, output: String? = nil, playing: Bool? = nil }      // output: nil when there is none
    var audio: Audio? = nil, usb: Set<String>? = nil, bluetooth: Set<String>? = nil, bluetoothNote: String? = nil      // bluetooth: the ones that are connected
    var busy: [Int: Double] = [:], idle: TimeInterval? = nil, addresses: [String]? = nil, dns: [String]? = nil        // busy: minutes -> percent over that time
    var titles: [String: String] = [:]              // condition id -> what to call it
    var calendar = Calendar.autoupdatingCurrent
}

/// Decides what is held and why. It reads nothing and holds nothing itself, so every case can be tested with a made-up clock.
struct AwakeLogic: Sendable {
    /// One session or request.
    struct Item: Codable, Sendable, Equatable, Identifiable {
        var id: String, isRequest: Bool, reason: String, by: String, who: String, proof: String, person: Bool, startedAt: Date, until: Date? = nil
        var condition: String? = nil, display: Bool? = nil, preset = false, paused = false, pid: Int32? = nil, pidStarted: Double? = nil, jobFile: String? = nil, agentPid: Int32? = nil, agentStarted: Double? = nil, boot: String
        /// When its time is up on a clock nobody can set (seconds since this Mac started, sleep included). `until` says the same on the wall clock and is put right when that is changed.
        var runsOut: Double? = nil
        /// The most an agent may have, also when it named an end time.
        var capped: Double? = nil
    }
    struct Want: Equatable { var id: String, name: String, until: Date?, display: Bool
        /// The name macOS shows to every program on this Mac. What somebody wrote does not belong there, so it is the id.
        var shown: String { ["always", "timer", "auto"].contains(id) ? name : id } }
    struct Outcome { var reasons: [AwakeReason] = [], rules: [AwakeRule] = [], pause: AwakePause?, ended: [String] = [], next: Date?, wants: [Want] = [], unchecked = false }

    static let cool: TimeInterval = 120
    var signs = WorkSigns()
    var agentsReadAt: Date? { signs.agentsReadAt }
    var autoPaused = false, rulesOff: Set<String> = []      // paused until they next stop matching
    var hot = false, lowBattery = false                     // kept over a restart of the helper
    private var coolSince: Double?, pauseSince: Date?, pauseWhy: String?

    // MARK: Conditions
    func match(_ text: String, _ w: AwakeWorld, now: Date, pidStarted: Double? = nil, started: (Int32) -> ProcessLook.Life) -> AwakeMatch {
        guard let c = try? AwakeCondition(text) else { return AwakeMatch(id: text, kind: "unknown", title: Text.safe(text, max: 60), match: .unknown, note: "This version does not know this condition.") }
        var note: String?, m: AwakeMatch.Answer = .unknown
        func yes(_ b: Bool?) -> AwakeMatch.Answer { b.map { $0 ? .yes : .no } ?? .unknown }
        switch c {
        case .agent(let t):
            let working = t == "any" ? !tools(now).isEmpty : tools(now).contains(t)
            m = working ? .yes : agentsReadAt.map { (0..<WorkSigns.blind).contains(now.timeIntervalSince($0)) } == true ? .no : .unknown; if m == .unknown { note = "Agents not read lately." }
        case .app(let b): m = yes(w.apps?.contains(b))
        case .front(let b): m = w.frontKnown ? yes(w.front == b) : .unknown
        case .pid(let p): switch started(p) { case .running(let s): m = yes(pidStarted.map { abs(s - $0) < 5e-7 } ?? false); case .gone: m = .no; case .failed: note = "Couldn’t check the process." }      // the same number with another start time is another process
        case .job(let j): m = w.looking.contains(j) ? .unknown : yes(w.jobs.map { $0[j] == true }); if m == .unknown { note = "Looking for this copy." }
        case .drive(let d): m = yes(w.drives?.contains(d)); if m == .unknown { note = "Drives not read yet." }
        case .external: m = yes(w.screens?.external)
        case .mirror: m = yes(w.screens?.mirrored)
        case .screens(let n): m = yes(w.screens.map { $0.count == n })
        case .wifi: m = yes(w.net?.wifi)
        case .ethernet: m = yes(w.net?.ethernet)
        case .wifiName(let n): m = w.net?.wifi == false ? .no : yes(w.wifiName.map { $0 == n }); if m == .unknown { note = "Network name unavailable. Allow Location, or choose Wi-Fi." }
        case .vpn(let v): m = yes(w.vpns[v] ?? nil); if m == .unknown { note = "VPN status unavailable. Choose another condition." }
        case .mains: m = yes(w.power.flatMap { $0.battery ? $0.mains : true })
        case .battery: m = yes(w.power.flatMap { $0.battery ? $0.mains.map { !$0 } : false })
        case .charging: m = yes(w.power.flatMap { $0.battery ? $0.charging : false })
        case .above(let n): m = yes(w.power.flatMap { $0.battery ? $0.percent.map { $0 > n } : false }); if m == .unknown { note = "Battery unknown." }
        case .schedule(let s): m = yes(s.state(at: now, w.calendar).on)
        case .playing: m = yes(w.audio.flatMap { $0.output == nil ? false : $0.playing })
        case .otherOutput: m = yes(w.audio?.external)
        case .output(let d): m = yes(w.audio.map { $0.output == d })
        case .usb(let d): m = yes(w.usb?.contains(d))
        case .bluetooth(let d): m = yes(w.bluetooth?.contains(d)); if m == .unknown { note = w.bluetoothNote }
        case .processor(let n, let t): m = yes(w.busy[t].map { $0 >= Double(n) }); if m == .unknown { note = "Measured for \(t == 1 ? "1 minute" : "\(t) minutes") first." }
        case .idle(let n): m = yes(w.idle.map { $0 >= Double(n) * 60 }); if m == .unknown { note = "Nobody is signed in to the screen of this Mac." }
        case .used(let n): m = yes(w.idle.map { $0 < Double(n) * 60 }); if m == .unknown { note = "Nobody is signed in to the screen of this Mac." }
        case .address(let a): m = yes(w.addresses?.contains(where: a.contains))
        case .dns(let d): m = yes(w.dns?.contains(d))
        }
        if m == .unknown, note == nil { note = "Not read yet." }
        return AwakeMatch(id: c.id, kind: c.kind, title: Self.title(c, w), match: m, note: note)
    }
    static func title(_ c: AwakeCondition, _ w: AwakeWorld) -> String {
        if let t = w.titles[c.id] { return Text.safe(t, max: 60) }
        return switch c {
        case .agent(let t): t == "any" ? "Any agent working" : (Provider(rawValue: t)?.title ?? t) + " working"
        case .app(let b), .front(let b): Text.safe(b, max: 60)
        case .pid(let p): "Process \(p)"
        case .job(let j): ["move": "Moving chats", "backup": "Saving chats", "sync": "Sync"][j] ?? "Copy"
        case .drive(let d): Text.safe(d, max: 60)
        case .external: "External display"; case .mirror: "Mirrored display"; case .screens(let n): n == 1 ? "One display" : "\(n) displays"
        case .wifi: "Wi-Fi"; case .ethernet: "Ethernet"; case .wifiName(let n): Text.safe(n, max: 40); case .vpn: "VPN"
        case .mains: "Connected to power"; case .battery: "On battery"; case .charging: "Charging"; case .above(let n): "Battery above \(n)%"
        case .schedule(let s): s.title
        case .playing: "Sound playing"; case .otherOutput: "Headphones or another sound output"; case .output(let d): "Sound through " + Text.safe(d, max: 40)
        case .usb(let d): "USB device " + Text.safe(d, max: 20); case .bluetooth(let d): "Bluetooth device " + Text.safe(d, max: 20)
        case .processor(let n, let t): "Processor at \(n)% for \(t) min"; case .idle(let n): "Not used for \(n) min"; case .used(let n): "Used in the last \(n) min"
        case .address(let a): (a.isRange ? "Address in " : "Address ") + a.text; case .dns(let d): "DNS " + Text.safe(d, max: 50)
        }
    }
    /// When a condition will change by itself, if that can be known.
    static func due(_ text: String, _ w: AwakeWorld, _ now: Date) -> Date? {
        switch try? AwakeCondition(text) {
        case .schedule(let s): s.state(at: now, w.calendar).next
        case .idle(let n), .used(let n): w.idle.map { now.addingTimeInterval(Double(n) * 60 - $0) }
        default: nil
        }
    }
    func tools(_ now: Date) -> [String] { signs.count(now).tools }
    mutating func feed(_ working: Set<String>, readAt: Date, work: [AwakeWork] = [], complete: Bool = true) {
        signs.feed(working, at: readAt, work: work, complete: complete)
    }
    /// `by`: what somebody has set the clock on or back since the last look.
    mutating func clockMoved(_ now: Date, by: TimeInterval = 0) { signs.clockMoved(now, by: by); if by != 0 { pauseSince = pauseSince.map { $0 + by } } }

    // MARK: Limits
    private mutating func limit(_ s: AwakeSettings, _ w: AwakeWorld, up: Double) -> (why: String, word: String, clears: String)? {
        if w.heat.rawValue >= AwakeWorld.Heat.serious.rawValue { hot = true; coolSince = nil } else if hot {
            let since = coolSince ?? up; coolSince = since; if up - since >= Self.cool { hot = false; coolSince = nil }
        }
        var low: (String, String, String)?
        if let most = s.battery, let p = w.power, p.battery, p.mains != true {
            let back = min(100, most + 5), clears = "Connect power, or charge to \(back)%."
            if let now = p.percent, p.mains != nil { lowBattery = now <= most || lowBattery && now < back; if lowBattery { low = ("battery", "Battery \(now)%", clears) } } else { lowBattery = true; low = ("battery_unknown", "Battery unknown", clears) }
        } else if let most = s.battery, w.power == nil { lowBattery = true; low = ("battery_unknown", "Battery unknown", "Connect power, or charge to \(min(100, most + 5))%.") } else { lowBattery = false }
        if hot { return ("heat", "Mac too hot", "Clears after two cooler minutes.") }
        if s.mainsOnly, w.power?.battery != false, w.power?.mains != true { return ("mains", "On battery", "Connect power.") }
        if let low { return low }
        return s.lowPower && w.lowPower ? ("low_power", "Low Power Mode", "Turn off Low Power Mode.") : nil
    }

    // MARK: Everything together
    mutating func step(mode: AwakeMode, timer: Date?, kept: AwakeKept, items: [Item], world w: AwakeWorld, boot: String, now: Date, up: Double? = nil, started: (Int32) -> ProcessLook.Life) -> Outcome {
        var out = Outcome(), soon: [Date] = []; let s = kept.settings, off = mode == .off
        let up = up ?? now.timeIntervalSince1970, limited = limit(s, w, up: up)
        if let l = limited { if pauseWhy != l.why { pauseSince = now; pauseWhy = l.why }; out.pause = AwakePause(why: l.why, word: l.word, since: pauseSince ?? now, clears: l.clears) } else { pauseSince = nil; pauseWhy = nil }
        if let c = coolSince { soon.append(now.addingTimeInterval(c + Self.cool - up)) }
        func state(_ paused: Bool, _ m: AwakeMatch? = nil) -> AwakeReason.State { off ? .off : paused ? .paused : m?.match == .unknown ? .waiting : limited != nil ? .limited : .active }
        func add(_ r: AwakeReason, name: String) { out.reasons.append(r); if r.state == .active { out.wants.append(Want(id: r.id, name: name, until: r.until, display: r.display)) } }

        signs.settings = s
        let lit = s.screen == .work ? signs.screen(now) : nil, display = s.display || lit != nil; if let lit { soon.append(lit) }
        if mode == .on { add(AwakeReason(id: "always", kind: "always", title: "Always", by: "owner", proof: "owner", display: display, state: state(false)), name: "Keep awake · Always") }
        if mode == .timed, let timer, timer > now { soon.append(timer); add(AwakeReason(id: "timer", kind: "timer", title: "Timer", by: "owner", proof: "owner", until: timer, display: display, state: state(false), can: ["extend", "end"]), name: "Keep awake · Timer") }
        let work = signs.count(now); soon += work.due
        if work.all.isEmpty, agentsReadAt != nil { autoPaused = false }
        if let reason = work.reason(autoPaused, state(autoPaused), display, now: now) {
            add(reason, name: "Keep awake · Automatic")
        }
        for i in items {
            let m = i.condition.map { match($0, w, now: now, pidStarted: i.pidStarted, started: started) }
            // A named job decides by itself. Anything else also ends with the agent that asked, so a dead agent leaves nothing behind.
            func life(_ pid: Int32?, _ since: Double?) -> AwakeMatch.Answer { pid.map { match("pid:\($0)", w, now: now, pidStarted: since, started: started).match } ?? .yes }
            let job = i.pid != nil || i.condition?.hasPrefix("job:") == true, alive = i.condition == nil && i.pid != nil ? life(i.pid, i.pidStarted) : job ? .yes : life(i.agentPid, i.agentStarted), gone = alive == .no
            if alive == .unknown { out.unchecked = true }
            guard i.boot == boot, i.until.map({ $0 > now }) ?? true, i.runsOut.map({ $0 > up }) ?? true, i.capped.map({ $0 > up }) ?? true, !gone, m?.match != .no else { out.ended.append(i.id); continue }
            if let u = i.until { soon.append(u) }; for e in [i.runsOut, i.capped].compactMap({ $0 }) { soon.append(now.addingTimeInterval(e - up)) }
            if let m, let n = Self.due(m.id, w, now) { soon.append(n) }
            add(AwakeReason(id: i.id, kind: i.isRequest ? "request" : "session", title: i.reason.isEmpty ? m?.title ?? (i.until == nil ? "Until stopped" : "Timer") : i.reason, quoted: !i.reason.isEmpty, by: i.by, proof: i.proof, startedAt: i.startedAt, until: i.until, while: m, display: i.display ?? display, state: state(i.paused, m), can: [i.paused ? "resume" : "pause"] + (i.until == nil ? [] : ["extend"]) + ["edit", "end"]), name: i.reason.isEmpty ? "timer" : i.reason)
        }
        for r in kept.rules {
            let when = r.when.map { match($0, w, now: now, started: started) }
            let all: AwakeMatch.Answer = when.isEmpty || when.contains { $0.match == .no } ? .no : when.contains { $0.match == .unknown } ? .unknown : .yes
            if all == .no { rulesOff.remove(r.id) }
            soon += r.when.compactMap { Self.due($0, w, now) }
            let paused = kept.rulesPaused || rulesOff.contains(r.id)
            let st: AwakeRule.State = off ? .off : paused ? .paused : all == .no ? .waiting : all == .unknown ? .unknown : limited != nil ? .limited : .active
            out.rules.append(AwakeRule(id: r.id, name: r.name, when: when, display: r.display, state: st, by: r.by, at: r.at))
            if all == .yes { add(AwakeReason(id: r.id, kind: "rule", title: r.name, quoted: true, by: r.by, proof: r.person ? "owner" : "claimed", display: r.display ?? display, state: state(paused), can: kept.rulesPaused ? [] : [paused ? "resume" : "pause"]), name: r.name) }
        }
        rulesOff.formIntersection(kept.rules.map(\.id))
        let rank: [AwakeReason.State: Int] = [.active: 0]
        out.reasons = out.reasons.enumerated().sorted { (rank[$0.element.state] ?? 1, $0.offset) < (rank[$1.element.state] ?? 1, $1.offset) }.map(\.element)
        out.next = soon.filter { $0 > now }.min(); return out
    }

    /// The line under Keep awake.
    static func word(_ reasons: [AwakeReason], mode: AwakeMode, limited: Bool, others: [AwakeOther]?) -> (AwakeReport.State, String, Date?) {
        if mode == .off { return (.off, "Off", nil) }
        let on = reasons.filter { $0.state == .active }
        if reasons.contains(where: { $0.state == .unconfirmed }) { return (.unknown, "Unknown", nil) }
        if on.count > 1 { return (.active, "\(on.count) reasons", nil) }
        if let r = on.first { return (.active, r.quoted ? "“\(Text.safe(r.title, max: 24))”" : r.title, r.until) }
        if !reasons.isEmpty { return reasons.allSatisfy { $0.state == .waiting } ? (.unknown, "Unknown", nil) : (.paused, "Paused", nil) }
        guard let others else { return (.unknown, "Unknown", nil) }
        return others.isEmpty ? (.idle, "Automatic", nil) : (.other, "Other app", nil)
    }
}
