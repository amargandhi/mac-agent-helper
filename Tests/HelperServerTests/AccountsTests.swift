import Foundation
import Testing
import HelperCore
@testable import HelperServer

@Suite struct AccountsTests {
    private func row(_ id: String, _ p: Provider = .codex, mail: String? = "a@x.com", org: String? = "Studio", on mac: String, used: Double? = 10, ago: TimeInterval = 60, name: String = "Studio") -> AccountUsage {
        let w = used.map { [LimitWindow(id: "week", title: "Week", usedPercent: $0, resetsAt: nil, durationSeconds: 604800)] }
        return AccountUsage(id: "\(p.rawValue)/\(id)", provider: p, email: mail, organisation: org, displayName: name, signedInOn: [mac], limits: Reading(w, state: w == nil ? .unknown : .live, at: w == nil ? nil : Date().addingTimeInterval(-ago), source: "t"))
    }
    private func blank(_ p: Provider, _ mac: String) -> AccountUsage { AccountUsage(id: "\(p.rawValue)/unnamed-\(mac)", provider: p, displayName: p.title, limits: .unknown("Sign in again.", source: "t")) }

    @Test func oneAccountOnThreeMacsIsOneRowAndIsNotAddedUp() {
        let r = Accounts.merge([("pro", true, [row("1", on: "pro", used: 10, ago: 600)]), ("mini", true, [row("1", on: "mini", used: 14, ago: 5)]), ("air", false, [row("1", on: "air", used: 9, ago: 9000)])], names: [:])
        #expect(r.count == 1 && r[0].signedInOn == ["air", "mini", "pro"] && r[0].limits.value?.first?.usedPercent == 14 && r[0].limits.state == .live)
    }
    @Test func capitalsOrAMissingWorkspaceDoNotSplitAnAccount() {
        let r = Accounts.merge([("pro", true, [row("1", on: "pro")]), ("mini", true, [row("2", mail: "A@X.com", on: "mini")]), ("air", true, [row("3", org: nil, on: "air")])], names: [:])
        #expect(r.count == 1 && r[0].id == "codex/1" && r[0].signedInOn == ["air", "mini", "pro"])
    }
    @Test func twoWorkspacesOrTwoPeopleStayApart() {
        let r = Accounts.merge([("pro", true, [row("1", on: "pro"), row("2", org: "Home", on: "pro", name: "Home")]), ("mini", true, [row("3", mail: "b@x.com", on: "mini")]), ("air", true, [row("4", org: nil, on: "air")])], names: [:])
        #expect(r.count == 4)          // with two workspaces to choose from, the unnamed one is not guessed
        #expect(r.contains { $0.displayName == "Studio (b@x.com)" })
    }
    @Test func onlyCodexsOwnYesSaysThereIsRoom() async throws {
        let r = try await Rig(); defer { r.done() }
        for (allowed, words) in [(true, nil), (false, "Codex says ordinary usage is unavailable. Check your plan in Codex."), (nil, "Codex has not confirmed whether you can continue.")] as [(Bool?, String?)] {
            var a = row("1", on: "pro", used: 25); a.ordinaryUsageAllowed = allowed; a = try Wire.decoder().decode(AccountUsage.self, from: Wire.encoder().encode(a))
            r.w.accounts = [a]; await r.fill()
            let w = await r.ask("wait", ["what": "limit", "id": "codex/1", "up_to_s": 1]); #expect((w.error == nil) == (allowed == true)); if let words { #expect(w.text.contains(words)) }
            #expect(await r.hub.isMet(.init(kind: .account, id: "codex/1"), since: .distantPast) == (allowed == true)); let f = Say.fact(a); #expect(f.values["allowed"] == allowed.map { .bool($0) } ?? .null && f.health == (allowed == true ? .ok : allowed == false ? .problem : .unknown))
            #expect(Say.account(a, past: nil).contains(words ?? "Week 25%"))
        }
        r.w.accounts = [row("2", .claude, on: "pro", used: 25)]; await r.fill(); #expect(await r.ask("wait", ["what": "limit", "id": "claude/2", "up_to_s": 1]).error == nil, "Claude does not say, so its figures count")
        // The newest answer wins across Macs, a no included.
        var old = row("1", on: "pro", ago: 600), new = row("1", on: "mini", ago: 5); old.ordinaryUsageAllowed = true; new.ordinaryUsageAllowed = false
        #expect(Accounts.merge([("pro", true, [old]), ("mini", true, [new])], names: [:]).first?.ordinaryUsageAllowed == false)
    }
    /// `show limits` says what ends unused and which account to use first, names Macs as everywhere else, and gives one reason once.
    @Test func limitsSayWhatEndsUnusedAndWhichToUseFirst() {
        let now = Date(); var a = row("1", .claude, on: "pro", used: 30, name: "Work"), b = row("2", .claude, on: "mini", used: 10, name: "Spare"), c = row("3", .claude, on: "mini", used: 100, name: "Empty")
        for w in [("5h", "5 hours", 18000.0)] { a.limits.value?.append(LimitWindow(id: w.0, title: w.1, usedPercent: 5, resetsAt: nil, durationSeconds: w.2)) }
        a.limits.value?[0].resetsAt = now.addingTimeInterval(7200); a.paces = ["week", "5h"].map { var p = LimitPace(windowID: $0, code: .unknown, at: now); p.share = .init(why: .macAway); return p }
        var lost = UseCase(.willExpire, at: now, sure: .estimate, money: .none); lost.windowID = "week"; lost.values = ["lost_pct": 62.4]; a.cases = [lost]
        let t = Say.account(a, past: nil, macs: ["pro": "Studio Mac"])
        #expect(t.contains("Week: about 62% will go unused by ") && t.contains("On Studio Mac.") && t.components(separatedBy: "Other not known yet").count == 2, "\(t)")
        #expect(!Say.account(a, past: now).contains("unused") && Say.account(b, past: nil).contains("On mini."))
        var order = UseCase(.accountOrder, at: now, sure: .estimate, money: .none)
        order.values = ["unsure": false, "accounts": .array([.object(["id": "claude/3", "left_pct": 0]), .object(["id": "claude/2", "left_pct": 90]), .object(["id": "claude/1", "left_pct": 70])])]
        #expect(Say.order([order], [a, b, c]) == ["Claude: use \"Spare\" first, then \"Work\", so that least goes unused. An estimate."])
        order.values["accounts"] = .array([.object(["id": "claude/2", "left_pct": 90])]); #expect(Say.order([order, lost], [a, b, c]).isEmpty, "one account is no order"); c.cases = nil
    }
    @Test func aCurrentReadingBeatsANewerOldOne() {
        var here = row("1", on: "pro", used: 20, ago: 200), there = row("1", on: "mini", used: 98, ago: 5); there.limits.state = .lastKnown; there.limits.why = "x"
        for order in [[here, there], [there, here]] { let r = Accounts.merge(order.map { ($0.signedInOn[0], true, [$0]) }, names: [:]); #expect(r.count == 1 && r[0].limits.state == .live && r[0].limits.value?.first?.usedPercent == 20 && r[0].signedInOn == ["mini", "pro"]) }
        here.limits.state = .lastKnown; #expect(Accounts.merge([("pro", true, [here]), ("mini", true, [there])], names: [:])[0].limits.value?.first?.usedPercent == 98, "then the newest old one")
    }
    @Test func theNewestAnswerAboutGoingOnCounts() {
        let now = Date(); func mac(_ m: String, _ used: Double, figures: Double, _ ok: Bool?, said: Double?) -> AccountUsage { var a = row("1", on: m, used: used, ago: figures); a.ordinaryUsageAllowed = ok; a.permissionAt = said.map { now.addingTimeInterval(-$0) }; return a }
        func allowed(_ x: AccountUsage, _ y: AccountUsage) -> [Bool?] { [[x, y], [y, x]].map { Accounts.merge($0.map { ($0.signedInOn[0], true, [$0]) }, names: [:])[0] }.map(\.ordinaryUsageAllowed) }
        #expect(allowed(mac("pro", 26, figures: 5, true, said: 600), mac("mini", 25, figures: 300, false, said: 300)) == [false, false], "newer figures from a chat do not renew an old yes")
        #expect(allowed(mac("pro", 26, figures: 5, true, said: 5), mac("mini", 25, figures: 300, false, said: 300)) == [true, true]); #expect(allowed(mac("pro", 26, figures: 5, nil, said: 5), mac("mini", 25, figures: 300, true, said: 300)) == [nil, nil])
        #expect(allowed(mac("pro", 26, figures: 300, true, said: 300), mac("mini", 25, figures: 5, false, said: 300)) == [false, false], "a tie is a no")
    }
    @Test func roomNeedsEveryOrdinaryLimitNow() {
        var a = row("1", on: "pro", used: 20); a.ordinaryUsageAllowed = true; #expect(a.hasRoom(below: 90))
        func add(_ change: (inout LimitWindow) -> Void) -> AccountUsage { var b = a, w = LimitWindow(id: "x", title: "X", usedPercent: 10, resetsAt: nil, durationSeconds: nil); change(&w); b.limits.value!.append(w); return b }
        #expect(add { _ in }.hasRoom(below: 90) && !add { $0.usedPercent = 95 }.hasRoom(below: 90) && !add { $0.readAt = Date() }.hasRoom(below: 90) && !add { $0.usedPercent = nil }.hasRoom(below: 90) && !add { $0.resetsAt = .distantPast }.hasRoom(below: 90))
        let extra = add { $0.usedPercent = 100; $0.extra = true }; #expect(extra.hasRoom(below: 90) && !extra.hasRoom(below: 90, window: "x") && Say.fact(extra).health == .ok); #expect(Say.limits(add { $0.resetsAt = .distantPast }).contains("X unknown since its reset")); #expect(Say.limits(add { $0.readAt = Date().addingTimeInterval(-7200) }).contains("X 10% used, read 2 h ago"))
    }
    @Test func anEstimateEndsWithItsReading() {
        func left(_ change: (inout AccountUsage) -> Void) -> Int { var a = row("1", on: "pro", used: 60); a.limits.value![0].resetsAt = Date().addingTimeInterval(9000); a.forecasts = [Forecast(windowID: "week", earliest: Date().addingTimeInterval(600), latest: Date().addingTimeInterval(1200), note: "")]; change(&a); return Accounts.merge([("pro", true, [a])], names: [:])[0].forecasts.count }
        #expect(left { _ in } == 1 && left { $0.limits.state = .lastKnown } == 0 && left { $0.limits.value![0].readAt = Date() } == 0 && left { $0.limits.value![0].resetsAt = Date() } == 0 && left { $0.forecasts[0].latest = Date() } == 0 && left { $0.forecasts[0].latest = nil } == 1 && left { $0.forecasts[0].latest = nil; $0.forecasts[0].earliest = Date() } == 0)
        #expect(Say.pct(99.6) == "99% used" && Say.pct(100) == "100% used")
    }
    @Test func twoWorkspacesWithOneNameStayTwo() {
        func mac(_ m: String, _ id: String, _ native: String?, _ used: Double) -> AccountUsage { var a = row(id, on: m, used: used); a.native = native; return a }
        let r = Accounts.merge([("pro", true, [mac("pro", "1", "n1", 10), mac("pro", "n2", "n2", 70)]), ("mini", true, [mac("mini", "1", "n2", 71)]), ("air", true, [mac("air", "9", "n1", 11)])], names: [:])
        #expect(r.count == 2 && r.map(\.signedInOn) == [["air", "pro"], ["mini", "pro"]] && Set(r.map(\.id)).count == 2); let alone = Accounts.merge([("pro", true, [mac("pro", "1", "n1", 10)]), ("mini", true, [mac("mini", "1", "n2", 71)])], names: [:]); #expect(alone.map(\.id) == ["codex/1", "codex/n2"])
    }
    @Test func twoWorkspacesWithoutANameAreNotGuessedToBeOne() {
        func mac(_ m: String, _ id: String, _ native: String?, _ used: Double, _ ok: Bool, ago: Double, org: String? = nil) -> AccountUsage { var a = row(id, org: org, on: m, used: used, ago: ago); a.native = native; a.ordinaryUsageAllowed = ok; return a }
        for (x, y) in [(nil, nil), ("Studio", nil), (nil, "Studio")] as [(String?, String?)] {
            let pro = mac("pro", "1", "n1", 99, false, ago: 90, org: x), mini = mac("mini", "2", "n2", 10, true, ago: 30, org: y)
            for l in [[("pro", true, [pro]), ("mini", true, [mini])], [("mini", true, [mini]), ("pro", true, [pro])]] {
                let r = Accounts.merge(l, names: [:]); #expect(r.count == 2 && r.first { $0.native == "n1" }?.signedInOn == ["pro"] && r.first { $0.native == "n1" }?.hasRoom(below: 100) == false)
            }
        }
    }
    @Test func theProvidersIDJoinsAccountsAndTheEmailOnlyWhenNobodyHasOne() {
        func mac(_ m: String, _ native: String?, _ used: Double, id: String = "1", org: String? = nil) -> AccountUsage { var a = row(id, org: org, on: m, used: used, name: "a@x.com"); a.native = native; return a }
        func rows(_ l: [AccountUsage]) -> [AccountUsage] { Accounts.merge(l.map { ($0.signedInOn[0], true, [$0]) }, names: [:]) }
        func both(_ x: AccountUsage, _ y: AccountUsage) -> [[AccountUsage]] { [rows([x, y]), rows([y, x])] }
        for r in both(mac("pro", "personal", 99), mac("mini", "team", 10)) { #expect(r.count == 2 && Set(r.map(\.id)).count == 2, "two ids are two accounts") }
        for r in both(mac("pro", "team", 11, id: "1", org: "Shop"), mac("mini", "team", 10, id: "2", org: "Studio")) { #expect(r.count == 1 && r[0].signedInOn == ["mini", "pro"], "one id is one account, whatever its name") }
        for r in both(mac("pro", nil, 11, id: "1", org: "Shop"), mac("mini", nil, 10, id: "2")) { #expect(r.count == 1 && r[0].signedInOn == ["mini", "pro"], "nobody has an id") }
        // One has an id and the other none: it may be either workspace. The one that is known keeps its id and its limits.
        for id in ["1", "2"] { for r in both(mac("pro", "personal", 99), mac("mini", nil, 10, id: id)) {
            #expect(r.count == 2 && Set(r.map(\.id)).count == 2); let known = r.first { $0.native != nil }; #expect(known?.id == "codex/1" && known?.signedInOn == ["pro"] && known?.limits.value?.first?.usedPercent == 99)
            if let other = r.first(where: { $0.native == nil }) { #expect(Accounts.id(of: other, on: "mini") == "codex/\(id)") }
        } }
        #expect(rows([mac("mini", nil, 10), mac("pro", "personal", 99), mac("air", nil, 12)]).map(\.signedInOn) == [["pro"], ["air", "mini"]])
    }
    /// One Codex account on three Macs showed as two or three rows: a Mac whose Codex had not given the id yet had a line of its own.
    @Test func aMacWithoutTheProvidersIDShowsTheSameAccountOnce() {
        let reset = Date().addingTimeInterval(200_000)
        func mac(_ m: String, _ native: String?, _ used: Double, id: String = "1", mail: String? = "a@x.com", org: String? = nil, reset: Date?) -> AccountUsage { var a = row(id, mail: mail, org: org, on: m, used: used, name: "a@x.com"); a.native = native; a.plan = "Pro"; a.limits.value![0].resetsAt = reset; return a }
        func rows(_ l: [AccountUsage], _ names: [String: String] = [:]) -> [AccountUsage] { Accounts.merge(l.map { ($0.signedInOn[0], true, [$0]) }, names: names) }
        let three = [mac("pro", "n1", 40, reset: reset), mac("mini", nil, 41, reset: reset.addingTimeInterval(20)), mac("air", "n1", 40, id: "9", mail: "A@x.com", reset: reset)]
        for l in [three, three.reversed(), [three[1], three[0], three[2]]] {
            let r = rows(l); #expect(r.count == 1 && r[0].signedInOn == ["air", "mini", "pro"] && r[0].displayName == "a@x.com"); #expect(Set(["pro", "mini", "air"].map { Accounts.id(of: r[0], on: $0) }) == ["codex/1", "codex/9"])
            // Each Mac's past is found under the one row.
            let known = [r[0].id] + (Accounts.aliases(r) ?? []).map(\.id); #expect(Set(known).isSuperset(of: ["codex/1", "codex/9"]) && (Accounts.aliases(r) ?? []).allSatisfy { $0.account == r[0].id })
        }
        // A label given to the line that stood by itself, or to another Mac's id, is kept.
        let apart = "codex/" + Text.shortHash("codex/1|no id"); for k in [apart, "codex/9", "codex/1"] { #expect(rows(three, [k: "Studio"]).map(\.displayName) == ["Studio"], "\(k)") }
        // Nothing read there yet: the address and workspace are enough. A week that ends at another time is another account.
        var blind = three[1]; blind.limits = .unknown("Not read yet.", source: "t"); #expect(rows([three[0], blind]).count == 1)
        #expect(rows([three[0], mac("mini", nil, 41, reset: reset.addingTimeInterval(90_000))]).count == 2)
        // With two to choose from it goes to the one whose week ends when its own does, and to none when neither does.
        let team = mac("air", "n2", 70, id: "2", reset: reset.addingTimeInterval(90_000)); let r = rows([three[0], team, three[1]]); #expect(r.count == 2 && r.first { $0.native == "n1" }?.signedInOn == ["mini", "pro"]); #expect(rows([three[0], team, blind]).count == 3)
        // The same address, week and use under two ids is one allowance. An unused week proves nothing.
        #expect(rows([three[0], mac("mini", "other", 41, reset: reset)]).count == 1 && rows([mac("pro", "n1", 0, reset: reset), mac("mini", "other", 0, reset: reset)]).count == 2)
        // No Mac's name is ever part of an account's.
        #expect(!rows([three[0], team, blind]).contains { x in ["(pro)", "(mini)", "(air)"].contains { x.displayName.contains($0) } })
    }
    @Test func aLimitTheNewerAnswerLeavesOutIsStillShownWithItsOwnTime() {
        func mac(_ m: String, _ ago: Double, _ w: [LimitWindow]) -> AccountUsage { var a = row("1", .claude, on: m, ago: ago); a.limits.value = w; return a }
        func w(_ id: String, _ p: Double, reset: Double = 90_000) -> LimitWindow { .init(id: id, title: id, usedPercent: p, resetsAt: Date().addingTimeInterval(reset), durationSeconds: nil) }
        let pro = mac("pro", 400, [w("5h", 10), w("week", 100)]), mini = mac("mini", 100, [w("5h", 12)])
        for l in [[("pro", true, [pro]), ("mini", true, [mini])], [("mini", true, [mini]), ("pro", true, [pro])]] {
            let a = Accounts.merge(l, names: [:])[0]; #expect(a.limits.value?.map(\.usedPercent) == [12, 100] && a.limits.value?.last?.readAt == pro.limits.at && a.limits.value?.first?.readAt == nil)
            #expect(!a.hasRoom(below: 90) && a.hasRoom(below: 90, window: "5h"))
        }
        #expect(Accounts.merge([("pro", true, [mac("pro", 400, [w("week", 100, reset: -5)])]), ("mini", true, [mini])], names: [:])[0].limits.value?.count == 1, "it has been reset since")
        #expect(Accounts.merge([("pro", true, [mac("pro", 90_000, [w("week", 100)])]), ("mini", true, [mini])], names: [:])[0].limits.value?.count == 1, "older than a day")
        #expect(Accounts.merge([("pro", true, [pro]), ("mini", true, [mac("mini", 5, [w("5h", 1), w("week", 2)])])], names: [:])[0].hasRoom(below: 90))
    }
    @Test func aWeekThatWasNotReadThisTimeIsNeverAllClear() async throws {
        let r = try await Rig(); defer { r.done() }; let old = Date().addingTimeInterval(-7200)
        func both(_ week: Double, dated: Bool) -> AccountUsage { var a = row("1", .claude, on: "mini", ago: 30); a.limits.value = [.init(id: "5h", title: "5 hours", usedPercent: 12, resetsAt: nil, durationSeconds: nil), .init(id: "week", title: "Week", usedPercent: week, resetsAt: nil, durationSeconds: nil)]; if dated { a.limits.value![1].readAt = old }; return a }
        #expect(Say.fact(both(97, dated: true)).health == .unknown && Say.fact(both(97, dated: false)).health == .problem && Say.fact(both(50, dated: false)).health == .ok)
        var full = both(20, dated: true); full.limits.value![0].usedPercent = 96; #expect(Say.fact(full).health == .problem, "a warning that is current stands")
        r.w.accounts = [both(97, dated: true)]; await r.fill(); let a = await r.ask("show", ["topic": "usage"]); #expect(a.outcome == .partial); let now = Router.today(FleetSnapshot(me: "pro", macs: [await r.hub.me()], accounts: [both(97, dated: true)], needs: [], events: []), note: nil).text; #expect(now.contains("Week 97% used, read 2 h ago"), "\(now)")
        r.w.accounts = [both(50, dated: false)]; await r.hub.refreshAccounts(); #expect(await r.ask("show", ["topic": "usage"]).outcome == .complete)
        #expect(Hub.points(both(97, dated: true)).map(\.value) == [12, nil] && Hub.points(both(97, dated: false)).map(\.value) == [12, 97])
    }
    @Test func fleetNeverPresentsARetainedLimitAsCurrent() {
        var a = row("1", on: "pro", used: 40)
        var old = LimitWindow(id: "short", title: "Short", usedPercent: 99, resetsAt: nil, durationSeconds: 18000)
        old.readAt = Date().addingTimeInterval(-600); a.limits.value?.append(old)
        var f = FleetSnapshot(me: "pro", macs: [MacSnapshot(id: "pro", title: "Pro")], accounts: [a], needs: [], events: [])
        #expect(FleetAnswer(f).accounts.first?.usedPct == 40 && Say.fleet(f).joined().contains("40% used"))
        f.accounts[0].limits.value = [old]
        #expect(FleetAnswer(f).accounts.first?.usedPct == nil && Say.fleet(f).joined().contains("limits not known"))
    }

    @Test func aMacNeverSendsAReadingItDoesNotTrustItself() {
        var a = row("1", on: "pro", used: 25); a.ordinaryUsageAllowed = true; a.forecasts = [Forecast(windowID: "week", earliest: nil, latest: nil, note: "")]
        let sent = Accounts.dated([a, blank(.claude, "pro")], why: "No answer."); #expect(sent[0].limits.state == .lastKnown && sent[0].forecasts.isEmpty && sent[0].limits.value?.first?.usedPercent == 25 && sent[0].limits.why == "No answer." && sent[1].limits.state == .unknown)
        #expect(Accounts.merge([("mini", true, sent)], names: [:]).first { $0.provider == .codex }?.hasRoom(below: 90) == false)
    }
    @Test func theListKnowsWhatEachMacCallsAnAccount() {
        func mac(_ m: String, _ id: String, _ native: String) -> AccountUsage { var a = row(id, on: m); a.native = native; return a }
        let two = Accounts.merge([("pro", true, [mac("pro", "S", "N1")]), ("mini", true, [mac("mini", "S", "N2")])], names: [:]); #expect(two.map(\.id) == ["codex/S", "codex/N2"] && Accounts.id(of: two[1], on: "mini") == "codex/S" && Accounts.id(of: two[0], on: "pro") == "codex/S")
        #expect(Accounts.aliases(two) == [UsageAlias(mac: "mini", id: "codex/S", account: "codex/N2"), UsageAlias(mac: "-", id: "codex/S", account: "codex/S")])
        let one = Accounts.merge([("pro", true, [mac("pro", "a", "N1")]), ("mini", true, [mac("mini", "b", "N1")])], names: [:]); #expect(one.map(\.id) == ["codex/a"] && Accounts.aliases(one) == [UsageAlias(mac: "mini", id: "codex/b", account: "codex/a")] && Accounts.id(of: one[0], on: "mini") == "codex/b")
        #expect(Accounts.aliases(Accounts.merge([("pro", true, [mac("pro", "a", "N1")]), ("mini", true, [mac("mini", "a", "N1")])], names: [:])) == nil)
    }
    @Test func figuresWithoutAnOwnerStayWithTheirMac() {
        func mine(_ mac: String, _ used: Double) -> AccountUsage { var a = blank(.antigravity, mac); a.limits = .init([.init(id: "w", title: "Weekly", usedPercent: used, resetsAt: nil, durationSeconds: nil)], state: .live, at: Date(), source: "agy usage", why: nil); return a }
        let r = Accounts.merge([("pro", true, [mine("pro", 20)]), ("mini", true, [mine("mini", 70)])], names: [:]); #expect(r.count == 1 && r[0].limits.value == nil && r[0].limits.state == .unknown && r[0].limits.why?.contains("under each Mac") == true)
    }
    @Test func anAntigravityWithoutANameIsKnownByItsWeek() {
        let end = Date().addingTimeInterval(400_000).timeIntervalSince1970.rounded()
        func with(_ a: AccountUsage, _ used: Double, _ ends: Double) -> AccountUsage { var a = a; a.limits = .init([.init(id: "week", title: "Week", usedPercent: used, resetsAt: Date(timeIntervalSince1970: ends), durationSeconds: 604_800)], state: .live, at: Date(), source: "agy usage", why: nil); return a }
        func named(_ id: String, _ mac: String) -> AccountUsage { AccountUsage(id: "antigravity/" + id, provider: .antigravity, email: id + "@example.com", displayName: id, signedInOn: [mac], limits: .unknown("", source: "")) }
        let old = with(blank(.antigravity, "mini"), 10, end + 1)
        let r = Accounts.merge([("pro", true, [with(named("ana", "pro"), 9, end)]), ("mini", true, [old])], names: [:]); #expect(r.count == 1 && r[0].id == "antigravity/ana" && r[0].signedInOn == ["mini", "pro"] && r[0].limits.state == .live && r[0].idsOn?["mini"] == [old.id])
        let two = Accounts.merge([("pro", true, [with(named("ana", "pro"), 9, end)]), ("mini", true, [with(old, 10, end + 60)])], names: [:]); #expect(two.count == 1 && two[0].signedInOn == ["pro"], "another week could be anyone's")
        let blankOnly = Accounts.merge([("pro", true, [with(blank(.antigravity, "pro"), 9, end)]), ("mini", true, [old]), ("air", true, [blank(.antigravity, "air")])], names: [:]); #expect(blankOnly.count == 1 && blankOnly[0].limits.value?.count == 1 && blankOnly[0].signedInOn == ["mini", "pro"])
    }
    @Test func aDeadSignInIsANoteNotAnAccount() {
        let r = Accounts.merge([("pro", true, [blank(.codex, "pro"), blank(.antigravity, "pro")]), ("mini", true, [row("1", on: "mini"), blank(.antigravity, "mini")])], names: [:])
        #expect(r.filter { $0.provider == .codex }.count == 1 && r.first { $0.provider == .codex }?.signInAgainOn == ["pro"])
        #expect(r.filter { $0.provider == .antigravity }.count == 1)
    }
}
