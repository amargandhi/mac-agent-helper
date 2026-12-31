import Foundation
import Testing
import HelperCore
@testable import MacKit

/// A build under an agent ends programs all the time, also between the list and the questions about it. That is an answer, not a gap.
struct EndedProgramsTests {
    private let born = Date(timeIntervalSinceNow: -5000), me = getuid(), agent: Int32 = 900_001
    private func p(_ pid: Int32, _ parent: Int32, _ name: String = "tool", uid: UInt32? = nil) -> Proc { Proc(pid: pid, parent: parent, uid: uid ?? me, name: name, started: born) }
    private func use(_ cpu: Double, _ ended: Double = 0) -> ProcUse { .init(cpu: cpu, ended: ended, memory: 10, disk: 0) }

    /// One whole look at a made-up agent and what it started. Nothing of this Mac is in the list.
    private func look(_ below: [Proc], paths: [Int32: String] = [:], silent: Set<Int32> = [], gone: Set<Int32> = [], unread: Set<Int32> = []) async -> AgentScan? {
        let list = [p(agent, 1, "grok")] + below, all = paths.merging([agent: "/made-up/grok"]) { a, _ in a }
        var s = AgentScanner(); s.home = "/made-up"
        _ = s.notePrograms(list.filter { all[$0.pid] != nil }, Date(), path: { all[$0] })
        return await s.scan(claudeHomes: [], read: { list }, command: { pid, _ in silent.contains(pid) ? nil : .some(.session) },
                            ended: { gone.contains($0.pid) }, counters: { gone.contains($0) ? .ended : unread.contains($0) ? .unread : .read(self.use(1)) })
    }

    /// A child that keeps its counters closed, such as top or sudo, or another user's, hides only its own part: the list stays whole. 30 December 2026.
    /// The agent itself closed still leaves it unknown.
    @Test func aProgramThatEndedOrRefusesLeavesTheListWhole() async throws {
        for child in [p(900_002, agent), p(900_002, agent, uid: me + 1)] {
            let ended = try #require(await look([child], gone: [child.pid])), refused = try #require(await look([child], unread: [child.pid]))
            #expect(ended.complete && ended.runs.map(\.pid) == [agent] && ended.runs.first?.load?.processes == 1)
            #expect(refused.complete && refused.runs.map(\.pid) == [agent] && refused.runs.first?.load?.processes == 2)
            // Found in review: the closed one is said, so its figures read as partial and it is never called quiet.
            #expect(refused.runs.first?.load?.unread == 1 && ended.runs.first?.load?.unread == nil)
        }
        #expect(await look([p(900_002, agent)], unread: [agent])?.complete != true)
    }
    /// Node starts Claude, so each one is asked how it was started. Most are a build's own and end at once.
    @Test func aShortNodeThatEndedBeforeItCouldBeAskedRulesItselfOut() async {
        let node = p(900_002, agent, "node"), path = [node.pid: "/made-up/node"]
        #expect(await look([node], gone: [node.pid])?.complete == true, "its path was asked too late")
        #expect(await look([node])?.complete == false, "its path cannot be read and it still runs")
        #expect(await look([node], paths: path, silent: [node.pid], gone: [node.pid])?.complete == true, "its words were asked too late")
        #expect(await look([node], paths: path, silent: [node.pid])?.complete == false)
        #expect(await look([node, p(900_003, agent, "node")], paths: path, silent: [node.pid], gone: [node.pid])?.complete == false, "one that ended does not speak for another")
    }
    @Test func anAgentThatEndedMeanwhileIsNotListed() async throws {
        let s = try #require(await look([p(900_002, agent)], gone: [agent])); #expect(s.complete && s.runs.isEmpty)
    }

