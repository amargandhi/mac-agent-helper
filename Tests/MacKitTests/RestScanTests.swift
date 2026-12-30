import Foundation
import Testing
import HelperCore
@testable import MacKit

/// What a look at the agents costs while nothing happens.
struct RestScanTests {
    /// Antigravity's server keeps every conversation it ever had open. Only the few of the last half hour can be shown.
    @Test func aServersOldChatsAreNotMadeIntoChats() {
        let now = Date(), all = Set((0..<500).map { "/x/conversations/\($0).db" }), ages = ["/x/conversations/7.db": 5.0, "/x/conversations/3.db": 600, "/x/conversations/9.db": 600]
        func wrote(_ p: String) -> Date? { p.hasSuffix("/11.db") ? nil : now.addingTimeInterval(-(ages[p] ?? 86_400)) }
        let few = AgentScanner.databaseChats(all, of: .server, now: now, wrote: wrote), whole = AgentScanner.databaseChats(all, of: .session, now: now, wrote: wrote)
        #expect(few.count == 3 && whole.count == 500, "\(few.count) of \(whole.count)")
        #expect(few.map(\.head.id) == ["7", "3", "9"], "the last written first, and by name when that is the same")
        for tree in [0.0, 50] { #expect(AgentScanner.serverRuns(few, tree: tree, now: now) == AgentScanner.serverRuns(whole, tree: tree, now: now)) }
        #expect(AgentScanner.serverRuns(AgentScanner.databaseChats(all, of: .server, now: now, wrote: { _ in nil }), tree: 50, now: now).isEmpty)
    }
    /// Every beat of a quiet Mac read the paths of all its programs again. Now each comes round once in ten minutes, and one that has just started is read again after forty seconds.
    @Test func thePathsOfOldProgramsComeRoundSlowly() {
        let me = getuid(), start = Date(timeIntervalSince1970: 1_800_000_000), old = (1...500).map { Proc(pid: Int32($0), parent: 1, uid: me, name: "p\($0)", started: start.addingTimeInterval(-90_000)) }
        var s = AgentScanner(), read = 0, others = 0; func path(_ p: Int32) -> String? { if p < 1000 { read += 1; return "/x/p\(p)" }; others += 1; return others == 1 ? "/x/shim" : "/x/codex" }
        _ = s.notePrograms(old, start, path: path); #expect(read == 500); read = 0; var most = 0
        for i in 1...10 { let before = read; _ = s.notePrograms(old, start.addingTimeInterval(57 * Double(i)), path: path); most = max(most, read - before) }
        #expect(read <= 500 && most < 100, "\(read) paths in ten looks, \(most) in one"); _ = s.notePrograms(old, start.addingTimeInterval(627), path: path); #expect(read >= 500, "none is forgotten")
        // A wrapper that turned into an agent of the same name.
        let at = start.addingTimeInterval(700), shim = Proc(pid: 4000, parent: 1, uid: me, name: "codex", started: at)
        #expect(s.notePrograms(old + [shim], at, path: path).isEmpty); #expect(s.notePrograms(old + [shim], at.addingTimeInterval(41), path: path) == [shim.key])
        // An old program that has just turned into another is as good as new.
        func turned(_ n: String) -> [Proc] { [Proc(pid: 4001, parent: 1, uid: me, name: n, started: start)] }
        var u = AgentScanner(); _ = u.notePrograms(turned("zsh"), at, path: { _ in "/bin/zsh" }); _ = u.notePrograms(turned("codex"), at.addingTimeInterval(1), path: { _ in "/x/shim" })
        #expect(u.notePrograms(turned("codex"), at.addingTimeInterval(42), path: { _ in "/x/codex" }).count == 1)
        // What has ended is not kept, and a clock that was set back does not leave a path unread for hours.
        #expect(s.notePrograms([shim], at.addingTimeInterval(57), path: path) == [shim.key]); read = 0; _ = s.notePrograms(old, at.addingTimeInterval(58), path: path); #expect(read == 500)
        read = 0; _ = s.notePrograms(old, at.addingTimeInterval(-90_000), path: path); #expect(read == 500)
    }
    /// After a sleep, or when the clock was set, all of them are due in one look. From then on they come round one after the other again.
    @Test(arguments: [3600.0, -90_000]) func thePathsAreSpreadOutAgainAfterASleep(gap: Double) {
        let me = getuid(), start = Date(timeIntervalSince1970: 1_800_000_000), old = (1...500).map { Proc(pid: Int32($0), parent: 1, uid: me, name: "p\($0)", started: start.addingTimeInterval(-900_000)) }
        var s = AgentScanner(), read = 0
        func look(_ at: Double) -> Int { read = 0; _ = s.notePrograms(old, start.addingTimeInterval(at), path: { read += 1; return "/x/p\($0)" }); return read }
        #expect(look(0) == 500); #expect(look(gap) == 500); let each = (1...22).map { look(gap + 57 * Double($0)) }
        #expect(each.max() ?? 500 < 100 && each.reduce(0, +) >= 1000, "\(each)")
    }
    /// The app at the top can end while the shell between it and the agent lives on. The agent's own parent is the same then.
    @Test func theAppIsLookedUpAgainWhenAnythingAboveTheAgentHasGone() async {
        let me = getuid(), began = Date(timeIntervalSinceNow: -5000); func p(_ pid: Int32, _ parent: Int32, _ name: String) -> Proc { Proc(pid: pid, parent: parent, uid: me, name: name, started: began) }
        let app = p(900_001, 1, "T3 Code"), shell = p(900_002, 900_001, "zsh"), agent = p(900_003, 900_002, "codex"), alone = p(900_002, 1, "zsh")
        var s = AgentScanner(); _ = s.notePrograms([app, shell, agent], Date(), path: { [900_001: "/Applications/T3 Code.app/Contents/MacOS/T3 Code", 900_002: "/made-up/zsh", 900_003: "/made-up/codex"][$0] })
        func host(_ list: [Proc]) async -> [String]? { await s.scan(claudeHomes: [], read: { list }, command: { _, _ in .some(.session) }, counters: { _ in .unread })?.runs.map(\.host) }
        #expect(await host([app, shell, agent]) == ["T3 Code"]); #expect(await host([alone, agent]) == ["unknown"])
    }
    /// The programs of one name are added up, with their graphics time, and only the biggest three are shown.
    @Test func programsOfOneNameAreAddedUp() throws {
        let began = Date(timeIntervalSince1970: 1), list = (1...40).map { Proc(pid: Int32($0), parent: 1, uid: 501, name: $0 <= 10 ? "browser" : $0 <= 13 ? "editor" : "small\($0)", started: began) }
        func look(_ at: Double) -> AgentMeter.Look {
            .init(at: Date(timeIntervalSince1970: 1000 + at), awake: 1000 + at, table: ProcessTable(list), use: Dictionary(uniqueKeysWithValues: list.map { p in
                (p.pid, ProcUse(cpu: at * (p.pid <= 10 ? 0.05 : 0), ended: 0, memory: p.pid <= 10 ? 100_000_000 : p.pid <= 13 ? 900_000_000 : 1_000_000, disk: 0)) }),
                  gpu: .init(used: [1: UInt64(at * 1e8), 2: UInt64(at * 1e8), 11: UInt64(at * 5e7)]))
        }
        var m = AgentMeter(); _ = m.measure(look(0), roots: [:], name: \.name); let second = m.measure(look(10), roots: [:], name: \.name), r = try #require(second)
        #expect(r.others.map(\.name) == ["browser", "editor"]); #expect(r.others.map(\.processes) == [10, 3]); #expect(r.others.map(\.cpuPercent) == [50, 0])
        #expect(r.others.map(\.memoryBytes) == [1_000_000_000, 2_700_000_000]); #expect(r.others.map(\.gpuPercent) == [20, 5])
    }
}
