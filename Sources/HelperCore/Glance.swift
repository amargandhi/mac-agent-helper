import Foundation

public struct Glance: Sendable, Equatable {
    public enum Why: String, Sendable { case disk, offline, memory, swap, heat, processor, simulator, battery, limits, power, unknown }
    public enum Net: String, Sendable { case cable, wifi, hotspot, none, unknown }
    public enum What: Sendable, Equatable { case life, need, noRoom, limitNear, batteryLow, roomAgain, needSettled, limitAgain, space, person, working, power, net, here, known }
    public struct Limit: Sendable, Equatable {
        public var fiveHour: Int?, week: Int?, resets: Date?
        public init(fiveHour: Int? = nil, week: Int? = nil, resets: Date? = nil) {
            self.fiveHour = fiveHour; self.week = week; self.resets = resets
        }
        fileprivate var full: Bool { fiveHour.map { $0 >= 90 } == true || week.map { $0 >= 90 } == true }
    }

    public var room: Room.Answer?, why: [Why]
    public var working: Int?, needs: Int?, needAt: Date?, spareBytes: Int64?
    public var person: Bool?, mains: Bool?, battery: Int?, net: Net?, here: Date? = nil      // here: until when somebody said it stays
    public var life: MacLife.State?, because: MacLife.Because?
    public var limits: [String: Limit]

    public init(room: Room.Answer? = nil, why: [Why] = [], working: Int? = nil, needs: Int? = nil, needAt: Date? = nil, spareBytes: Int64? = nil, person: Bool? = nil, mains: Bool? = nil, battery: Int? = nil, net: Net? = nil, life: MacLife.State? = nil, because: MacLife.Because? = nil, limits: [String: Limit] = [:]) {
        self.room = room; self.why = Array(why.prefix(2)); self.working = working; self.needs = needs; self.needAt = needAt; self.spareBytes = spareBytes
        self.person = person; self.mains = mains; self.battery = mains == true ? nil : battery; self.net = net
        self.life = life; self.because = because; self.limits = Self.plain(limits)
    }

