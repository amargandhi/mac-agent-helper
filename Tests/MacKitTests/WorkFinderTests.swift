import Foundation
import HelperCore
import Testing
@testable import MacKit

struct WorkFinderTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func p(_ id: Int32, _ parent: Int32, _ name: String, _ age: Double = 60, uid: UInt32 = 501) -> Proc {
        Proc(pid: id, parent: parent, uid: uid, name: name, started: now - age)
    }
    private func look(_ list: [Proc], agents: [Int32: String] = [:]) -> [AwakeWork] {
        var finder = WorkFinder()
        return finder.look(ProcessTable(list), agents: Set(agents.keys), tools: agents, use: { _ in nil }, at: now, awake: 100, me: 501)
    }
    @Test(arguments: ["zsh", "-bash", "sh", "fish", "-dash", "ksh", "tcsh"])
    func directShellWithACommand(_ shell: String) {
        let list = [p(2, 1, "codex", 90), p(3, 2, shell), p(4, 3, "-sh"), p(5, 4, "ssh", 1)]
        let work = look(list, agents: [2: "codex"])
        #expect(work == [AwakeWork(kind: .command, tool: "codex", name: "ssh", since: now - 60)])
    }
    @Test func serversEmptyShellsAndOtherAgentsDoNotCount() {
        let list = [p(2, 1, "codex", 100), p(3, 2, "sh", 71), p(4, 3, "server"), p(5, 2, "zsh"), p(6, 5, "bash"),
                    p(7, 6, "claude"), p(8, 7, "server"), p(9, 2, "helper"), p(10, 9, "sh"), p(11, 10, "worker")]
        #expect(look(list, agents: [2: "codex", 7: "claude"]).isEmpty)
    }
    @Test func remoteStartsBelowLoginAndStopsAtTheFirstProgram() {
        let list = [p(2, 1, "sshd", uid: 0), p(3, 2, "sshd-session"), p(4, 3, "login"), p(5, 4, "-zsh"),
                    p(6, 5, "make", 20), p(7, 6, "swift-build", 20), p(8, 5, "measure", 21), p(9, 8, "child", 20)]
        #expect(look(list.reversed()) == [AwakeWork(kind: .remote, name: "make", since: now - 20), AwakeWork(kind: .remote, name: "measure", since: now - 21)])
    }
    @Test func whatArrivesOverTheNetworkCountsAfterFiveSeconds() {
        #expect(look([p(2, 1, "sshd-session"), p(3, 2, "sh", 6), p(4, 3, "python3", 5)]) == [AwakeWork(kind: .remote, name: "python3", since: now - 5)])
    }
    @Test func shortCommandsBetweenTwoLooksAreSeenByWhatTheyUsed() {
        var f = WorkFinder(); let list = [p(2, 1, "sshd-session", 900)]
        func step(ended: Double, at t: Double) -> [AwakeWork] {
            f.look(ProcessTable(list), agents: [], tools: [:], use: { _ in ProcUse(cpu: 1, ended: ended, memory: 0, disk: 0) }, at: now + t, awake: t, me: 501)
        }
        #expect(step(ended: 500, at: 0).isEmpty)               // the first look has nothing to compare with
        #expect(step(ended: 500.4, at: 15).isEmpty)           // another Mac asking how this one is
        let seen = step(ended: 503, at: 30); #expect(seen.map(\.kind) == [.remote] && seen.first?.busy == true && seen.first?.name == nil)
        #expect(step(ended: 503, at: 45).isEmpty)
    }
    @Test func remoteLeavesOutAgentsTheirChildrenOurCommandsAndShortJobs() {
        let list = [p(2, 1, "sshd-session"), p(3, 2, "codex"), p(4, 3, "child"), p(5, 2, "-sh"),
                    p(6, 5, "agent-helperd"), p(7, 5, "agentbar"), p(8, 5, "MacAgentHelper"), p(9, 2, "short", 4), p(10, 2, "rsync", 19)]
        #expect(look(list, agents: [3: "codex"]).isEmpty)
    }
    @Test(arguments: ["swift-build", "swift-package", "swift-test", "xcodebuild", "xctest", "swiftpm-testing-", "cargo", "make", "gmake", "ninja", "cmake", "ffmpeg", "HandBrakeCLI"])
    func outerBuildOfThisUserOnly(_ name: String) {
        let list = [p(2, 1, name, 20), p(3, 2, "make", 20), p(4, 1, name, 19), p(5, 1, name, uid: 502), p(6, 1, "swift")]
        #expect(look(list) == [AwakeWork(kind: .build, name: name, since: now - 20)])
    }
    @Test func aBuildInAnAgentCommandIsOnlyACommand() {
        let list = [p(2, 1, "claude", 100), p(3, 2, "zsh"), p(4, 3, "make"), p(5, 4, "ninja")]
        #expect(look(list, agents: [2: "claude"]).map(\.kind) == [.command])
    }
    @Test func onlyCandidateTreesAreMeasuredAndDetachedShellsNeedWork() {
        var finder = WorkFinder(), asked: Set<Int32> = []
        let t = ProcessTable([p(2, 1, "sh"), p(3, 2, "worker"), p(4, 1, "sh", uid: 502), p(5, 4, "worker"), p(6, 1, "sh", 5),
                              p(7, 6, "worker", 5), p(8, 1, "fish"), p(9, 8, "sh"), p(10, 42, "sh"), p(11, 10, "worker")])
        func step(_ time: Double, _ cpu: Double) -> [AwakeWork] {
            finder.look(t, agents: [], tools: [:], use: { id in
                asked.insert(id); return ProcUse(cpu: id == 3 ? cpu : 0, ended: 0, memory: 0, disk: 0)
            }, at: now + time, awake: time, me: 501)
        }
        #expect(step(0, 200).isEmpty); #expect(asked == [2, 3])
        #expect(step(10, 202) == [AwakeWork(kind: .command, name: "worker", since: now - 60, busy: true)])
        #expect(step(20, 203.99).isEmpty)
    }
    @Test func endedChildrenCountOnceAndOnlyAwakeSecondsCount() {
        var finder = WorkFinder()
        let build = p(2, 1, "swift-test"), child = p(3, 2, "compiler")
        func step(_ all: [Proc], _ time: Double, _ cpu: Double, _ ended: Double, _ child: Double = 0) -> Bool? {
            finder.look(ProcessTable(all), agents: [], tools: [:], use: { id in
                ProcUse(cpu: id == 2 ? cpu : child, ended: id == 2 ? ended : 0, memory: 0, disk: 0)
            }, at: now + time * 100, awake: time, me: 501).first?.busy
        }
        #expect(step([build, child], 0, 4, 50, 30) == false)
        #expect(step([build, child], 10, 5, 50, 31) == true)
        #expect(step([build], 20, 5, 81) == false)
        #expect(step([build], 30, 5, 83) == true)
        #expect(step([p(2, 1, "swift-test", 35)], 40, 200, 300) == false)
        #expect(step([], 50, 0, 0) == nil)
        #expect(step([build], 60, 500, 500) == false)
    }
    @Test func aShortScanStillLooksForBuilds() async {
        var scanner = AgentScanner()
        for _ in 0..<4 { _ = await scanner.scan(claudeHomes: [], read: { [] }) }
        let list = [Proc(pid: 999_999, parent: 1, uid: getuid(), name: "make", started: Date() - 60)]
        let old = scanner.extra?.at, scan = await scanner.scan(claudeHomes: [], read: { list })
        #expect(scan?.work.first?.kind == .build); #expect(scanner.extra?.at == old)
    }
}
