import Foundation
import Testing
@testable import HelperCore

private let noon = Date(timeIntervalSince1970: 1_800_000_000)
private let everything = NoticeChoice(kinds: Set(NoticeKind.choices), awake: true)
private func desk(_ id: String = "a", _ state: Freshness = .live) -> NeedDesk {
    var d = NeedDesk(source: id, state: state, at: noon, on: true); d.kinds = NoticeKind.choices.map(\.rawValue); return d
}
private func account(_ used: Double, length: Double = 604800, left: Double = 7200, at t: Date = noon) -> AccountUsage {
    let w = LimitWindow(id: "week", title: "Week", usedPercent: used, resetsAt: t + left, durationSeconds: length)
    return AccountUsage(id: "codex/a1", provider: .codex, displayName: "CloverQuay", limits: .init([w], state: .live, at: t, source: "a"))
}
private let worker = AgentRun(id: "j1", pid: 9, tool: "codex", host: "Shell", project: "Orchard", startedAt: noon - 1200, cpuPercent: 40, busy: true)
private let disk = DriveInfo(id: "d1", name: "BirchTarn", kind: .external, mountPath: "/Volumes/BirchTarn", totalBytes: 100_000, freeBytes: 20_000, keepFreeBytes: 10_000)
private let interruption = AwakeInterruption(id: "i1", at: noon, why: "heat")

private extension NoticeWatch {
    mutating func pending(_ t: Date = noon) -> [Notice] { due(me: desk(), others: [], choice: everything, at: t) }
    mutating func send(_ t: Date, early: Bool = false) -> [NoticeGroup] { let all = pending(t); return take(all, early: early, sound: true, at: t) }
    mutating func incident(_ id: String, at t: Date = noon) { look(provider: "p1", incident: id, source: "a", at: t) }
}

@Suite struct NoticeRuleTests {
    @Test func onlyThreeKindsStartOnAndEachSwitchStandsAlone() {
        let c = Config(macID: "a", macTitle: "Cedar"), usual = NoticeChoice(kinds: [.need, .finished, .expiring], long: 20, awake: false)
        #expect(c.notify == false && c.noticeChoice == usual && NoticeChoice() == usual)
        for k in NoticeKind.choices {
            var changed = c, want = usual; changed.notifyKinds = [k.rawValue: !usual.kinds.contains(k)]; want.kinds.formSymmetricDifference([k])
            #expect(changed.noticeChoice == want && changed.notify == false, "\(k)")
        }
    }