    fileprivate static func plain(_ limits: [String: Limit]) -> [String: Limit] {
        let valid = limits.filter { $0.key.wholeMatch(of: #/[A-Za-z0-9_.:-]{1,80}/#) != nil }
        guard valid.count > 16 else { return valid }
        var kept: [String: Limit] = [:]
        for id in valid.keys.sorted().prefix(16) { kept[id] = valid[id] }
        return kept
    }

    public init(_ m: MacSnapshot, room: Room.Answer, why: [Why], sharesPerson: Bool, now: Date) {
        self.init()
        guard m.state == .live else { return }
        self.room = room; self.why = Array(why.prefix(2)); working = m.agents.filter(\.isWorking).count
        if m.needsState == .live {
            let due = m.needs.filter { $0.isDue(at: now) }
            needs = due.count; needAt = due.map(\.createdAt).max()
        }
        spareBytes = m.drives.startupDisk?.knownSpare
        if sharesPerson, let idle = m.host?.ownerIdleSeconds, idle.isFinite, idle >= 0 { person = idle < 300 }
        mains = m.condition?.onMains ?? m.host?.knownOnBattery.map { !$0 }
        if mains != true {
            let percent = m.condition?.batteryPercent ?? (m.host?.knownOnBattery == nil ? nil : m.host?.batteryPercent)
            if let percent, (0...100).contains(percent) { battery = percent }
        }
        if let kind = m.network?.connection?.kind {
            switch kind {
            case .ethernet, .thunderbolt: net = .cable
            case .wifi: net = .wifi
            case .hotspot: net = .hotspot
            case .none: net = Net.none
            case .unknown: net = .unknown
            }
        }
        here = m.here.flatMap { $0.holds(at: now) ? $0.until : nil }
        life = m.life?.state; because = m.life?.because
        func used(_ w: LimitWindow?) -> Int? {
            guard let p = w?.usedPercent, (0...100).contains(p) else { return nil }
            return Int(p)
        }
        for a in m.accounts where a.signedInOn.contains(m.id) && a.limits.state == .live {
            guard let windows = a.limits.value?.filter({ $0.extra != true && $0.isCurrent(at: now) }) else { continue }
            let five = windows.first { $0.id == "5h" }, week = windows.first { $0.id == "week" }
            guard five != nil || week != nil else { continue }
            // UsageKit joins the provider and hash with a slash, which cannot cross in a key.
            let prefix = a.provider.rawValue + "/"
            let native = a.id.hasPrefix(prefix) && a.id.dropFirst(prefix.count).wholeMatch(of: #/[0-9a-f]{10}/#) != nil
            let id = native ? Text.shortHash(a.id) : a.id
            limits[id] = .init(fiveHour: used(five), week: used(week), resets: five?.resetsAt)
        }
        limits = Self.plain(limits)
    }

    public var promise: Int {
        if mains == false || (mains == nil && battery != nil) || net == .hotspot { return 900 }
        return working.map { $0 > 0 } == true || person == true ? 1800 : 3600
    }

    private var knowsRoom: Bool { room != nil && room != .unknown }
    public static func matters(told o: Glance, now g: Glance) -> (urgent: Bool, what: What)? {
        if (g.life ?? .here) != (o.life ?? .here) { return (true, .life) }
        if let count = g.needs, count > 0 {
            if o.needs == nil || o.needs == 0 { return (true, .need) }
            if let last = o.needAt, let next = g.needAt, next > last { return (true, .need) }
        }
        if g.room == .no, o.room != .no { return (true, .noRoom) }
        if g.limits.contains(where: { $0.value.full && o.limits[$0.key]?.full != true }) { return (true, .limitNear) }
        if g.mains != true, let b = g.battery, b <= 20, o.mains == true || o.battery.map({ $0 > 20 }) != false { return (true, .batteryLow) }
        if o.room == .no, g.room == .yes || g.room == .tight { return (false, .roomAgain) }
        if g.needs == 0, let old = o.needs, old > 0 { return (false, .needSettled) }
        for (id, old) in o.limits {
            let new = g.limits[id]
            if old.full && new?.full != true { return (false, .limitAgain) }
            if let a = old.resets, let b = new?.resets, abs(b.timeIntervalSince(a)) > 600 { return (false, .limitAgain) }
        }
        if let a = o.spareBytes, let b = g.spareBytes {
            let (delta, overflow) = b.subtractingReportingOverflow(a)
            if overflow || delta.magnitude > max(2_000_000_000, a.magnitude / 10) { return (false, .space) }
        }
        if let a = o.person, let b = g.person, a != b { return (false, .person) }
        if let a = o.working, let b = g.working, (a == 0) != (b == 0) { return (false, .working) }
        if g.mains != o.mains { return (false, .power) }
        if g.net != o.net { return (false, .net) }
        if g.here != o.here { return (false, .here) }
        if g.knowsRoom != o.knowsRoom || (g.working == nil) != (o.working == nil) || (g.spareBytes == nil) != (o.spareBytes == nil) || (g.needs == nil) != (o.needs == nil) || (g.person == nil) != (o.person == nil) { return (false, .known) }
        return nil
    }
}

public struct GlanceLine: Sendable, Equatable {
    public var n: Int64, at: Date, holds: Int, glance: Glance
    public init(n: Int64, at: Date, holds: Int, glance: Glance) { self.n = n; self.at = at; self.holds = holds; self.glance = glance }

    private static let gb: Int64 = 1_000_000_000
    public func data() throws -> Data {
        func seconds(_ date: Date) -> Int64? { Int64(exactly: date.timeIntervalSince1970.rounded(.down)) }
        let g = glance
        var d: [String: Any] = ["n": n, "for": holds]
        d["t"] = seconds(at); d["room"] = g.room?.rawValue
        if !g.why.isEmpty { d["why"] = g.why.prefix(2).map(\.rawValue) }
        d["work"] = g.working; d["need"] = g.needs; d["needAt"] = g.needAt.flatMap(seconds)
        if let bytes = g.spareBytes {
            let (whole, rest) = bytes.quotientAndRemainder(dividingBy: Self.gb)
            d["spare"] = rest < 0 ? whole - 1 : whole
        }
        d["person"] = g.person; d["power"] = g.mains.map { $0 ? "mains" : "battery" }
        if g.mains != true, let b = g.battery, (0...100).contains(b) { d["bat"] = b / 5 * 5 }
        d["net"] = g.net?.rawValue; d["here"] = g.here.flatMap(seconds); d["life"] = g.life?.rawValue; d["because"] = g.because?.rawValue
        for (id, l) in Glance.plain(g.limits) {
            let values: [Int64?] = [l.fiveHour.map { Int64($0) }, l.week.map { Int64($0) }, l.resets.flatMap(seconds)]
            d["lim/" + id] = values.map { $0.map { $0 as Any } ?? NSNull() }
        }
        var data = try JSONSerialization.data(withJSONObject: d, options: [.sortedKeys, .withoutEscapingSlashes])
        data.append(10); return data
    }

    public init?(_ line: Data) {
        guard line.count <= 4096, line.last == 10, !line.dropLast().contains(10),
              let d = (try? JSONDepth.safeObject(with: line)) as? [String: Any] else { return nil }
        // Foundation also bridges true and false to numbers.
        func number(_ value: Any?) -> Int64? {
            guard let x = value as? NSNumber, CFGetTypeID(x) != CFBooleanGetTypeID() else { return nil }
            return Int64(x.stringValue)
        }
        func count(_ value: Any?) -> Int? {
            guard let x = number(value), x >= 0 else { return nil }
            return Int(exactly: x)
        }
        func percent(_ value: Any?) -> Int? { count(value).flatMap { $0 <= 100 ? $0 : nil } }
        func date(_ value: Any?) -> Date? {
            guard let t = number(value), let seconds = Double(exactly: t) else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }
        guard let n = number(d["n"]), n >= 0, let at = date(d["t"]), let holds = count(d["for"]) else { return nil }
        var g = Glance()
        g.room = (d["room"] as? String).flatMap(Room.Answer.init(rawValue:))
        if let why = d["why"] as? [String] { g.why = why.prefix(2).map { Glance.Why(rawValue: $0) ?? .unknown } }
        g.working = count(d["work"]); g.needs = count(d["need"]); g.needAt = date(d["needAt"])
        if let spare = number(d["spare"]) {
            let (bytes, overflow) = spare.multipliedReportingOverflow(by: Self.gb)
            if !overflow { g.spareBytes = bytes }
        }
        if let p = d["person"] as? NSNumber, CFGetTypeID(p) == CFBooleanGetTypeID() { g.person = p.boolValue }
        switch d["power"] as? String { case "mains": g.mains = true; case "battery": g.mains = false; default: break }
        if g.mains != true { g.battery = percent(d["bat"]) }
        g.net = (d["net"] as? String).flatMap(Glance.Net.init(rawValue:))
        g.here = date(d["here"])
        g.life = (d["life"] as? String).flatMap(MacLife.State.init(rawValue:))
        g.because = (d["because"] as? String).flatMap(MacLife.Because.init(rawValue:))
        for (key, value) in d where key.hasPrefix("lim/") {
            guard let values = value as? [Any], values.count == 3 else { continue }
            g.limits[String(key.dropFirst(4))] = .init(fiveHour: percent(values[0]), week: percent(values[1]), resets: date(values[2]))
        }
        g.limits = Glance.plain(g.limits)
        self.init(n: n, at: at, holds: holds, glance: g)
    }
}
