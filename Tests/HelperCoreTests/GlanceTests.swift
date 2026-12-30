import Foundation
import HelperCore
import Testing

struct GlanceTests {
    private let now = Date(timeIntervalSince1970: 1_798_002_645), gb: Int64 = 1_000_000_000

    private func check(_ old: Glance, _ new: Glance, _ what: Glance.What? = nil, urgent: Bool = false, at location: SourceLocation = #_sourceLocation) {
        let change = Glance.matters(told: old, now: new)
        #expect(change?.what == what, sourceLocation: location)
        if what != nil { #expect(change?.urgent == urgent, sourceLocation: location) }
    }

    @Test func lifeNeedsAndRoom() {
        check(.init(), .init(needs: 1, life: .asleep), .life, urgent: true)
        check(.init(room: .yes, needs: 0), .init(room: .no, needs: 1), .need, urgent: true)
        check(.init(life: .off), .init(), .life, urgent: true)
        check(.init(), .init(life: .here))
        let one = Glance(needs: 1, needAt: now), two = Glance(needs: 2, needAt: now.addingTimeInterval(1))
        check(.init(), one, .need, urgent: true)
        check(.init(needs: 0), one, .need, urgent: true)
        check(one, two, .need, urgent: true)
        check(two, one)
        check(one, .init(needs: 2, needAt: now))
        check(one, .init(needs: 0), .needSettled)
        check(one, .init(), .known)
        let yes = Glance(room: .yes), tight = Glance(room: .tight), no = Glance(room: .no)
        check(yes, tight); check(tight, yes)
        check(tight, no, .noRoom, urgent: true)
        check(no, .init(room: .no, why: [.disk]))
        check(no, tight, .roomAgain); check(no, yes, .roomAgain)
        check(no, .init(), .known); check(yes, .init(room: .unknown), .known)
    }

    @Test func windows() {
        func usage(_ five: Int?, _ week: Int?, _ seconds: Double = 0) -> Glance {
            .init(limits: ["a": .init(fiveHour: five, week: week, resets: now.addingTimeInterval(seconds))])
        }
        let low = usage(89, 89), high = usage(90, 89)
        check(.init(), low); check(.init(), high, .limitNear, urgent: true)
        check(low, high, .limitNear, urgent: true)
        check(low, usage(89, 90), .limitNear, urgent: true)
        check(high, usage(99, 89)); check(high, low, .limitAgain)
        check(high, usage(nil, nil), .limitAgain); check(high, .init(), .limitAgain)
        check(low, usage(89, 89, 599)); check(low, usage(89, 89, -600))
        check(low, usage(89, 89, 601), .limitAgain)
    }

    @Test func powerAndWork() {
        let low = Glance(mains: false, battery: 20), plugged = Glance(mains: true)
        check(.init(mains: false, battery: 22), .init(mains: false, battery: 21))
        check(.init(mains: false, battery: 21), low, .batteryLow, urgent: true)
        check(.init(), low, .batteryLow, urgent: true); check(plugged, low, .batteryLow, urgent: true)
        check(low, .init(mains: false, battery: 19)); check(low, plugged, .power)
        check(.init(net: .wifi), .init(net: .hotspot), .net)
        check(.init(person: false), .init(person: true), .person)
        check(.init(working: 2), .init(working: 5))
        check(.init(working: 0), .init(working: 1), .working)
        check(.init(working: 1), .init(working: 0), .working)
        for g in [Glance(room: .yes), .init(working: 0), .init(needs: 0), .init(spareBytes: 0), .init(person: false)] {
            check(.init(), g, .known); check(g, .init(), .known)
        }
        #expect(Glance().promise == 3600)
        #expect(Glance(working: 1).promise == 1800)
        #expect(Glance(person: true).promise == 1800)
        #expect(Glance(working: 1, net: .hotspot).promise == 900)
        #expect(Glance(battery: 80).promise == 900)
        #expect(Glance(mains: false).promise == 900)
    }

    @Test func space() {
        let big = Glance(spareBytes: 100 * gb), small = Glance(spareBytes: gb)
        check(big, .init(spareBytes: 110 * gb)); check(big, .init(spareBytes: 90 * gb - 1), .space)
        check(small, .init(spareBytes: 0)); check(small, .init(spareBytes: -gb))
        check(small, .init(spareBytes: -gb - 1), .space)
    }

    private func line(_ g: Glance) -> GlanceLine { .init(n: 41, at: now, holds: g.promise, glance: g) }

    @Test func wire() throws {
        let g = Glance(room: .tight, why: [.heat, .memory], working: 2, needs: 1, needAt: now, spareBytes: 120 * gb, person: false, mains: false, battery: 80, net: .wifi, limits: ["a_B.9:-": .init(fiveHour: 30, resets: now)])
        let bytes = try line(g).data(), s = String(decoding: bytes, as: UTF8.self)
        #expect(bytes.count <= 290)
        #expect(s == #"{"bat":80,"for":900,"lim/a_B.9:-":[30,null,1798002645],"n":41,"need":1,"needAt":1798002645,"net":"wifi","person":false,"power":"battery","room":"tight","spare":120,"t":1798002645,"why":["heat","memory"],"work":2}"# + "\n")
        #expect(GlanceLine(bytes) == line(g))
        for end in bytes.indices { #expect(GlanceLine(bytes.prefix(end)) == nil) }
        let end = line(.init(spareBytes: -1, battery: 84, life: .asleep, because: .lid))
        let read = try GlanceLine(end.data())
        #expect(read == line(.init(spareBytes: -gb, battery: 80, life: .asleep, because: .lid)))
    }

    @Test func damaged() throws {
        func read(_ s: String) -> GlanceLine? { GlanceLine(Data((s + "\n").utf8)) }
        for s in ["[]", "{}", #"{"n":1,"t":2}"#, #"{"t":2,"for":3}"#, #"{"n":1,"for":3}"#, #"{"n":-1,"t":2,"for":3}"#, #"{"n":true,"t":2,"for":3}"#] { #expect(read(s) == nil) }
        let base = #""n":1,"t":2,"for":3"#
        #expect(read("{\(base)}")?.glance == Glance())
        #expect(read("{\(base)}" + String(repeating: " ", count: 4096)) == nil)
        let bad = read(#"{\#(base),"work":true,"person":0,"need":-1,"needAt":"no","bat":101,"spare":9223372036854775807,"room":{},"power":false,"life":[],"new":1,"net":"wifi"}"#)
        #expect(bad?.glance == Glance(net: .wifi))
        let future = try #require(read(#"{\#(base),"why":["MARK","disk","heat"],"lim/a":[101,20,false],"lim/a/b":[1,2,3],"lim/a@b":[1,2,3]}"#))
        #expect(future.glance == Glance(why: [.unknown, .disk], limits: ["a": .init(week: 20)]))
        let encoded = try future.data()
        #expect(!String(decoding: encoded, as: UTF8.self).contains("MARK"))
        let invalid = ["", "a@b", "a/b", "a\n", "é", "a b", String(repeating: "x", count: 81)]
        var g = Glance(limits: Dictionary(uniqueKeysWithValues: invalid.map { ($0, .init(week: 1)) }))
        #expect(g.limits.isEmpty)
        g.limits["a/b"] = .init(week: 1)
        let bytes = try line(g).data()
        #expect(!String(decoding: bytes, as: UTF8.self).contains("lim/"))
        let many = (0..<20).map { #""lim/\#($0)":[1,2,3]"# }.joined(separator: ",")
        #expect(read("{\(base),\(many)}")?.glance.limits.count == 16)
    }

    @Test func localOnly() throws {
        var m = MacSnapshot(id: "MARKmac", title: "MARKtitle", takenAt: now, why: "MARKwhy")
        m.host = .init(cpuPercent: 2, load1: 1, cores: 4, memoryUsedPercent: 30, memoryPressure: "MARKpressure", onBattery: true, batteryPercent: 76, ownerIdleSeconds: 299)
        m.host?.readings = .init(at: now, room: .init(answer: .tight, reasons: [.init(what: "heat", text: "MARKreason")], since: now))
        m.drives = [.init(id: "MARKdisk", name: "MARKname", label: "MARKlabel", kind: .internal, mountPath: "/", totalBytes: 8 * gb, freeBytes: gb, keepFreeBytes: 2 * gb)]
        m.network = .init(online: true, interface: "MARKport", vpnActive: false, unasReachable: nil)
        m.network?.connection = .init(.thunderbolt)
        m.tools = [.init(id: "/MARKpath", title: "MARKcommand", version: "MARKversion", kind: .command)]
        let run = AgentRun(id: "MARKchat", pid: 4, tool: "MARKtool", host: "MARKhost", project: "MARKproject", startedAt: now, cpuPercent: 2, busy: true)
        m.agents = [run, run]; m.agents[1].load = .init(mostly: "MARKcommand", waiting: true)
        m.needs = (0...3).map { .init(id: "MARK\($0)", mac: m.id, text: "MARKneed", by: "MARKby", ref: "MARKchatTitle", createdAt: now.addingTimeInterval(Double($0 - 3))) }
        m.needs[2].clearedAt = now; m.needs[3].snoozedUntil = now.addingTimeInterval(1)
        let id = "claude/0123456789", end = now.addingTimeInterval(600)
        let five = LimitWindow(id: "5h", title: "MARKfive", usedPercent: 89.9, resetsAt: end, durationSeconds: 18000)
        var week = LimitWindow(id: "week", title: "MARKweek", usedPercent: 44.5, resetsAt: end, durationSeconds: 604800)
        var extra = week; extra.extra = true; extra.usedPercent = 99
        var account = AccountUsage(id: id, provider: .claude, email: "MARK@example.invalid", organisation: "MARKorg", displayName: "MARKdisplay", signedInOn: [m.id], limits: .init([extra, week, five], state: .live, at: now, source: "MARKsource"))
        m.accounts = [account]; account.id = "claude/MARKpath"; m.accounts.append(account)
        account.id = "MARK@example.invalid"; m.accounts.append(account)
        account.id = "absent"; account.signedInOn = []; m.accounts.append(account)
        account.id = "old"; account.signedInOn = [m.id]; account.limits.state = .lastKnown; m.accounts.append(account)
        func picture(_ share: Bool) -> Glance { Glance(m, room: .tight, why: [.heat], sharesPerson: share, now: now) }
        #expect(picture(true) == Glance(room: .tight, why: [.heat], working: 1, needs: 2, needAt: now.addingTimeInterval(-2), spareBytes: -gb, person: true, mains: false, battery: 76, net: .cable, limits: [Text.shortHash(id): .init(fiveHour: 89, week: 44, resets: end)]))
        let g = picture(false), bytes = try line(g).data(), s = String(decoding: bytes, as: UTF8.self)
        #expect(!s.contains("MARK")); #expect(!s.contains("person"))
        for field in Mirror(reflecting: g).children where field.label != "limits" {
            #expect(!String(reflecting: type(of: field.value)).contains("Swift.String"))
        }
        m.host?.ownerIdleSeconds = 300; m.network?.connection = .init(.ethernet)
        #expect(picture(true).person == false); #expect(picture(true).net == .cable)
        week.resetsAt = now; m.accounts[0].limits.value = [five, week]
        #expect(picture(true).limits[Text.shortHash(id)]?.week == nil)
        m.host?.ownerIdleSeconds = nil; m.drives[0].spaceKnown = false; m.desk = .init(source: "MARK", state: .unknown, at: nil)
        m.condition = .init(); m.condition?.onMains = true; m.condition?.batteryPercent = 50
        #expect(picture(true).person == nil); #expect(picture(true).spareBytes == nil); #expect(picture(true).needs == nil); #expect(picture(true).battery == nil)
        m.state = .lastKnown
        #expect(picture(true) == Glance())
    }
}