    @Test func whatAnEndedProgramUsedIsCountedOnceAndItsOwnChildrenStayWithTheAgent() throws {
        let root = p(101, 1), child = p(102, 101), grandchild = p(103, 102), start = Date(timeIntervalSince1970: 1_800_000_000); var m = AgentMeter()
        func tree(_ t: Double, _ list: [Proc], _ use: [Int32: ProcUse], ended: Set<Int32> = []) -> AgentMeter.Tree? {
            var l = AgentMeter.Look(at: start.addingTimeInterval(t), awake: t, table: ProcessTable(list), use: use, gpu: nil); l.ended = ended
            return m.measure(l, roots: [root.key: "codex"], name: \.name)?.trees[101]
        }
        _ = tree(10, [root, child], [101: use(1), 102: use(100)])
        // It used one second more, then ended: all 101 are with its parent now.
        let first = try #require(tree(20, [root, child, grandchild], [101: use(1, 101), 103: use(0)], ended: [102]))
        #expect(!first.known, "a grandchild that is old and was never seen has no past"); #expect(first.cpu == 10 && first.processes == 2)
        // The grandchild belongs to macOS now, and still to the agent. Nothing is taken off twice.
        let orphan = p(103, 1), next = try #require(tree(30, [root, orphan], [101: use(1, 103), 103: use(5)]))
        #expect(next.known && next.cpu == 70 && next.processes == 2)
    }
    @Test func whatAnAgentThatEndedMeanwhileLeavesIsNotTheOuterAgentsOwn() throws {
        let outer = p(101, 1), inner = p(102, 101), build = p(103, 102), start = Date(timeIntervalSince1970: 1_800_000_000), all = [outer, inner, build]; var m = AgentMeter()
        func look(_ t: Double, _ list: [Proc], ended: Set<Int32> = []) -> AgentMeter.Result? {
            var l = AgentMeter.Look(at: start.addingTimeInterval(t), awake: t, table: ProcessTable(list), use: Dictionary(uniqueKeysWithValues: list.filter { !ended.contains($0.pid) }.map { ($0.pid, use(1)) }), gpu: nil); l.ended = ended
            return m.measure(l, roots: Dictionary(uniqueKeysWithValues: list.filter { $0.pid < 103 }.map { ($0.key, "t\($0.pid)") }), name: \.name)
        }
        _ = look(10, all); let during = try #require(look(20, all, ended: [102])), after = try #require(look(30, [outer, p(103, 1)]))
        #expect(during.trees[101]?.processes == 1 && during.trees[101]?.known == true)
        #expect(after.trees[101]?.processes == 1 && after.leftBehind.map(\.proc.pid) == [103] && after.leftBehind.first?.tool == "t102")
    }
    /// The counters are read after the list, on a busy Mac a second or more. What began in between is not in the first list and is not old either.
    @Test func aProgramThatBeganDuringASlowLookStartedFromNothing() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000), root = p(101, 1); var child = p(102, 101)
        func known(began: Double, listed: Double?) -> Bool? {
            child.started = start.addingTimeInterval(began); var m = AgentMeter(), a = AgentMeter.Look(at: start.addingTimeInterval(13), awake: 13, table: ProcessTable([root]), use: [101: use(1)], gpu: nil); a.listed = listed.map(start.addingTimeInterval)
            _ = m.measure(a, roots: [root.key: "codex"], name: \.name)
            return m.measure(.init(at: start.addingTimeInterval(28), awake: 28, table: ProcessTable([root, child]), use: [101: use(1), 102: use(1)], gpu: nil), roots: [root.key: "codex"], name: \.name)?.trees[101]?.known
        }
        #expect(known(began: 10.5, listed: 10) == true); #expect(known(began: 10.5, listed: nil) == false)
        #expect(known(began: 9, listed: 10) == false, "it should have been in the list, so its past is not known")
    }
    @Test func aFileThatClosedMeanwhileIsAskedAboutAgain() {
        var walks = 0; func walk(_ states: [ProcInfo.OpenFiles.State]) -> ProcInfo.OpenFiles { walks = 0; return ProcInfo.settled { walks += 1; return .init(paths: ["\(walks)"], state: states[min(walks, states.count) - 1]) } }
        #expect(walk([.complete]).complete && walks == 1); let second = walk([.changed, .complete]); #expect(second.complete && second.paths == ["2"] && walks == 2)
        #expect(walk([.changed]).state == .changed && walks == 3, "it gives up"); #expect(walk([.incomplete]).state == .incomplete && walks == 1, "a refusal is not asked again")
    }
    /// The real answers of macOS, about this test and a program of its own.
    @Test func macOSTellsAnEndedProgramFromOneItWillNotSpeakOf() throws {
        let child = Process(); child.executableURL = URL(filePath: "/bin/cat"); child.standardInput = Pipe(); child.standardOutput = Pipe(); try child.run(); let pid = child.processIdentifier
        let key = ProcKey(pid: pid, started: try #require(ProcInfo.started(pid)))
        #expect(!ProcInfo.hasEnded(key) && ProcInfo.hasEnded(.init(pid: pid, started: .distantPast)), "the same number again is another program")
        if case .read = ProcInfo.counters(pid) {} else { Issue.record("a running program was not read") }
        child.terminate(); child.waitUntilExit()
        #expect(ProcInfo.hasEnded(key)); if case .ended = ProcInfo.counters(pid) {} else { Issue.record("it has ended") }
        guard getuid() != 0 else { return }       // launchd refuses to answer anybody but root
        #expect(!ProcInfo.hasEnded(.init(pid: 1, started: .distantPast))); if case .unread = ProcInfo.counters(1) {} else { Issue.record("a refusal is not an end") }
    }
}
