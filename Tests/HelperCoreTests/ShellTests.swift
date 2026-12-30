import Foundation
import Testing
@testable import HelperCore

@Suite(.serialized) struct ShellTests {
    func sh(_ s: String, input: String? = nil, timeout: TimeInterval = 20) async -> ShellResult { await Shell.run("/bin/sh", ["-c", s], input: input, timeout: timeout) }

    @Test func outputErrorsStatusAndInput() async {
        let a = await sh("echo out; echo err >&2; exit 3"); #expect(a.status == 3 && a.out == "out\n" && a.err == "err\n" && !a.ok && !a.timedOut)
        let big = await sh("dd if=/dev/zero bs=65536 count=64 2>/dev/null | tr '\\0' x; dd if=/dev/zero bs=65536 count=64 2>/dev/null | tr '\\0' y >&2"); #expect(big.ok && big.out.utf8.count == 4_194_304 && big.err.utf8.count == 4_194_304)
        let words = String(repeating: "é line\n", count: 200_000), back = await sh("cat", input: words); #expect(back.ok && back.out == words)
        #expect(await sh("cat", input: "").out == ""); #expect(await sh("cat").ok)      // no input is the end of input
        #expect(await sh("exit 0", input: words).ok)                                    // it never reads what it is sent
        let none = await Shell.run("/no/such/tool", []); #expect(none.status == 127 && !none.err.isEmpty)
        let there = await Shell.run("/bin/sh", ["-c", "pwd; echo $WORD"], env: ["WORD": "here"], cwd: "/usr"); #expect(there.out == "/usr\nhere\n")
    }
    @Test func aProgramThatWillNotStopIsStopped() async {
        var t = Date(); let a = await sh("echo first; exec sleep 30", timeout: 0.3); #expect(a.timedOut && !a.ok && a.out == "first\n" && Date().timeIntervalSince(t) < 2)
        t = Date(); let b = await sh("trap '' TERM; echo x; while :; do sleep 0.1; done", timeout: 0.3); #expect(b.timedOut && Date().timeIntervalSince(t) < 6)
    }
    @Test func somethingLeftBehindDoesNotHoldTheAnswer() async {
        let t = Date(), a = await sh("(sleep 20) & echo done"); #expect(a.status == 0 && a.out == "done\n" && !a.timedOut); #expect((2.5...5).contains(Date().timeIntervalSince(t)))
    }
    /// Short ones, ones that are cut off, ones that leave their input unread and ones that are not there, all together. Each gets its own answer.
    @Test func manyShortProgramsSomeCutOffPartWay() async {
        let big = String(repeating: "x", count: 300_000)
        let wrong = await withTaskGroup(of: String?.self) { g in
            for i in 0..<240 { g.addTask {
                switch i % 6 {
                case 0: let r = await Shell.run("/bin/echo", ["a\(i)"]); return r.status == 0 && r.out == "a\(i)\n" ? nil : "echo \(r)"
                case 1: let r = await Shell.run("/bin/sleep", ["60"], timeout: Double(i % 40) / 1000); return r.timedOut ? nil : "sleep \(r)"
                case 2: let r = await Shell.run("/usr/bin/true", [], input: big); return r.status == 0 ? nil : "true \(r)"
                case 3: let r = await Shell.run("/bin/cat", [], input: big, timeout: 60); return r.status == 0 && r.out == big ? nil : "cat \(r.status) \(r.out.count) \(r.err)"
                case 4: let r = await Shell.run("/usr/bin/yes", [], timeout: 0.03); return r.timedOut ? nil : "yes \(r.status) \(r.err)"
                default: let r = await Shell.run("/no/such", [], input: big); return r.status == 127 ? nil : "none \(r.status)"
                } } }
            return await g.reduce(into: [String]()) { if let x = $1 { $0.append(String(x.prefix(200))) } }
        }
        #expect(wrong.isEmpty, "\(wrong)")
    }
    private func child(_ tool: String, _ args: [String] = [], input: String? = nil, timeout: TimeInterval = 60, most: Int = 256_000_000, pipe: @escaping () -> Pipe? = Pipe.whole) async -> ShellResult {
        await withCheckedContinuation { c in let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; Child(p, pipe: pipe, most: most) { c.resume(returning: $0) }.start(input.map { Data($0.utf8) }, timeout: timeout) }
    }
    /// No more files can be opened. The program is not started, and what came back is never an empty success.
    @Test func withoutAPipeNothingIsStarted() async throws {
        let mark = "/tmp/ahc-" + UUID().uuidString.prefix(8)
        for good in 0..<3 {
            let left = Count(); left.add(good); let r = await child("/usr/bin/touch", [mark], input: "x", pipe: { left.add(-1); return left.value >= 0 ? Pipe.whole() : nil })
            #expect(r.status == 127 && !r.timedOut && r.err.hasPrefix("Too many files are open here")); #expect(!FileManager.default.fileExists(atPath: mark))
        }
        #expect(Pipe.whole() != nil)
    }
    /// It used to be read faster than it was kept, and its own time limit waited behind all of it.
    @Test func aProgramThatNeverStopsWritingIsStopped() async {
        let t = ContinuousClock.now, r = await child("/usr/bin/yes", most: 2_000_000); #expect(r.status != 0 && !r.timedOut && r.out.isEmpty && r.err.contains("more than 2 MB")); #expect(ContinuousClock.now - t < .seconds(40))
    }
    @Test func onlySoManyAtOnceInTurnAndNoneIsForgotten() async {
        let turns = Turns(3), now = Count()
        await withTaskGroup(of: Void.self) { g in for _ in 0..<200 { g.addTask { await turns.enter(); now.add(1); await Task.yield(); now.add(-1); turns.leave() } } }
        #expect(now.most <= 3 && now.value == 0)
        let r = await withTaskGroup(of: Bool.self) { g in for i in 0..<60 { g.addTask { await self.sh("echo \(i)").out == "\(i)\n" } }; return await g.reduce(true) { $0 && $1 } }; #expect(r)
    }
    final class Count: @unchecked Sendable { private let l = NSLock(); private(set) var value = 0, most = 0; func add(_ n: Int) { l.lock(); value += n; most = max(most, value); l.unlock() } }
    @Test func theTimeLimitHoldsWhenSomethingIsStillWriting() async {
        let t = Date(), a = await sh("(sleep 5; echo late) & echo ready; exit 0", timeout: 0.4); #expect(a.timedOut && !a.ok && a.out == "ready\n" && a.status == 0 && Date().timeIntervalSince(t) < 1.5)
        let b = await sh("(sleep 0.3; echo late) & echo ready"); #expect(b.ok && b.out == "ready\nlate\n")
    }
    @Test func aCheckThatSaysTooMuchIsEndedAtOnceAndKeepsWhatItSaid() async {
        func says(_ n: Int, _ then: String = "") -> Abandon.Result { Abandon.run("/bin/sh", ["-c", "/usr/bin/head -c \(n) /dev/zero | /usr/bin/tr '\\0' a; \(then)"], limit: 20, group: true) }
        let most = says(4_000_000); #expect(most.status == 0 && !most.timedOut && most.out.utf8.count == 4_000_000)
        let t = Date(), over = says(4_000_001, "sleep 15"); #expect(over.status == nil && !over.timedOut && over.out.utf8.count == 4_000_000 && Date().timeIntervalSince(t) < 10)
        let quiet = Abandon.run("/bin/sleep", ["5"], limit: 0.2); #expect(quiet.timedOut && quiet.status == nil)
        var looked = 0; let early = Abandon.run("/bin/sh", ["-c", "echo ready; sleep 5"], limit: 4, group: true) { looked += 1; return $0.contains("ready") }; #expect(!early.timedOut && early.out == "ready\n" && looked <= 3)
    }
}
