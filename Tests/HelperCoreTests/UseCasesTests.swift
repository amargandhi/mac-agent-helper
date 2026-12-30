import Foundation
import Testing
import HelperCore

struct UseCasesTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func hour(_ h: Double) -> Date { now.addingTimeInterval(h * 3600) }
    func window(_ id: String, _ used: Double?, _ reset: Double, _ length: Double = 5) -> LimitWindow {
        .init(id: id, title: id, usedPercent: used, resetsAt: hour(reset), durationSeconds: length * 3600)
    }
    func input(_ windows: [LimitWindow] = [], _ provider: Provider = .codex, _ id: String = "a") -> UseCaseFacts {
        .init(account: .init(id: id, provider: provider, displayName: id, limits: .init(windows, state: .live, at: now, source: "test")))
    }
    func pace(_ id: String, _ lost: Double?, _ reset: Double) -> LimitPace {
        var p = LimitPace(windowID: id, code: .onPace, at: now)
        p.leftAtReset = lost; p.resetsAt = hour(reset); p.left = 50; return p
    }
    func facts(_ id: String, _ size: Double?) -> PaceFacts {
        var f = PaceFacts(windowID: id, used: nil, readAt: now, resetsAt: nil, length: nil)
        f.size = size; return f
    }
    func work(_ f: UseCaseFacts) -> [UseCase] { UseCases.work(f, now: now) }
    func find(_ f: UseCaseFacts, _ code: UseCase.Code) throws -> UseCase { try #require(work(f).first { $0.code == code }) }

    @Test func empty() {
        #expect(work(input()).isEmpty)
        #expect(UseCases.fleet([], macs: [], now: now).isEmpty)
    }

    @Test func paidAndFirst() throws {
        var extra = window("x", 100, 1); extra.extra = true
        var f = input([extra, window("s", 50, 3), window("w", 50, 20, 168)])
        var x = pace("x", 0, 1); x.allUsedAt = hour(0.1)
        f.paces = [x]; #expect(work(f).isEmpty)
        var s = pace("s", 0, 3), w = pace("w", 0, 20)
        s.allUsedAt = hour(2); s.paceHigh = 50; s.paceLow = 10; w.allUsedAt = hour(4)
        f.paces += [w, s]
        let cases = work(f)
        #expect(cases.map(\.code) == [.paidUse, .stopsFirst])
        let paid = try find(f, .paidUse), stop = try find(f, .stopsFirst)
        #expect(paid.values == ["state": "unknown", "begins": "atLimit", "what": "overLimit"])
        #expect(paid.unknown == ["balance"] && paid.money == .unknown)
        #expect(stop.windowID == "s" && stop.money == .unknown)
        #expect(stop.values["stops"] == Wire.value(hour(2)) && stop.values["stopped_s"] == 3600)
        #expect(stop.values["stops_low"] == Wire.value(hour(1)))
        #expect(stop.values["stops_high"] == nil && stop.unknown.contains("stops_high"))
        f.account.paidAfterLimit = false; s.paceLow = 20; f.paces = [s]
        let off = try find(f, .stopsFirst)
        #expect(off.money == .none && off.values["stops_high"] == Wire.value(hour(2.5)))
        s.turnsAt = hour(0.5); f.paces = [s]; f.account.paidAfterLimit = true
        let turn = try find(f, .stopsFirst)
        #expect(turn.money == .charged && turn.unknown == ["stops_low", "stops_high"])
        f.paces = []; #expect(work(f).first?.values["state"] == "on")
        f.account.paidAfterLimit = false; f.account.limits.value = [window("s", 100, 3)]
        let full = try find(f, .paidUse)
        #expect(full.money == .none && full.values["state"] == "off" && full.values["begins"] == "now")
    }

    func speed(_ included: Double?) -> UseCaseFacts {
        var f = input([window("s", 50, 3)])
        let rate = UseRate(.codex, "m", gain: 2, included: included, credits: 4, source: "test", checked: Day(now))
        let gain = SpeedFacts.Gain(middle: 1.5, low: 1, high: 2, isLearned: true)
        f.facts = [facts("s", 2)]
        f.facts[0].speed = .init(ordinary: 1, fast: 2, ordinaryAsFast: 3, fastAsOrdinary: 1, gain: gain, rate: rate)
        f.speed = .init(.fits, at: now); f.speed?.gain = gain; f.speed?.until = hour(3)
        f.paces = [pace("s", 10, 3)]; return f
    }

    @Test func losses() throws {
        var f = speed(3), capped = pace("c", 20, 2)
        capped.cappedBy = "s"
        f.account.limits.value! += [window("later", 50, 7), window("c", 50, 2), window("small", 50, 1), window("u", 50, 2)]
        f.paces += [pace("later", 10.16, 7), capped, pace("small", 9.99, 1), pace("u", nil, 2)]
        f.paces[0].leftLow = 0; f.paces[0].leftHigh = 101; f.paces[0].needed = 16.666
        let losses = work(f).filter { $0.code == .willExpire }
        #expect(losses.compactMap(\.windowID) == ["s", "later"])
        let c = try #require(losses.first)
        #expect(c.values["lost_low"] == 0 && c.values["lost_high"] == 100)
        #expect(c.values["needed_pct_h"] == 16.7 && c.unknown.contains("times"))
        #expect(losses.last?.values["lost_pct"] == 10.2)
        f.paces[2].resetsAt = hour(3)
        #expect(work(f).contains { $0.windowID == "c" })
    }

    @Test func partsOfTheWeekAreNotLost() {
        var f = input([window("5h", 50, 3), window("week", 50, 60, 168), window("week-fable", 0, 60, 168)])
        f.paces = [pace("5h", 40, 3), pace("week", 30, 60), pace("week-fable", 100, 60)]
        func lost() -> [String] { work(f).filter { $0.code == .willExpire }.compactMap(\.windowID) }
        #expect(lost() == ["5h", "week"])
        f.paces[1].leftAtReset = 4; #expect(lost().isEmpty)              // the week is short, so what is left of the 5 hours is no loss
        f.paces[1].leftAtReset = nil; #expect(lost().isEmpty)
        let fleet = UseCases.fleet([(f.account, [pace("week-fable", 100, 60)]), (f.account, [pace("week", 5, 60)])], macs: [], now: now)
        #expect(fleet.isEmpty)
    }

    @Test func optionsAndSpeed() throws {
        let workOnly: JSONValue = .object(["kind": "moreWork", "money": "none"])
        for code in [SpeedAdvice.Code.fits, .fitsPart, .sameRate, .stay, .endsTooEarly, .unknown, .costsMoney] {
            var f = speed(3); f.speed?.code = code
            let c = try find(f, .willExpire), allowed = [SpeedAdvice.Code.fits, .fitsPart, .sameRate].contains(code)
            let fast: JSONValue = .object(["kind": "codexFast", "factor": 3, "money": "none"])
            #expect(c.values["options"] == .array(allowed ? [workOnly, fast] : [workOnly]))
        }
        var f = speed(3)
        let c = try find(f, .codexSpeed)
        #expect(c.speed == f.speed && c.sure == .measured && c.money == .none && c.until == hour(3))
        #expect(c.values["model"] == "m" && c.values["speed_factor"] == 2 && c.values["credit_factor"] == 4)
        #expect(c.values["hour_factor"] == 4.5 && c.values["hour_low"] == 3 && c.values["hour_high"] == 6)
        f.speed?.gain?.isLearned = false
        let official = try find(f, .codexSpeed)
        #expect(official.sure == .official && official.values["hour_factor"] == nil && official.unknown.contains("hour_low"))
        f.account.limits.value = [window("s", 100, 2)]
        for blocked in [f, speed(nil), speed(0)] {
            let advice = try find(blocked, .codexSpeed), loss = try find(blocked, .willExpire)
            #expect(advice.money == (advice.values["plan_factor"] == 0 ? .credits : .unknown))
            #expect(loss.values["options"] == .array([workOnly]))
        }
        f = speed(3); f.account.provider = .claude; f.speed?.fastShare = 0
        #expect(work(f).map(\.code) == [.willExpire])
        f.speed?.fastShare = 0.1
        let fast = try find(f, .paidUse)
        #expect(fast.money == .charged && fast.values["what"] == "fastMode" && fast.values["begins"] == "now")
        #expect(work(f).first?.values["options"] == .array([workOnly]))
    }

    @Test func offer() throws {
        var f = input([window("s", 5, 2), window("w", 10, 3)])
        f.offer = .init(.codex, nil, .any, included: 0.5, credits: nil, until: hour(2), mayEndEarly: true, source: "test", checked: Day(now))
        let c = try find(f, .offerEnds)
        #expect(c.source == "test" && c.until == hour(2) && c.values["windows"] == .array(["w"]))
        #expect(c.values["factor_now"] == 0.5 && c.values["factor_after"] == 1 && c.values["may_end_early"] == true)
        f.offer?.mayEndEarly = false; #expect(work(f).first?.values["applies"] == "unknown")
        f.offer?.until = now; #expect(work(f).isEmpty)
    }

    @Test func resets() throws {
        func credit(_ h: Double, _ state: String = "available") -> LimitCredit {
            .init(id: String(h), account: "a", grantedAt: nil, expiresAt: hour(h), state: state, firstSeenAt: now, lastSeenAt: now, source: "test")
        }
        var extra = window("x", 99, 100, 200); extra.extra = true
        var f = input([extra, window("s", 90, 1), window("w", 20, 84, 168)])
        f.resetsAvailable = .init(account: "a", available: 0, readAt: now)
        #expect(work(f).isEmpty)
        f.resetsAvailable?.available = 2
        let missing = try find(f, .savedReset)
        #expect(missing.unknown.contains("expires") && missing.values["can_use"] == nil)
        f.resets = [credit(72), credit(0), credit(1, "redeemed"), credit(48)]
        let c = try find(f, .savedReset)
        #expect(c.values["count"] == 2 && c.values["expires"] == Wire.value(hour(48)))
        #expect(c.values["gain_pct"] == -30 && c.values["can_use"] == true)
        #expect(c.values["new_week_ends"] == Wire.value(hour(168)) && c.values["moves_week"] == true)
        f.resets = [credit(49)]
        #expect(work(f).first?.values["why_not"] == "notNeeded")
        f.account.limits.value = [window("w", 21, 84, 168)]
        #expect(work(f).first?.values["can_use"] == true)
        f.account.limits.value = [window("w", nil, 84, 168)]
        #expect(work(f).first?.unknown.contains("gain_pct") == true)
        f.account.provider = .claude; #expect(work(f).isEmpty)
    }

    @Test func coldAndCeiling() throws {
        var f = input([window("s", 50, 1, 6), window("w", 40, 8, 144)])
        f.facts = [facts("s", 1.6), facts("w", 10)]
        f.cold = .init(cold: 1, warm: 1, tokens: 123, work: 15.6, coldAt: [hour(1)])
        #expect(work(f).map(\.code) == [.coldChats, .weekCeiling])
        let cold = try find(f, .coldChats), ceiling = try find(f, .weekCeiling)
        #expect(cold.values["week_pct"] == 1.6 && cold.values["cold_at"] == Wire.value([hour(1)]))
        #expect(ceiling.values["windows_left"] == 2 && ceiling.values["most_pct"] == 40)
        #expect(ceiling.values["pct_per_window"] == 16 && ceiling.values["left_pct"] == 60)
        f.account.limits.value?[1].usedPercent = 65; f.cold?.cold = 0
        #expect(work(f).isEmpty)
        f.account.limits.value?[1].resetsAt = hour(0.5)
        #expect(work(f).first?.values["windows_left"] == 0)
        f.account.limits.value?[0].extra = true; #expect(work(f).isEmpty)
        f.account.limits.value?[0].extra = false; f.facts[1].size = 0; f.cold?.cold = 1
        #expect(work(f).map(\.code) == [.coldChats])
        #expect(work(f).first?.unknown == ["week_pct"])
        f.facts[1].size = 10; f.cold?.work = nil
        #expect(work(f).first?.values["week_pct"] == nil)
    }

    @Test func order() throws {
        var a = input([window("s", 100, 2), window("w", 50, 6)]).account, b = a, u = a
        b.id = "b"; u.id = "u"; b.paidAfterLimit = false
        let early = pace("s", 10, 2), late = pace("w", 10, 6)
        func order(_ all: [(AccountUsage, [LimitPace])]) -> [UseCase] { UseCases.fleet(all, macs: [], now: now) }
        #expect(order([(a, [early])]).isEmpty)
        #expect(order([(a, [pace("s", 9, 1)]), (u, [])]).isEmpty)
        let c = try #require(order([(u, []), (a, [late]), (b, [pace("w", 5, 1), early])]).first)
        #expect(c.code == .accountOrder && c.values["unsure"] == true && c.unknown.contains("lost_pct"))
        guard case .array(let rows) = c.values["accounts"] else { Issue.record(); return }
        #expect(rows.compactMap { $0["id"]?.string } == ["b", "a", "u"])
        #expect(rows.first?["money"] == "none" && rows.last?["lost_pct"] == nil)
        #expect(rows.dropFirst().first?["money"] == "unknown")
        a.paidAfterLimit = false
        #expect(order([(a, [late]), (b, [early])]).first?.values["unsure"] == false)
        b.provider = .claude; #expect(order([(a, [late]), (b, [early])]).isEmpty)
        b.provider = .codex; b.limits.state = .lastKnown
        #expect(order([(a, [late]), (b, [early])]).isEmpty)
    }

    @Test func room() throws {
        func mac(_ why: String, _ answer: Room.Answer) -> MacSnapshot {
            var host = HostStats(cpuPercent: 1, load1: 1, cores: 8, memoryUsedPercent: 1, memoryPressure: "normal", onBattery: false, batteryPercent: nil, ownerIdleSeconds: nil)
            host.readings = .init(at: now, room: .init(answer: answer, reasons: [.init(what: why, text: ""), .init(what: "disk", text: "")], since: now))
            return .init(id: why, title: why, takenAt: now, host: host)
        }
        func fleet(_ macs: [MacSnapshot]) -> [UseCase] { UseCases.fleet([], macs: macs, now: now) }
        let asleep = MacSnapshot(id: "a", title: "a", takenAt: now, state: .lastKnown)
        let busy = [asleep, mac("memory", .no), mac("disk_space", .no), mac("heat", .no), mac("power", .no), mac("other", .no)]
        let c = try #require(fleet(busy).first)
        #expect(c.code == .noRoom)
        guard case .array(let rows) = c.values["macs"] else { Issue.record(); return }
        #expect(rows.compactMap { $0["why"]?.string } == ["noReply", "full", "disk", "hot", "battery", "unknown"])
        #expect(fleet(busy + [mac("x", .yes)]).isEmpty)
        #expect(fleet(busy + [mac("x", .unknown)]).isEmpty)
        #expect(fleet(busy + [mac("x", .tight)]).isEmpty)
        #expect(fleet(busy + [MacSnapshot(id: "x", title: "x", takenAt: now)]).isEmpty)
    }

    @Test func nonFinite() throws {
        var f = speed(.infinity)
        f.paces[0].leftLow = .nan; f.paces[0].times = .infinity
        f.speed?.gain?.middle = .nan
        let loss = try find(f, .willExpire), advice = try find(f, .codexSpeed)
        #expect(loss.unknown.contains("lost_low") && loss.unknown.contains("times"))
        #expect(advice.money == .unknown && advice.values["plan_factor"] == nil)
        _ = try Wire.encoder().encode(work(f))
        f.paces[0].leftAtReset = .nan
        #expect(work(f).map(\.code) == [.codexSpeed])
    }
}
