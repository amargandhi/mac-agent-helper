import Foundation
import Testing
@testable import HelperCore

@Suite struct MenuStripTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static func fleet(_ change: (inout FleetSnapshot) -> Void = { _ in }) throws -> FleetSnapshot {
        func window(_ id: String, _ used: Double, _ hours: Double) -> LimitWindow { LimitWindow(id: id, title: id, usedPercent: used, resetsAt: now.addingTimeInterval(hours * 3600), durationSeconds: id == "week" ? 604_800 : 18_000) }
        func account(_ id: String, _ p: Provider, _ w: [LimitWindow]) -> AccountUsage { AccountUsage(id: id, provider: p, displayName: id, limits: Reading(w, state: .live, at: now, source: "test")) }
        var f = FleetSnapshot(me: "pro", macs: [MacSnapshot(id: "pro", title: "Pro"), MacSnapshot(id: "mini", title: "mini")], accounts: [account("claude/a", .claude, [window("5h", 12, 2), window("week", 61, 50)]), account("claude/b", .claude, [window("5h", 90, 1)]), account("codex/a", .codex, [window("week", 30, 100)])], needs: [], events: [])
        change(&f); return f
    }

    // MARK: Temperature
    @Test func theTemperatureIsWholeDegreesAndUnknownIsNeverZero() throws {
        var h = HostStats(cpuPercent: 1, load1: 1, cores: 8, memoryUsedPercent: 1, memoryPressure: "normal", onBattery: false, batteryPercent: nil, ownerIdleSeconds: nil); h.readings = MacReadings(at: Self.now); let i = StripItem(.temperature, look: .ring)
        func of(_ c: Double?) throws -> StripReading { var h = h; h.readings?.temperatureC = c; return StripReader(try Self.fleet { $0.macs[0].host = h; $0.macs[0].state = .live }, now: Self.now).reading(i) }
        let known = try of(54.4), none = try of(nil), hot = try of(140)
        #expect(known.value == .celsius(54) && abs((known.share ?? 0) - 54.4 / 110) < 0.001); #expect(none.value == .unknown && none.share == nil); #expect(hot.share == 1)
    }

    // MARK: What is kept
    @Test func everyItemComesBackAsItWas() {
        for k in StripItem.Kind.allCases { for l in StripItem.Look.allCases { for w in StripItem.Window.allCases { for of in [nil, "codex/a", "mini"] {
            let i = StripItem(k, of: of, look: l, window: w); #expect(StripItem(i.words) == i, "\(i.words)")
        } } } }
        #expect(StripItem("cpu") == StripItem(.cpu) && StripItem("moon - text") == nil && StripItem("cpu - star") == nil && StripItem("") == nil)
    }
    @Test func theOrderIsKeptAndWhatANewerVersionPutInStays() throws {
        var s = MenuStrip([.init(.face), .init(.used, of: "claude", look: .ring), .init(.cpu)]); s.words.insert("moon - ring", at: 1)
        s.items = [.init(.cpu), .init(.face)]
        #expect(s.items == [.init(.cpu), .init(.face)] && s.words.contains("moon - ring"))
        var p = CataloguePanel(); p.strip = s
        let back = try Wire.decode(CataloguePanel.self, from: Wire.value(p)); #expect(back == p && back.menuStrip.items == s.items)
        #expect(try p.changed(by: p.edit).strip == s); #expect((try? CataloguePanel().changed(by: p.edit)) == nil, "a word nobody knows is only kept, never put in")
    }
    /// The row rides in a field an older version passes over. What that version writes back loses the row and nothing else.
    @Test func anOlderVersionReadsTheRest() throws {
        var p = CataloguePanel(); p.strip = MenuStrip([.init(.face), .init(.cpu, look: .bar)], twoLines: true); p.charts = [.init(.week)]; p.sections = [.needs, .usage]
        let old = try Wire.decode(Old.CataloguePanel.self, from: Wire.value(p)); #expect(old.sections.map(\.rawValue) == p.sections.map(\.rawValue))
        #expect(CataloguePanel().menuStrip == MenuStrip() && CataloguePanel().menuStrip.items == [.init(.face)])
    }
    /// What stood beside the icon before there was a row is the row now, until another is chosen.
    @Test func theFigureBesideTheIconBecomesAnItem() {
        var p = CataloguePanel(); p.beside = "highest"; #expect(p.menuStrip.items == [.init(.face), .init(.used)])
        p.beside = "account:codex/a"; #expect(p.menuStrip.items == [.init(.face), .init(.used, of: "codex/a")]); p.beside = "tokens"; #expect(p.menuStrip.items.last == .init(.tokens))
        p.strip = MenuStrip([.init(.cpu)]); #expect(p.beside == nil && p.menuStrip.items == [.init(.cpu)])
    }
    @Test func aRowThatMakesNoSenseIsRefused() {
        func change(_ v: JSONValue) throws -> CataloguePanel { try CataloguePanel().changed(by: .object(["chart": .object(["strip": v])])) }
        #expect((try? change(.object(["items": .array([.string("face"), .string("moon")])]))) == nil)
        #expect((try? change(.object(["items": .array((0...MenuStrip.most).map { .string("used claude/\($0)") })]))) == nil)
        #expect((try? change(.object(["items": .array([.string("face"), .string("cpu mini ring")])])))?.strip?.items == [.init(.face), .init(.cpu, of: "mini", look: .ring)])
        #expect((try? change(.null))?.strip == nil)
    }
    @Test func eachSetIsKnownAgain() throws {
        let f = try Self.fleet(); #expect(MenuStrip(.simple, f) == MenuStrip())
        for p in MenuStrip.Preset.allCases { var s = MenuStrip(p, f); #expect(s.preset(f) == p); s.coloured = true; #expect(s.preset(f) == p); s.items += [.init(.vpn)]; #expect(s.preset(f) == nil); #expect((try? MenuStrip.check(MenuStrip(p, f), isOwn: true)) != nil) }
        #expect(MenuStrip(.limits, f).items.map(\.of) == ["", "claude", "codex"])
        #expect(MenuStrip(.limits, nil).items.count == 2)
        // A provider without figures, and a limit an account has not got, would be a dash for ever.
        #expect(MenuStrip(.everything, f).items.filter { $0.kind == .used }.map { "\($0.of) \($0.window)" } == ["claude hours", "claude week", "codex week"])
        #expect(MenuStrip(.limits, try Self.fleet { $0.accounts[2].limits.value = [] }).items.map(\.of) == ["", "claude"])
    }

    // MARK: What it says
    private func read(_ i: StripItem, _ f: FleetSnapshot, _ change: (inout StripReader) -> Void = { _ in }) -> StripReading { var r = StripReader(f, now: Self.now); change(&r); return r.reading(i) }
    @Test func aLimitIsThatOfTheOneUsedMost() throws {
        let f = try Self.fleet(), all = read(.init(.used), f); #expect(all.value == .percent(90) && all.account == "claude/b" && all.window == "5h" && all.share == 0.9)
        #expect(read(.init(.used), f) { $0.hidden = ["claude/b"] }.value == .percent(61))
        #expect(read(.init(.left, of: "codex"), f).value == .percent(70) && read(.init(.used, of: "claude/a", window: .hours), f).value == .percent(12))
        #expect(read(.init(.reset, of: "claude/a", window: .week), f).value == .until(Self.now.addingTimeInterval(50 * 3600)))
        // An old answer, a limit that has begun again and an account that is gone are not known. None of them is 0.
        let old = try Self.fleet { $0.accounts[2].limits.state = .lastKnown }; #expect(!read(.init(.used, of: "codex"), old).isKnown && read(.init(.used, of: "codex"), old).provider == "codex")
        #expect(!read(.init(.used, of: "codex"), f) { $0.now = Self.now.addingTimeInterval(200 * 3600) }.isKnown); #expect(!read(.init(.used, of: "claude/z"), f).isKnown)
    }
    @Test func paceIsTheHelpersOwnAnswer() throws {
        let f = try Self.fleet(), item = StripItem(.pace, of: "codex")
        func says(_ p: LimitPace) -> StripReading.Value { read(item, f) { $0.paces = ["codex/a": [p]] }.value }
        #expect(read(item, f).value == .unknown)
        var p = LimitPace(windowID: "week", code: .short, at: Self.now); p.leftAtReset = 18; #expect(says(p) == .unused(percent: 18)); p.leftAtReset = 2; #expect(says(p) == .onTrack)
        #expect(says(LimitPace(windowID: "week", code: .willUse, at: Self.now)) == .onTrack && says(LimitPace(windowID: "week", code: .settling, at: Self.now)) == .unknown)
    }
    @Test func aMacThatIsSilentIsNotKnown() throws {
        let f = try Self.fleet { $0.macs[1].state = .lastKnown }
        for k in StripItem.Kind.allCases where k.about == .mac { #expect(!read(.init(k, of: "mini"), f).isKnown, "\(k)") }
        let all = try Self.fleet(); #expect(!read(.init(.agents), f).isKnown && read(.init(.agents), all).value == .count(0))
        #expect(!read(.init(.agents), all) { $0.isCurrent = false }.isKnown && !read(.init(.used), f) { $0.isCurrent = false }.isKnown)
    }
    /// The price of today comes from the report the tokens come from, by the same rule. Without any price it is not known, which is never 0.
    @Test func thePriceOfTodayIsAnEstimateOrNotKnown() throws {
        let now = Date(), f = try Self.fleet(), item = StripItem(.cost)
        func report(_ c: UsageCost, left: Int = 0, age: Double = 0) -> UsageReport { let to = now.addingTimeInterval(-age), from = Calendar.current.startOfDay(for: now); return UsageReport(query: .init(.today, compare: false), from: from, to: max(from, to), zone: TimeZone.current.identifier, hourly: true, total: UsageFigures(tokens: UsageTokens(output: 100), cost: c), coverage: UsageCoverage([.init(id: "pro", title: "Pro", complete: left == 0, from: from, to: max(from, to), state: .live, filesLeft: left)])) }
        func says(_ r: UsageReport) -> StripReading.Value { read(item, f) { $0.cost = r.costToday(now: now) }.value }
        let whole = UsageCost(usd: 3, priced: 100), part = UsageCost(usd: 3, priced: 60, unpriced: 40), none = UsageCost(unpriced: 100)
        #expect(report(whole).tokensToday(now: now) == 100 && says(report(whole)) == .cost(whole) && says(report(part)) == .cost(part) && part.isFloor)
        #expect(says(report(none)) == .unknown && report(none).tokensToday(now: now) == 100); #expect(says(report(whole, left: 1)) == .unknown && report(whole).costToday(now: now.addingTimeInterval(400)) == nil)
        #expect(read(item, f) { $0.cost = none }.value == .unknown && !read(item, f) { $0.cost = whole; $0.isCurrent = false }.isKnown && read(item, f).value == .unknown)
        let r = read(item, f) { $0.cost = part }; #expect(try Wire.decode(StripReading.self, from: Wire.value(r)) == r)
        // The report is asked for because the price is in the row, and only then.
        var p = CataloguePanel(sections: [.usage]); p.strip = MenuStrip([.init(.cpu)]); #expect(!p.needsToday); p.strip = MenuStrip([.init(.cost)]); #expect(p.needsToday)
    }
    /// Any screen, or the command line, can take it as it is.
    @Test func aReadingIsPlainData() throws {
        let all = StripReader(try Self.fleet(), now: Self.now).readings(MenuStrip(.everything, try Self.fleet()))
        #expect(try Wire.decode([StripReading].self, from: Wire.value(all)) == all && all.first?.id == "face")
    }

    // MARK: Room
    @Test func roomIsTheLeastOfAllScreens() {
        let notch = StripRoom.Screen(from: 0, to: 1512, notchEnds: 848), wide = StripRoom.Screen(from: 1512, to: 4392)
        #expect(StripRoom.room(rightEnd: 1212, screens: [notch]) == 364)
        #expect(StripRoom.room(rightEnd: 4092, screens: [notch, wide]) == 364)       // the notch counts though the row is looked at on the other one
        #expect(StripRoom.room(rightEnd: 9000, screens: [notch]) == nil && StripRoom.room(rightEnd: 800, screens: [notch]) == 0)
    }
    @Test func theLastGoFirstAndTheFaceStays() {
        let items: [StripItem] = [.init(.cpu), .init(.memory), .init(.face), .init(.battery)], width: ([Int]) -> Double = { Double($0.count) * 40 }
        #expect(StripRoom.fitting(items, room: nil, now: nil, width: width) == [0, 1, 2, 3] && StripRoom.fitting(items, room: 160, now: nil, width: width) == [0, 1, 2, 3])
        #expect(StripRoom.fitting(items, room: 130, now: nil, width: width) == [0, 1, 2] && StripRoom.fitting(items, room: 90, now: nil, width: width) == [0, 2])
        #expect(StripRoom.fitting(items, room: 0, now: nil, width: width) == [2])
        // At the edge it stays as it is, in both directions.
        #expect(StripRoom.fitting(items, room: 165, now: 3, width: width) == [0, 1, 2] && StripRoom.fitting(items, room: 165, now: 4, width: width) == [0, 1, 2, 3] && StripRoom.fitting(items, room: 175, now: 3, width: width).count == 4)
    }

    // MARK: Finding
    @Test func aTitleComesFirstAndASettingLast() {
        let all = [FindEntry(link: "a", title: "Speed tests", place: "Extras", words: ["network"]), .init(link: "b", title: "Network sync", place: "", words: []), .init(link: "c", title: "Colours", place: "Settings", words: ["Theme"]), .init(link: "c", title: "Network colour", place: "Colours", isSetting: true), .init(link: "d", title: "接続", place: "追加機能", words: ["同期"])]
        #expect(FindIndex.search("network", in: all).map(\.title) == ["Network sync", "Speed tests", "Network colour"])
        #expect(FindIndex.search("  THÈME ", in: all).map(\.link) == ["c"] && FindIndex.search("ｓｙｎｃ", in: all).map(\.link) == ["b"] && FindIndex.search("speed extras", in: all).map(\.link) == ["a"])
        #expect(FindIndex.search("同期", in: all).map(\.link) == ["d"] && FindIndex.search(" ", in: all).isEmpty && FindIndex.search("zebra", in: all).isEmpty)
    }
}
