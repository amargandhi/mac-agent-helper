import Foundation

/// What one item of the menu bar says now: a value and how sure it is, never a sentence. Every screen, and the command line, makes its own words and drawing of it.
public struct StripReading: Codable, Sendable, Equatable, Identifiable {
    public enum Switch: String, Codable, Sendable { case on, off, starting, failed }
    public enum Value: Codable, Sendable, Equatable {
        case unknown
        /// 0...100.
        case percent(Double)
        case until(Date)
        /// On track to be all used by its reset, or this much of it would be left over.
        case onTrack, unused(percent: Double)
        case tokens(Int), count(Int)
        /// An estimate by API prices, and whether it is only the least it can be.
        case cost(UsageCost)
        case bytes(free: Int64, of: Int64)
        /// Whole degrees Celsius.
        case celsius(Double)
        case state(Switch)
    }
    /// `StripItem.words`.
    public var id: String
    public var value: Value
    /// 0...1, for a bar or a ring. nil: not known, or nothing to fill.
    public var share: Double?
    /// The account the figure was taken from, which is the one used most where the item is about several, and its provider and limit.
    public var account: String?, provider: String?, window: String?
    /// The Mac it is about, by its real id. nil for the rest, and for one that is not on the list.
    public var mac: String?
    public init(id: String, value: Value = .unknown) { self.id = id; self.value = value }
    public var item: StripItem? { StripItem(id) }
    public var isKnown: Bool { value != .unknown }
}

/// Turns a snapshot into the readings of the menu bar, in the owner's order. Nothing is read or kept here.
public struct StripReader: Sendable {
    public var fleet: FleetSnapshot?, now: Date
    /// False while the helper does not answer, or its last word is too old: then nothing is known.
    public var isCurrent = true
    /// `UsageReport.tokensToday`, which is asked for apart from the snapshot.
    public var tokens: Int?
    /// `UsageReport.costToday`, from the same report.
    public var cost: UsageCost?
    /// Accounts the owner has hidden from the lists. They are left out where an item is about all accounts.
    public var hidden: Set<String> = []
    /// By account. The snapshot only has them when they were asked for, so whoever shows them keeps the last ones.
    public var paces: [String: [LimitPace]] = [:]
    public init(_ fleet: FleetSnapshot?, now: Date = Date()) { self.fleet = fleet; self.now = now }

    public func readings(_ strip: MenuStrip) -> [StripReading] { strip.items.map(reading) }
    public func reading(_ i: StripItem) -> StripReading {
        switch i.kind.about { case .all: whole(i); case .limit: limit(i); case .mac: mac(i) }
    }
    private func whole(_ i: StripItem) -> StripReading {
        var r = StripReading(id: i.id); guard isCurrent, let fleet else { return r }
        switch i.kind {
        case .tokens: if let tokens { r.value = .tokens(tokens) }
        case .cost: if let cost, cost.usd != nil { r.value = .cost(cost) }
        // A Mac that is silent may have some, so the total is not known.
        case .agents: if !fleet.macs.isEmpty, fleet.macs.allSatisfy({ $0.state == .live }) { r.value = .count(fleet.macs.reduce(0) { $0 + $1.agents.count(where: \.isWorking) }) }
        default: break
        }
        return r
    }

