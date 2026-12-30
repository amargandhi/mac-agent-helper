import Foundation
import Testing
import HelperCore
@testable import PowerKit

/// The same numbers for the same seed, on every Mac.
struct Seeded { var s: UInt64
    mutating func next() -> UInt64 { s &+= 0x9E37_79B9_7F4A_7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB; return z ^ (z >> 31) }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func one<T>(_ a: [T]) -> T { a[below(a.count)] }
}

/// Thousands of things that happen in no order: work, power, heat, the clock, sleep, a helper that is killed, a Mac that starts again, requests, and a macOS that refuses or forgets.
/// Beside it stands the plainest account of who asks for what. After each step the two must agree.
@Suite struct AwakeRandomTests {
    struct Asked { var ends: Double?, paused = false }
    /// Everything somebody asked for, in seconds of a clock nobody can set.
    struct Account {
        var mode = AwakeMode.auto, sessions: [String: Asked] = [:], busy = false, seen: Double?, looked = 0.0, autoPaused = false, drive = true, rulePaused = false, mains = true, percent = 90, hot = false, coolAt: Double?
        var limited: Bool { hot || !mains && percent <= 20 }
        func work(_ up: Double) -> Bool { seen.map { looked - $0 < 600 && up < looked + 1800 } ?? false }
        /// Until when something asks for the Mac: nil is nobody, infinity is without an end.
        func until(_ up: Double) -> Double? {
            guard mode != .off, !limited else { return nil }; var all: [Double] = mode == .on ? [.infinity] : []
            if drive, !rulePaused { all.append(.infinity) }; all += sessions.values.filter { !$0.paused }.map { $0.ends ?? .infinity }; if work(up), !autoPaused { all.append(looked + 1800) }
            return all.max().flatMap { $0 > up ? $0 : nil }
        }
        /// What a look does.
        mutating func look(_ up: Double) {
            sessions = sessions.filter { ($0.value.ends ?? .infinity) > up }; if !work(up) { autoPaused = false; if up >= looked + 1800 { seen = nil } }; if !drive { rulePaused = false }
            if let c = coolAt, up >= c + 120 { hot = false; coolAt = nil }
        }
    }
    static var seeds: [UInt64] { ProcessInfo.processInfo.environment["AWAKE_SEEDS"].map { $0.split(separator: ",").compactMap { UInt64($0) } } ?? [1, 2, 3, 5, 8, 13] }
    static let steps = ProcessInfo.processInfo.environment["AWAKE_STEPS"].flatMap(Int.init) ?? 800

