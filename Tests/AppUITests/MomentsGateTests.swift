import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// The gate of the small moments, and moment 7: the project’s own notes.
@Suite @MainActor struct MomentsGateTests {
    private final class Now { var t = 100.0, quiet = false }
    private func stage(_ n: Now, _ d: UserDefaults? = nil) -> MomentStage { MomentStage(defaults: d, clock: { n.t }, quiet: { n.quiet }) }
    private func store() -> (UserDefaults, String) { let n = "moments.test.\(UUID().uuidString)"; return (UserDefaults(suiteName: n)!, n) }

    @Test func oneAtATimeAndTheLaterOneIsNotLost() {
        let n = Now(), s = stage(n)
        #expect(s.begin(.reviewRead, seen: true, once: "a")); #expect(!s.begin(.freshWeek, seen: true, once: "w") && !s.wasTold(.freshWeek, "w"))      // the stage is taken: it may come at the next look
        n.t += Moment.reviewRead.seconds - 0.01; #expect(!s.begin(.needle, seen: true)); n.t += 0.02; #expect(s.begin(.freshWeek, seen: true, once: "w") && s.wasTold(.freshWeek, "w"))
        #expect(!s.begin(.needle, seen: true)); s.end(); #expect(s.begin(.needle, seen: true))      // a click frees it
    }
    @Test func onlyWhereSomebodyLooks() { let s = stage(Now()); #expect(!s.begin(.reviewRead, seen: false, once: "a") && !s.wasTold(.reviewRead, "a")); #expect(s.begin(.reviewRead, seen: true, once: "a")) }
    /// Reduce Motion, Low Power Mode, a hot Mac: nothing plays, the fact is told all the same, and the stage stays free.
    @Test func quietPlaysNothingAndTheFactIsTold() {
        let n = Now(), s = stage(n); n.quiet = true; #expect(!s.begin(.lastBit, seen: true, once: "a") && s.wasTold(.lastBit, "a")); n.quiet = false
        #expect(!s.begin(.lastBit, seen: true, once: "a") && s.begin(.lastBit, seen: true, once: "b"))
        n.quiet = true; #expect(!s.begin(.freshWeek, seen: true, once: "c") && s.wasTold(.freshWeek, "c"))      // also while another one still has the stage: its end picture is there
    }
    @Test func eachFactOnceAlsoAfterARestart() {
        let (d, name) = store(); defer { d.removePersistentDomain(forName: name) }
        let n = Now(), s = stage(n, d); #expect(s.begin(.reviewRead, seen: true, once: "a")); s.end(); #expect(!s.begin(.reviewRead, seen: true, once: "a") && s.begin(.reviewAnswered, seen: true, once: "a"))      // the same review, another moment
        let again = stage(n, d); #expect(again.wasTold(.reviewRead, "a") && !again.begin(.reviewRead, seen: true, once: "a") && again.begin(.reviewRead, seen: true, once: "b"))
        s.end(); #expect(s.begin(.needle, seen: true)); s.end(); #expect(s.begin(.needle, seen: true))      // no fact, nothing to remember
    }
    @Test func atMostThreeHundredAreKeptAndTheOldestGo() {
        let (d, name) = store(); defer { d.removePersistentDomain(forName: name) }
        let s = stage(Now(), d); for i in 0..<340 { s.end(); #expect(s.begin(.reviewRead, seen: true, once: "\(i)")) }
        #expect((d.dictionary(forKey: MomentStage.key) ?? [:]).count == MomentStage.most && s.wasTold(.reviewRead, "339") && !s.wasTold(.reviewRead, "0"))
    }
    /// Pictures and films write nothing.
    @Test func madeUpDataNeverWrites() { let was = UserDefaults.standard.dictionary(forKey: MomentStage.key)?.count, s = stage(Now()); _ = s.begin(.reviewRead, seen: true, once: "film"); #expect(UserDefaults.standard.dictionary(forKey: MomentStage.key)?.count == was) }

    // MARK: The acts
    static let acts: [FaceAct] = [.reads(1), .reads(3), .reads(6), .reads(40), .nightShift, .carries(0), .carries(3), .carries(5), .carries(10), .landed]
    private func run(_ f: inout FaceActor) -> [(t: Double, pose: MahFace, full: Double)] { var out = [(f.t, f.pose, f.filled)]; while out.count < 600 { let on = f.step(1.0 / 60); out.append((f.t, f.pose, f.filled)); if !on { break } }; return out }
    @Test func eachEndsOnItsStillPictureWithinTwoSeconds() {
        for a in Self.acts { var f = a.enters; f.play(a, toward: .init(dx: 0.6, dy: 1)); let p = run(&f), end = FaceActor(stillAt: a, toward: .init(dx: 0.6, dy: 1))
            #expect(p.last!.t <= 2 && f.pose == end.pose && f.filled == end.filled && f.pose.body == .still && !f.isMoving, "\(a) \(p.last!.t) \(f.pose)") }
    }
    @Test func heReadsDownTheListThenLooksUpAndIsGlad() {
        var f = FaceAct.reads(6).enters; f.play(.reads(6)); let p = run(&f), low = p.max { $0.pose[.lookY] < $1.pose[.lookY] }!, blink = p.first { $0.t > 0.6 && $0.pose[.open] < 0.1 }!, glad = p.max { $0.pose.up < $1.pose.up }!
        #expect(low.pose[.lookX] < -7 && low.pose[.lookY] > 9 && low.t < 0.75 && low.pose[.turn] < -3 && low.pose[.gap] < -2 && blink.t < glad.t && glad.t > 1 && glad.pose.up > 40 && glad.pose[.open] < 0.05 && abs(glad.pose[.lookY]) < 1 && abs(glad.pose[.lookX]) < 1)
        var one = FaceAct.reads(1).enters; one.play(.reads(1)); #expect(run(&one).map { $0.pose[.lookY] }.max()! < 2)      // one finding: only so far down
    }
    @Test func afterTheNightTheLongestStretchWithShutEyes() {
        var f = FaceAct.nightShift.enters; #expect(abs(f.pose[.open] - 0.42) < 0.001 && f.pose[.turn] > 3); f.play(.nightShift); let p = run(&f), top = p.max { $0.pose[.high] < $1.pose[.high] }!, wide = p.first { $0.t > top.t && $0.pose[.open] > 1 }!, glad = p.max { $0.pose.up < $1.pose.up }!
        #expect(top.pose[.high] > 1.15 && top.pose[.gap] > 20 && top.pose.up < 3 && top.pose[.open] < 0.05 && wide.t < 1.1 && glad.t > wide.t && glad.pose.up > 30 && glad.pose[.open] < 0.05 && p.map { $0.pose[.gap] }.min()! < -8 && p.last!.t <= 2, "\(top.t) \(wide.t) \(glad.t) \(p.last!.t)")
    }
    /// The level goes up by its tenth and nothing else moves, but for a look at the drive at nought and at the half.
    @Test func theLevelIsTheShareAndHeLooksOnlyTwice() {
        for n in 0...10 { var f = FaceActor(stillAt: .carries(max(0, n - 1))); f.play(.carries(n), toward: .init(dx: 0.6, dy: 1)); let p = run(&f); #expect(abs(f.filled - Double(n) / 10) < 0.0001)
            #expect(p.contains { $0.pose[.lookY] > 5 } == (n == 0 || n == 5), "\(n)"); #expect(p.allSatisfy { $0.pose.up == 0 && $0.pose[.high] == 1 }) }
        for (n, said) in [(-3, 0.0), (99, 1)] { #expect(FaceActor(stillAt: .carries(n)).filled == said) }
        var in3 = FaceAct.carries(3).enters; #expect(in3.filled == 0.3); in3.play(.carries(3)); #expect(run(&in3).allSatisfy { abs($0.full - 0.3) < 1e-9 })      // a page opened half way: it stands there, it did not just happen
    }
    /// It is there: he leaps with a full lid, and it empties while he is in the air.
    @Test func landedIsGladWhileTheLidIsFullAndThenItSinks() {
        var f = FaceActor(stillAt: .carries(9)); f.play(.landed); let p = run(&f), off = p.first { $0.pose.up > 1 }!, sunk = p.first { $0.t > 0.3 && $0.full < 0.05 }!, top = p.max { $0.pose.up < $1.pose.up }!
        #expect(off.t < 0.35 && off.full > 0.95 && top.pose.up > 100 && top.pose[.open] < 0.05 && top.full > 0.5 && sunk.t > 0.75 && p.last!.t <= 2, "\(off.t) \(top.t) \(top.full) \(sunk.t) \(p.last!.t)")
    }
    /// With Reduce Motion, in Low Power Mode or on a hot Mac each act is its last picture.
    @Test func aQuietMacShowsTheLastPicture() {
        let w = window(); defer { w.close() }
        for a in Self.acts + [.ready, .greets] { let v = FaceView(.away, toward: .zero, plays: true); v.isQuiet = { true }; v.frame = .init(x: 0, y: 0, width: 64, height: 47); w.contentView!.addSubview(v); let n = v.frames
            v.show(a, toward: .zero); #expect(!v.isMoving && !v.breathes && v.frames == n + 1, "\(a)"); v.removeFromSuperview() }
    }
    @Test func threeSecondsLaterNothingIsLeft() async throws {
        guard NSScreen.main != nil else { return }; let w = window(onScreen: true); defer { w.close() }
        let all = Self.acts.map { a in let v = FaceView(.away, toward: .zero, plays: true); v.isQuiet = { false }; v.frame = .init(x: 0, y: 0, width: 44, height: 32); w.contentView!.addSubview(v); v.show(a, toward: .init(dx: 0.6, dy: 1)); #expect(v.isMoving, "\(a)"); return v }
        // By the face's own clock, not the wall's: a busy Mac gives it fewer turns, and then it needs longer. At 60 pictures a second three seconds are 180, and coming on screen draws a few.
        let end = CACurrentMediaTime() + 90; while all.contains(where: { $0.isMoving || $0.breathes }), CACurrentMediaTime() < end { try await Task.sleep(for: .milliseconds(50)) }
        for v in all { #expect(!v.isMoving && !v.breathes, "\(v.act)"); let n = v.frames; #expect(n > 10 && n < 190, "\(v.act) \(n)"); #expect((v.layer?.sublayers ?? []).allSatisfy { ($0.animationKeys() ?? []).isEmpty }) }
        let n = all.map(\.frames); try await Task.sleep(for: .seconds(1)); #expect(all.map(\.frames) == n)
    }
    /// `onScreen`: the clock of a view only runs on a display.
    private func window(onScreen: Bool = false, _ size: NSSize = .init(width: 80, height: 60)) -> NSWindow { let at = onScreen ? NSScreen.main?.visibleFrame.origin : nil, w = NSWindow(contentRect: .init(origin: at ?? .init(x: -9000, y: -9000), size: size), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false; if onScreen { w.level = .floating }; w.orderFrontRegardless(); return w }

    /// What a whole large copy costs on the real page, in this process and in the window server, beside the same readings without him: `MOMENTS_MEASURE=1 swift test --filter whatAWholeCopyCosts`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MOMENTS_MEASURE"] != nil)) func whatAWholeCopyCosts() async throws {
        func mine() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
        func server() -> Double {
            let p = Process(), o = Pipe(); p.executableURL = URL(filePath: "/bin/ps"); p.arguments = ["-axo", "time=,comm="]; p.standardOutput = o; guard (try? p.run()) != nil else { return 0 }
            let all = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
            return all.split(separator: "\n").first { $0.hasSuffix("/WindowServer") }.map { $0.split(separator: " ")[0].split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) } } ?? 0
        }
        guard case .object(var h) = SettingsPreview.history else { return }; h["counts"] = ["items": 6630, "waiting": 0, "uncopied": 0]
        for turn in 1...4 { for isHe in [false, true] {
            let store = SettingsStore(model: .preview(.calm), preview: .ready), w = window(onScreen: true, .init(width: 640, height: 400)); w.contentViewController = NSHostingController(rootView: HistoryTab().environment(store).frame(width: 640, height: 400)); try await Task.sleep(for: .seconds(1.5))
            func say(_ n: Int) { h["state"] = n > 10 ? "checked" : "running"; h["progress"] = n > 10 ? .null : ["step": .string(isHe ? "Checking" : "Other"), "done": .number(Double(n * 663)), "of": 6630, "startedAt": Wire.value(Self.began)]; if n > 10 { h["lastChecked"] = Wire.value(Date()) }; store.live["history"] = .object(h) }
            var line = "MEASURE \(turn) \(isHe ? "MAH" : "symbol"):"
            for (name, all, each) in [("ten steps", Array(0...10), 1.0), ("the end", [11], 2.0), ("rest", [12], 5.0)] { let c = mine(), v = server(), t = CACurrentMediaTime(); for n in all { if n < 12 { say(n) }; try await Task.sleep(for: .seconds(each)) }
                line += String(format: " %@ %.1f s: app %.0f ms, window server (all programs) %.0f ms;", name, CACurrentMediaTime() - t, 1000 * (mine() - c), 1000 * (server() - v)) }
            print(line); w.close(); try await Task.sleep(for: .seconds(0.5))
        } }
    }

    // MARK: Safe on the drive
    private static let began = Date(timeIntervalSince1970: 1_800_000_000)
    private func copies(_ state: String, _ done: Int? = nil, of: Int = 0, step: String = "Checking", checked: Double = -86400, _ more: [String: JSONValue] = [:]) -> CopiesState {
        var r: [String: JSONValue] = ["on": true, "paused": false, "state": .string(state), "counts": ["items": 6630, "waiting": 0, "uncopied": 0], "lastChecked": Wire.value(Self.began.addingTimeInterval(checked))]
        if let done { r["progress"] = ["step": .string(step), "done": .number(Double(done)), "of": .number(Double(of)), "startedAt": Wire.value(Self.began)] }
        return CopiesState(.object(r.merging(more) { $1 }))
    }
    private func play(_ all: [CopiesState], begin: Bool = true) -> [FaceAct?] { var w = CarryWatch(); return all.map { w.look($0) { begin }; return w.act } }

    @Test func aLargeCopyFillsTheLidAndEndsGlad() {
        #expect(play([copies("checked"), copies("running", 0, of: 6630), copies("running", 700, of: 6630), copies("running", 3315, of: 6630), copies("running", 6630, of: 6630), copies("checked", checked: 700), copies("checked", checked: 700)]) == [nil, .carries(0), .carries(1), .carries(5), .carries(10), .landed, .landed])
        #expect(play([copies("running", 60, of: 200), copies("checked", checked: 700), copies("running", 1, of: 9), copies("checked", checked: 900)]) == [.carries(3), .landed, nil, nil])      // the next small one has its symbol again
    }
    @Test func theSmallOnesOfEveryDayKeepTheirSymbol() {
        #expect(play([copies("running", 0, of: 49), copies("running", 30, of: 49), copies("checked", checked: 700)]) == [nil, nil, nil]); #expect(play([copies("running", 0, of: 50)]) == [.carries(0)])
        #expect(play([copies("running", 6627, of: 6630), copies("checked", checked: 700)]) == [nil, nil])      // three new ones, and all the others are counted as done
        #expect(play([copies("running", 0, of: 900, step: "Deleting expired versions"), copies("running")]) == [nil, nil])      // no copy at all
    }
    @Test func gladOnlyForARunThatWasSeenAndWentWell() {
        #expect(play([copies("checked", checked: 700)]) == [nil]); let on = copies("running", 300, of: 600)
        for (why, end) in [("old", copies("checked")), ("waits", copies("checked", checked: 700, ["counts": ["items": 600, "waiting": 2]])), ("uncopied", copies("checked", checked: 700, ["counts": ["items": 600, "uncopied": 1]])),
            ("problem", copies("checked", checked: 700, ["problems": [["id": "copy", "text": "A saved chat didn’t match."]]])), ("interrupted", copies("checked", checked: 700, ["job": ["state": "interrupted"]])), ("gap", copies("checked", checked: 700, ["gap": ["from": Wire.value(Self.began), "to": .null]])),
            ("incomplete", copies("incomplete", checked: 700)), ("waiting", copies("waiting", checked: 700)), ("off", copies("off", checked: 700)), ("unknown", copies("something new", checked: 700)), ("held", copies("paused", checked: 700, ["paused": true]))] {
            #expect(play([on, end]) == [.carries(5), nil], "\(why)"); #expect(play([on, end, copies("checked", checked: 900)]).last! == nil, "\(why)")      // nor afterwards
        }
        #expect(play([on, copies("checked", checked: 700)], begin: false) == [.carries(5), nil])      // nobody looked, or the stage was taken: the tick is there
        #expect(CarryWatch.least == 50 && play([.checking]) == [nil])
    }
    @Test func aMoveToAnotherFolderIsCarriedToo() {
        func m(_ n: Int) -> CopiesState { copies("moving", ["message": "Changing folder", "move": ["id": "m_1", "from": "unas", "to": "ssd", "done": .number(Double(n)), "of": 6630]]) }
        #expect(play([m(0), m(1204), copies("running", 1300, of: 6630, step: "Changing folder"), copies("running"), copies("checked", checked: 700)]) == [.carries(0), .carries(1), .carries(1), .carries(1), .landed])
        #expect(CopiesState(SettingsPreview.changing.live["history"]!).share?.tenths == 1)
    }
    private func copies(_ state: String, _ more: [String: JSONValue]) -> CopiesState { copies(state, nil, checked: -86400, more) }
    /// The stage is asked once for an end, and not at every look after it.
    @Test func theStageIsAskedOnce() { var w = CarryWatch(), n = 0; for s in [copies("running", 0, of: 600), copies("checked", checked: 700), copies("checked", checked: 700), copies("checked", checked: 700)] { w.look(s) { n += 1; return true } }; #expect(n == 1) }
}