    // MARK: Limits
    public func accounts(_ of: String) -> [AccountUsage] {
        let all = fleet?.accounts ?? []
        if of == StripItem.highest { return all.filter { !hidden.contains($0.id) } }
        return Provider(rawValue: of).map { p in all.filter { $0.provider == p } } ?? all.filter { $0.id == of }
    }
    /// By its name, else by how long it lasts: some makers have a name of their own for it.
    private static func windows(_ w: StripItem.Window, _ all: [LimitWindow]) -> [LimitWindow] {
        guard w != .most else { return all }
        let id = w == .week ? "week" : "5h", length = w == .week ? 604_800.0 : 18_000; if let i = all.first(where: { $0.id == id }) { return [i] }
        return all.filter { $0.durationSeconds.map { abs($0 - length) < length * 0.1 } ?? false }
    }
    private func limit(_ i: StripItem) -> StripReading {
        var r = StripReading(id: i.id); let mine = accounts(i.of)
        r.provider = Provider(rawValue: i.of)?.rawValue ?? mine.first?.provider.rawValue ?? i.of.split(separator: "/").first.flatMap { Provider(rawValue: String($0))?.rawValue }
        guard isCurrent else { return r }
        let all = mine.filter { $0.limits.state == .live }.flatMap { a in Self.windows(i.window, a.limits.value ?? []).compactMap { w in w.isCurrent(at: now) ? w.usedPercent.map { (account: a, window: w, used: min(100, max(0, $0))) } : nil } }
        guard let hit = all.max(by: { $0.used < $1.used }) else { return r }
        r.account = hit.account.id; r.provider = hit.account.provider.rawValue; r.window = hit.window.id
        switch i.kind {
        case .used: r.value = .percent(hit.used); r.share = hit.used / 100
        case .left: let l = 100 - hit.used.rounded(.down); r.value = .percent(l); r.share = l / 100
        case .reset: if let at = hit.window.resetsAt { r.value = .until(at); r.share = hit.window.elapsedPercent(at: now).map { $0 / 100 } }
        default:
            r.value = pace(hit.account, hit.window)
            switch r.value { case .onTrack: r.share = 1; case .unused(let n): r.share = 1 - n / 100; default: break }
        }
        return r
    }
    /// The helper's own answer. Less than 3% left over counts as all used.
    private func pace(_ a: AccountUsage, _ w: LimitWindow) -> StripReading.Value {
        guard let p = (a.paces ?? paces[a.id])?.first(where: { $0.windowID == w.id }) else { return .unknown }
        if p.code == .usedUp || p.cappedBy != nil { return .onTrack }
        if let l = p.leftAtReset { return l >= 3 ? .unused(percent: min(100, l)) : .onTrack }
        return [.willUse, .onPace, .short].contains(p.code) ? .onTrack : .unknown
    }

    // MARK: Macs
    public func mac(of i: StripItem) -> MacSnapshot? { i.of == StripItem.me ? fleet?.macs.first { $0.id == fleet?.me } ?? fleet?.macs.first : fleet?.macs.first { $0.id == i.of } }
    private func mac(_ i: StripItem) -> StripReading {
        var r = StripReading(id: i.id); let any = mac(of: i); r.mac = any?.id
        guard isCurrent, let m = any, m.state == .live else { return r }
        func percent(_ v: Double?) { if let v { let v = min(100, max(0, v)); r.value = .percent(v); r.share = v / 100 } }
        switch i.kind {
        case .cpu: percent(m.host?.knownCPU)
        case .gpu: percent(m.host?.readings?.gpuPercent)
        case .memory: percent(m.host?.knownMemoryUsed)
        // A bar is full at 110 degrees, as on the page of live readings.
        case .temperature: if let c = m.host?.readings?.temperatureC { r.value = .celsius(c.rounded()); r.share = min(1, max(0, c / 110)) }
        case .battery: percent(m.host?.batteryPercent.map(Double.init))
        case .free: if let d = m.drives.first(where: { $0.kind == .internal }), let f = d.knownFree { r.value = .bytes(free: f, of: d.totalBytes); r.share = d.totalBytes > 0 ? min(1, max(0, 1 - Double(f) / Double(d.totalBytes))) : nil }
        case .awake: if let a = m.awake { r.value = .state(a.awake ? .on : .off) }
        case .vpn: if let p = m.proxy { let s: StripReading.Switch = switch p.state { case .on: .on; case .starting: .starting; case .failed: .failed; case .off, .notConfigured: .off }; r.value = .state(s) }
        default: break
        }
        return r
    }
}

extension UsageReport {
    /// Today's tokens, only while they are whole on every Mac and no older than six minutes.
    public func tokensToday(now: Date = Date()) -> Int? { isWholeToday(now) ? total.tokens.total : nil }
    /// What they come to by API prices, by the same rule. nil when none of them has a price; `isFloor` when only a part has.
    public func costToday(now: Date = Date()) -> UsageCost? { isWholeToday(now) && total.cost.usd != nil ? total.cost : nil }
    private func isWholeToday(_ now: Date) -> Bool {
        guard query.range == .today, zone == TimeZone.current.identifier, now >= from, Calendar.current.isDate(from, inSameDayAs: now), now.timeIntervalSince(to) < 360, (adding ?? 0) == 0,
              coverage.covers(from, to, now: now), coverage.macs.allSatisfy({ $0.state == .live && $0.filesLeft == 0 }) else { return false }
        return true
    }
}