    @Test(.timeLimit(.minutes(10)), arguments: seeds) func whateverHappensTheAccountIsRight(_ seed: UInt64) async throws {
        let h = try Hard(), mac = h.mac; var r = Seeded(s: seed), a = h.helper(), x = Account(), boot = 1, story: [String] = []
        let rule = try await a.e.act(.ruleAdd(name: "SSD", when: ["drive:D1"], display: nil), by: Hard.owner).id!
        func round(_ x: inout Account) async { await a.round(x.busy ? ["codex"] : []); x.looked = mac.steady; if x.busy { x.seen = mac.steady }; x.look(mac.steady) }
        func power() { a.watch.on.w.power = .init(battery: true, mains: x.mains, charging: false, percent: x.percent); a.watch.on.w.heat = x.hot && x.coolAt == nil ? .critical : .normal; a.watch.on.w.drives = x.drive ? ["D1"] : [] }
        power(); await round(&x)
        for step in 1...Self.steps {
            var what = ""
            switch r.below(20) {
            case 0...4:      // time without a round: only the alarm. While somebody asks for all of it, no second may be bare
                let s = r.one([0.5, 5, 15, 60, 290, 700, 3700]); what = "pass \(s)"
                mac.needed = (x.until(mac.steady) ?? 0) >= mac.steady + s; await a.pass(s); mac.needed = false
            case 5...7: let s = r.one([15.0, 45, 300, 900]); what = "rounds \(s)"; var left = s
                while left > 0 { mac.needed = (x.until(mac.steady) ?? 0) >= mac.steady + 15; await a.pass(15); mac.needed = false; left -= 15; await round(&x) }
            case 8: x.busy.toggle(); what = "agent \(x.busy)"
            case 9: guard x.sessions.count < 6 else { continue }; let s = r.one([3.0, 90, 1000, 9000, 0]); what = "start \(s)"
                let id = try await a.start { if s == 0 { $0.indefinite = true } else { $0.seconds = s } }; x.look(mac.steady); x.sessions[id] = Asked(ends: s == 0 ? nil : mac.steady + s)
            case 10: x.look(mac.steady); guard let id = x.sessions.keys.sorted().first, let i = x.sessions[id] else { continue }
                switch r.below(4) {
                case 0: what = "end"; _ = try await a.e.act(.end(id), by: Hard.owner); x.sessions[id] = nil
                case 1: what = "extend"; guard let e = i.ends, e + 600 - mac.steady < 7 * 86400 else { continue }; _ = try await a.e.act(.extend(id, seconds: 600), by: Hard.owner); x.sessions[id]!.ends = e + 600
                default: what = i.paused ? "resume" : "pause"; _ = try await a.e.act(i.paused ? .resume(id) : .pause(id), by: Hard.owner); x.sessions[id]!.paused.toggle()
                }
            case 11: x.mode = r.one([.auto, .auto, .on, .off]); what = "mode \(x.mode)"; _ = try await a.e.act(.mode(x.mode), by: Hard.owner)
            case 12: what = "power"; if r.below(2) == 0 { x.mains.toggle() } else { x.percent = r.one([10, 90]) }; power()
            case 13: what = "heat"; if x.hot { if x.coolAt == nil { x.coolAt = mac.steady } } else { x.hot = true }; power()
            case 14: let by: Double = r.one([-2 * 86400.0, -3600, -200, 200, 3600, 2 * 86400]); what = "clock \(by)"; mac.set(clock: by)
            case 15: x.drive.toggle(); if !x.drive { x.rulePaused = false }; what = "drive \(x.drive)"; power()
            case 16: what = "pause auto or rule"; x.look(mac.steady)
                if r.below(2) == 0 { if (try? await a.e.act(x.autoPaused ? .resume("auto") : .pause("auto"), by: Hard.owner)) != nil { x.autoPaused.toggle() } }
                else if x.drive { _ = try await a.e.act(x.rulePaused ? .resume(rule) : .pause(rule), by: Hard.owner); x.rulePaused.toggle() }
            case 17: what = "killed"; a.kill(); if mac.mac { story.append("a claim outlived its helper") }; let mac2 = r.below(3) == 0
                if mac2 { boot += 1; what = "Mac restarted"; x.sessions = [:]; x.autoPaused = false; x.rulePaused = false; x.hot = x.hot && x.coolAt == nil; x.coolAt = nil }
                a = h.helper(boot: "B\(boot)"); if x.coolAt != nil { x.coolAt = mac.steady }; x.seen = nil; power(); await round(&x)
            case 18: what = "asleep"; let s = r.one([30.0, 1000, 50000]), at = mac.steady; await a.e.asleep(lid: r.below(2) == 0, asked: false, at: mac.date); mac.sleep(s); if r.below(2) == 0 { mac.forget() }; await a.e.awoke(at: mac.date)
                if let seen = x.seen { if at < x.looked + 1800 { x.seen = seen + mac.steady - x.looked; x.looked = mac.steady } else { x.seen = nil } }
            default: what = "macOS refuses"; mac.refuses = [r.one([.system, .display, .network])]; await a.pass(r.one([1, 700])); await a.e.look(); x.look(mac.steady); if x.until(mac.steady) == nil, mac.mac { story.append("held for nobody") }; mac.refuses = []
                if r.below(2) == 0 { mac.forget() }; await a.pass(6)      // it asks again by itself, or a round finds out
            }
            story.append(what); let said = await a.e.report(); x.look(mac.steady); let wanted = x.until(mac.steady) != nil, on = said.reasons.filter { $0.state == .active }
            var wrong: [String] = []
            if mac.mac != wanted { wrong.append("asked for \(wanted), held \(mac.mac)") }; if mac.bare > 0 { wrong.append("bare for \(mac.bare) s") }; if mac.longest > Assertion.longest { wrong.append("a claim of \(mac.longest) s") }
            if said.mac != mac.mac || said.display != mac.screen { wrong.append("said \(said.mac), \(said.display)") }; if on.count != mac.claims.filter({ $0.kind == .system }).count { wrong.append("\(on.count) reasons, \(mac.claims.count) claims") }
            if (said.pause != nil) != x.limited { wrong.append("limit \(said.pause?.why ?? "none")") }; if mac.waiting > 2 { wrong.append("\(mac.waiting) timers") }; if story.contains(where: { $0.contains("outlived") || $0.contains("nobody") }) { wrong.append("a claim for nobody") }
            if step % 50 == 0, try await h.rows("power_session") != x.sessions.count { wrong.append("rows") }
            guard wrong.isEmpty else { Issue.record("seed \(seed), step \(step): \(wrong.joined(separator: "; ")). Last: \(story.suffix(12).joined(separator: ", ")). \(x)"); return }
        }
        // Then everybody goes home, and nothing may be left.
        for id in x.sessions.keys { _ = try? await a.e.act(.end(id), by: Hard.owner) }; _ = try await a.e.act(.ruleRemove(rule), by: Hard.owner); _ = try await a.e.act(.mode(.auto), by: Hard.owner); x.busy = false; for _ in 0..<44 { await a.pass(15); await round(&x) }
        #expect(mac.claims.isEmpty, "seed \(seed)"); #expect(try await h.rows("power_session") == 0)
    }
}