    // A second look and a fresh watch both get the same facts, even for news worked out anew each time.
    private func once(_ w: inout NoticeWatch, _ kind: NoticeKind, _ code: String, at t: Date = noon, again: (inout NoticeWatch) -> Void) throws {
        let due = w.pending(t); #expect(due.map(\.known) == [kind] && due.map(\.code) == [code])
        let sent = w.take(due, early: true, sound: false, at: t); #expect(sent.count == 1 && sent.first?.notices == due)
        let data = try Wire.encoder().encode(w.book)
        again(&w); #expect(w.pending(t + 1).isEmpty)
        w = NoticeWatch(try Wire.decoder().decode(NoticeWatch.Book.self, from: data))
        again(&w); #expect(w.send(t + 121, early: true).isEmpty, "\(kind) \(code)")
    }
    private func ended(_ minutes: Int) throws -> NoticeWatch.Ended {
        var w = NoticeWatch()
        for i in 0...minutes { _ = w.look(agents: [worker], complete: true, at: noon - Double((minutes - i) * 60)) }
        _ = w.look(agents: [], complete: true, at: noon + 1)
        return try #require(w.look(agents: [], complete: true, at: noon + 2).first)
    }
    @Test func twentyMinutesCountsAndOnlyAnErrorCanCutItShort() throws {
        let cases: [(Int, RunStop, String?)] = [(19, .finished, nil), (20, .finished, "finished"), (1, .error, "error"), (30, .interrupted, nil), (20, .limit, "limit"), (20, .unknown, "stopped")]
        for (minutes, stop, code) in cases {
            var w = NoticeWatch(); let job = try ended(minutes); #expect(job.minutes == minutes)
            func finish(_ w: inout NoticeWatch) { w.add(job, stop: stop, source: "a", at: noon) }
            finish(&w)
            if let code { try once(&w, .finished, code, again: finish) } else { #expect(w.send(noon, early: true).isEmpty, "\(stop) \(minutes)") }
        }
    }
    /// Two chats that ended differently at the same time: which one was the job is not known, so how it ended is not said.
    @Test func howAJobEndedIsSaidOnlyWhenOneAnswerFits() throws {
        var job = try ended(30); func fact(_ s: RunStop, _ project: String?) -> RunFact { var f = RunFact(mac: "a", run: "r-\(s)", provider: .codex, stop: s); f.project = project; f.stopAt = noon; return f }
        #expect(NoticeWatch.stop(of: job, in: [fact(.finished, "Orchard"), fact(.error, "Meadow")], at: noon) == .finished)
        #expect(NoticeWatch.stop(of: job, in: [fact(.finished, "Orchard"), fact(.error, "Orchard")], at: noon) == nil); #expect(NoticeWatch.stop(of: job, in: [], at: noon) == nil)
        job.project = nil; #expect(NoticeWatch.stop(of: job, in: [fact(.error, "Meadow")], at: noon) == .error)
    }
    @Test func onlyAWholeDayOrLongerWithPlentyLeftInItsLastDayCounts() throws {
        let cases: [(Double, Double, Double, Bool)] = [(86399, 7200, 10, false), (86400, 7200, 10, true), (604800, 86401, 10, false), (604800, 86400, 10, true), (604800, 7200, 98, false), (604800, 7200, 80, true), (86400, 43200, 60, false)]
        for (length, left, used, tell) in cases {
            var w = NoticeWatch(); let a = account(used, length: length, left: left)
            w.look(accounts: [a], at: noon)
            if tell { #expect(w.pending().first?.left == 100 - used); try once(&w, .expiring, "unused") { $0.look(accounts: [a], at: noon + 1) } }
            else { #expect(w.pending().isEmpty, "\(length) \(left) \(used)") }
        }
    }
    @Test func onlyRunningOutIsNewsAndOnlyThenIsAResetNews() throws {
        var w = NoticeWatch(); let full = account(100, left: 300), fresh = account(1, left: 604800, at: noon + 301)
        w.look(accounts: [full], at: noon); #expect(w.pending().isEmpty)
        w = NoticeWatch(); w.look(accounts: [account(80, left: 300)], at: noon); w.look(accounts: [fresh], at: noon + 301); #expect(w.pending(noon + 301).isEmpty)
        w = NoticeWatch(); w.look(accounts: [account(90, left: 300)], at: noon - 1); w.look(accounts: [full], at: noon)
        try once(&w, .limits, "used_up") { $0.look(accounts: [full], at: noon + 1) }
        w.look(accounts: [fresh], at: noon + 301); try once(&w, .limits, "reset", at: noon + 301) { $0.look(accounts: [fresh], at: noon + 302) }
    }
    @Test func aMissingDriveAndOneBelowItsReserveAreEachToldOnce() throws {
        var w = NoticeWatch(), low = disk; low.freeBytes = low.keepFreeBytes - 1
        func read(_ w: inout NoticeWatch, _ all: [DriveInfo], _ t: Date) { w.look(chatDrive: disk.id, in: all, source: "a", at: t) }
        read(&w, [disk], noon - 70); read(&w, [], noon - 60); read(&w, [], noon - 1); #expect(w.pending(noon - 1).isEmpty)
        read(&w, [], noon); try once(&w, .drive, "missing") { read(&$0, [], noon + 1) }
        read(&w, [disk], noon + 150); #expect(w.pending(noon + 150).isEmpty)
        read(&w, [low], noon + 160); try once(&w, .drive, "low", at: noon + 160) { read(&$0, [low], noon + 161) }
    }
    private func lost(_ w: inout NoticeWatch, working: Bool = true, online: Bool = true) -> MacSnapshot {
        let q = NeedItem(id: "n1", mac: "b", text: "PaintTheHedges", by: "codex", ref: nil, createdAt: noon - 100)
        var m = MacSnapshot(id: "b", title: "JadeMill", takenAt: noon - 100, agents: working ? [worker] : [], needs: [q]); m.desk = desk("b")
        w.look(macs: [m], isOnline: true, at: noon - 100); m.state = .lastKnown; m.desk?.state = .lastKnown
        for t in [noon - 90, noon] { w.look(macs: [m], isOnline: online, at: t) }; return m
    }
    @Test func losingAWorkingMacCountsOnlyWhileWeAreOnline() throws {
        for (working, online) in [(false, true), (true, false), (true, true)] {
            var w = NoticeWatch(); let m = lost(&w, working: working, online: online)
            if working && online { try once(&w, .mac, "away") { $0.look(macs: [m], isOnline: true, at: noon + 1) } }
            else { #expect(w.pending().isEmpty, "\(working) \(online)") }
        }
    }
    @Test func theSameIncidentAndInterruptionAreEachToldOnce() throws {
        var w = NoticeWatch(); w.incident("i2"); try once(&w, .provider, "incident") { $0.incident("i2", at: noon + 1) }
        w = NoticeWatch(); w.look(interruption: interruption, source: "a")
        var off = desk(); off.on = false
        let due = w.due(me: off, others: [], choice: everything, at: noon); #expect(due.map(\.known) == [.awake] && w.ready(due, at: noon) == noon)
        w.seen(due, at: noon)       // The app shows ordinary news, but the interruption still needs its own alert.
        try once(&w, .awake, "heat") { $0.look(interruption: interruption, source: "a") }
    }
    @Test func justOneLiveMacWithTheKindOnTellsAndTheOtherRemembers() {
        for state in [Freshness.live, .lastKnown, .unknown] {
            for enabled in [true, false] {
                var a = desk("a", state), b = desk("b"), first = NoticeWatch(), second = NoticeWatch(), choice = everything
                if !enabled { a.kinds = ["need"]; choice.kinds = [.need] }
                first.look(accounts: [account(10)], at: noon); second.look(accounts: [account(10)], at: noon)
                let x = first.due(me: a, others: [b], choice: choice, at: noon), y = second.due(me: b, others: [a], choice: everything, at: noon)
                let leads = state == .live && enabled
                #expect(x.map(\.code) == (leads ? ["unused"] : []) && y.map(\.code) == (leads ? [] : ["unused"]), "\(state) \(enabled)")
                let left = first.take(x, early: true, sound: false, at: noon), right = second.take(y, early: true, sound: false, at: noon)
                #expect((left + right).flatMap(\.notices).map(\.code) == ["unused"])
                if leads {
                    a.told = first.told; a.on = false
                    #expect(second.due(me: b, others: [a], choice: everything, at: noon + 1).isEmpty)
                } else {
                    b.told = second.told
                    #expect(first.due(me: desk(), others: [b], choice: everything, at: noon + 1).isEmpty)
                }
            }
        }
    }
    @Test func newsGathersForTenSecondsThenWaitsTwoMinutesUnlessTakenEarly() {
        var w = NoticeWatch(); w.incident("one"); #expect(w.send(noon).isEmpty)
        w.incident("two", at: noon + 9); #expect(w.send(noon + 9).isEmpty)
        let groups = w.send(noon + 10); #expect(groups.count == 1 && groups.first?.notices.count == 2)
        w.incident("three", at: noon + 11); #expect(w.send(noon + 11).isEmpty); #expect(w.send(noon + 129).isEmpty)
        #expect(w.send(noon + 130).first?.notices.count == 1)
        w.incident("four", at: noon + 131); #expect(w.send(noon + 131, early: true).first?.notices.count == 1)
    }
    @Test func expiredNewsAndNewsAlreadySeenStaySilent() throws {
        var w = NoticeWatch(); w.incident("old"); let old = try #require(w.pending().first)
        #expect(w.send(old.until + 1, early: true).isEmpty)
        w.incident("seen", at: old.until + 2); let due = w.pending(old.until + 2); #expect(due.count == 1)
        w.seen(due, at: old.until + 2); w.incident("seen", at: old.until + 3); #expect(w.send(old.until + 20, early: true).isEmpty)
    }
    @Test func theWireCarriesNoChatWordsOrNamesOfAccountsMacsOrDrives() throws {
        var w = NoticeWatch(); let m = lost(&w), job = try ended(20)
        var fact = RunFact(mac: m.id, run: job.id, provider: .codex, stop: .finished); fact.project = job.project; fact.stopAt = noon; fact.claim = m.needs.first?.text
        let stop = try #require(NoticeWatch.stop(of: job, in: [fact], at: noon)); w.add(job, stop: stop, source: "a", at: noon)
        var low = disk; low.freeBytes = 1; w.look(chatDrive: low.id, in: [low], source: "a", at: noon)
        w.look(accounts: [account(95)], at: noon - 1); var other = account(10); other.id = "codex/b2"
        w.look(accounts: [account(100), other], at: noon); w.incident("i3"); w.look(interruption: interruption, source: "a")
        // Requests travel in the separate ledger, checked with the request sender in NewsTests.
        let all = w.pending(); #expect(Set(all.compactMap(\.known)) == Set(NoticeKind.allCases).subtracting([.need]))
        for n in all {
            let json = String(decoding: try Wire.encoder().encode(n), as: UTF8.self)
            for word in ["PaintTheHedges", "JadeMill", "BirchTarn", "CloverQuay"] { #expect(json.contains(word) == false, "\(n.kind) \(word)") }
        }
    }
}

@Suite struct StatusParserTests {
    private func state(_ s: String) -> ProviderState? { StatusParser.read(Data(s.utf8), at: noon)?.state }
    @Test func onlyAnExplicitAllClearMeansWorking() {
        #expect(state(#"{"status":{"indicator":"none"},"incidents":[]}"#) == .working)
        #expect(state(#"{"status":{"indicator":"none"}}"#) == .working)
        for word in ["minor", "major", "critical", "maintenance"] { #expect(state(#"{"status":{"indicator":"\#(word)"}}"#) == .incident) }
    }
    @Test func theOpenIncidentHasItsOwnTitleAndId() throws {
        let page = #"{"status":{"indicator":"major"},"incidents":[{"status":"resolved","name":"Old"},{"id":"i7","status":"investigating","name":"Slow replies"}]}"#
        let r = try #require(StatusParser.read(Data(page.utf8), at: noon)); #expect(r.state == .incident && r.incident == "i7" && r.title == "Slow replies")
    }
    @Test func unreadableAndUnfamiliarPagesNeverSayWorking() {
        for page in ["", "not JSON", "[]", "{}", #"{"status":true}"#, #"{"status":{"indicator":1}}"#, #"{"status":{"indicator":"none"},"incidents":{}}"#, #"{"status":{"indicator":"violet"}}"#] {
            #expect((state(page) ?? .unknown) == .unknown, "\(page)")
        }
    }
    @Test func depthAndSizeAreCheckedEvenOnAnAllClear() {
        let n = JSONDepth.value, deep = String(repeating: "[", count: n) + "0" + String(repeating: "]", count: n)
        #expect((state(#"{"status":{"indicator":"none"},"extra":\#(deep)}"#) ?? .unknown) == .unknown)
        let good = #"{"status":{"indicator":"none"}}"#, full = good + String(repeating: " ", count: StatusParser.cap - good.utf8.count)
        #expect(state(full) == .working); #expect((state(full + " ") ?? .unknown) == .unknown)
    }
    @Test func incidentTitlesAreShortPlainTextWithoutControlsOrEscapeCodes() throws {
        for name in ["Slow\n\u{0}\tanswers", "\u{1b}[31mSlow\u{1b}[0m answers", "\u{200f}Slow\u{202e} answers\u{2069}", "<b>Slow</b> answers", "Slow " + String(repeating: "a", count: 5000)] {
            let page: [String: JSONValue] = ["status": .object(["indicator": "minor"]), "incidents": .array([.object(["name": .string(name)])])]
            let r = try #require(StatusParser.read(try Wire.encoder().encode(page), at: noon)); #expect(r.state == .incident)
            let title = try #require(r.title); #expect(title.contains("Slow") && title.count <= 80)
            for bad in ["\n", "\t", "\u{0}", "\u{1b}", "[31m", "[0m", "\u{200f}", "\u{202e}", "\u{2069}", "<b>", "</b>"] { #expect(title.contains(bad) == false, "\(title)") }
        }
    }
}