extension MenuStrip {
    /// Ready-made rows, for the accounts and the Mac there are now.
    public enum Preset: String, Codable, Sendable, CaseIterable { case simple, limits, mac, everything }
    public init(_ p: Preset, _ fleet: FleetSnapshot?) {
        // Only providers and limits that have figures at all: one that never says how much is used would be a dash for ever.
        func windows(_ a: AccountUsage) -> [LimitWindow] { (a.limits.value ?? []).filter { $0.usedPercent != nil } }
        var seen = Set<Provider>(); let all = fleet?.accounts ?? [], providers = all.filter { !windows($0).isEmpty && seen.insert($0.provider).inserted }.map(\.provider.rawValue)
        func both(_ p: String) -> [StripItem] {
            let ids = Set(all.filter { $0.provider.rawValue == p }.flatMap(windows).map(\.id)), has = [StripItem.Window.hours, .week].filter { ids.contains($0 == .week ? "week" : "5h") }
            return has.isEmpty ? [.init(.used, of: p)] : has.map { .init(.used, of: p, window: $0) }
        }
        let me = fleet.flatMap { f in f.macs.first { $0.id == f.me } ?? f.macs.first }, face = StripItem(.face)
        // With one account of a provider its two limits are of use. With more, the fullest of each provider is.
        switch p {
        case .simple: self.init()
        case .limits: self.init([face] + (providers.isEmpty ? [StripItem(.used)] : providers.prefix(4).map { StripItem(.used, of: $0) }))
        case .mac: self.init([face, .init(.cpu), .init(.gpu), .init(.memory)] + (me?.host?.batteryPercent == nil ? [] : [.init(.battery)]))
        case .everything: self.init([face] + providers.prefix(3).flatMap(both) + [.init(.cpu), .init(.gpu), .init(.memory), .init(.free), .init(.tokens), .init(.agents)], twoLines: true)
        }
    }
    /// Colours are the owner's own and do not make it another row.
    public func preset(_ fleet: FleetSnapshot?) -> Preset? { Preset.allCases.first { let p = MenuStrip($0, fleet); return p.words == words && p.twoLines == twoLines } }
}

/// How many items have room. The menu bar grows from the right, so what counts is how far the item's right end is from the notch.
public enum StripRoom {
    /// A screen from left to right, and where its part right of the notch begins. Without a notch there are the menus of the app in front, which are given the left half.
    public struct Screen: Sendable, Equatable { public var from: Double, to: Double, notchEnds: Double?
        public init(from: Double, to: Double, notchEnds: Double? = nil) { self.from = from; self.to = to; self.notchEnds = notchEnds } }
    /// The same row is on every screen, so the smallest room counts. nil: nobody can say, as before the item has a place.
    public static func room(rightEnd: Double, screens: [Screen]) -> Double? {
        guard let on = screens.first(where: { rightEnd > $0.from && rightEnd <= $0.to + 1 }) else { return nil }
        let apart = on.to - rightEnd
        return screens.map { s in s.to - apart - (s.notchEnds ?? (s.from + s.to) / 2) }.min().map { max(0, $0) }
    }
    /// Coming back needs a little more room than staying, so that nothing comes and goes at the edge.
    public static let spare = 14.0
    /// The indices that stay. The last ones go first, and the face stays to the end. `width`: of a row with these, `now`: how many there are at present.
    public static func fitting(_ items: [StripItem], room: Double?, now: Int?, width: ([Int]) -> Double) -> [Int] {
        var stay = Array(items.indices); guard let room else { return stay }
        while stay.count > 1 {
            let needs = width(stay), isMore = now.map { stay.count > $0 } ?? false
            if needs + (isMore ? spare : 0) <= room { break }
            stay.remove(at: stay.lastIndex { !items[$0].isFace } ?? stay.count - 1)
        }
        return stay
    }
}
