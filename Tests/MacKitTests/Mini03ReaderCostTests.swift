import Foundation
import HelperCore
import Testing
@testable import MacKit

struct Mini03ReaderCostTests {
    @Test func onlyTheGitFallbackAsksForTheSelectedDeveloperFolder() throws {
        let fm = FileManager.default, home = URL(filePath: "/private/tmp", directoryHint: .isDirectory).appending(path: "mini03-\(UUID().uuidString)")
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: home) }
        // Four magic bytes are enough for discovery. No program runs.
        let binary = Data([0xcf, 0xfa, 0xed, 0xfe])
        func put(_ path: String, _ bytes: Data) throws {
            let url = home.appending(path: path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        try put("first/git", Data("#!".utf8))
        try put("second/git", binary)
        try put("dev/usr/bin/git", binary)
        var probes = 0
        func developer() -> String? { probes += 1; return home.path + "/dev" }
        let bins = [home.path + "/first", home.path + "/second"]
        for _ in 0..<100 {
            let hit = GitLook.find(bins, developer: developer(), home: home.path)
            #expect(hit.path == bins[1] + "/git" && hit.state == .ready)
        }
        #expect(probes == 0)
        // Replacement by a script must be detected on the very next lookup.
        try put("second/git", Data("#!".utf8))
        let fallback = GitLook.find(bins, developer: developer(), home: home.path)
        #expect(probes == 1 && fallback.path == home.path + "/dev/usr/bin/git" && fallback.state == .ready)
        #expect(GitLook.find(bins, developer: nil, home: home.path).state == .script)
        #expect(GitLook.find([], developer: nil, home: home.path).state == .absent)
    }

    @Test func onlyMeasuredProcessesNeedFamiliesAndParentsCanBeAnotherUsers() throws {
        func proc(_ pid: Int32, _ parent: Int32, _ name: String, user: UInt32 = 501, at: Date = .distantPast) -> Proc {
            Proc(pid: pid, parent: parent, uid: user, name: name, started: at)
        }
        let child = proc(51, 50, "Compiler"), simulator = proc(62, 61, "App"), reused = proc(51, 1, "Replacement", at: .distantFuture)
        let list = [child, proc(50, 1, "Editor", user: 0), proc(60, 1, "launchd_sim", user: 0),
                    proc(61, 60, "Unavailable"), simulator, reused, proc(90, 1, "Other", user: 502)]
        var asked = [Int32]()
        let uses = StatsReader.programUses(list, user: 501) { pid in
            asked.append(pid)
            return pid == 61 ? nil : ProcUse(cpu: 1, ended: 0, memory: 0, disk: 0)
        }
        #expect(asked.sorted() == [51, 61, 62])
        #expect(uses.count == 2 && uses[reused.key] == nil)
        #expect(uses[child.key] == .init(cpu: 1, name: "Compiler", family: "Editor", head: 50))
        #expect(uses[simulator.key] == .init(cpu: 1, name: "App", family: "Simulator", head: 0))
    }

    @Test func siblingsShareOneParentWalkWithinEachSample() {
        var reads = 0
        func parent(_ pid: Int32) -> Crowd.Member? {
            reads += 1
            return .init(pid: pid, parent: pid - 1, name: "ancestor")
        }
        var heads = Crowd.Heads()
        for pid: Int32 in 100..<200 {
            let top = heads.top(.init(pid: pid, parent: 21, name: "child"), parent: parent)
            #expect(top.head == 2)
        }
        #expect(reads == 20) // The first child resolves all 20 ancestors.
        var fresh = Crowd.Heads()
        let new = fresh.top(.init(pid: 100, parent: 21, name: "child")) { _ in .init(pid: 21, parent: 1, name: "new") }
        #expect(new.head == 21 && new.name == "new")
    }

    @Test func wideFamilyKeepsTotalsAndNamesOnlyTheWinningPart() {
        typealias Use = StatsReader.Counters.Use
        var old = [ProcKey: Use](), now = old
        for i in 0..<512 {
            let key = ProcKey(pid: Int32(100 + i), started: .distantPast)
            let name = i < 2 ? "compiler" : "helper\(i)"
            old[key] = Use(cpu: 0, name: name, family: "Build", head: 10)
            now[key] = Use(cpu: Double(i == 0 ? 3 : i == 1 ? 2 : 1) / 128, name: name, family: "Build", head: 10)
        }
        var named: [Int32] = []
        let result = StatsReader.programs(old, now, over: 2) { pid in
            named.append(pid)
            return pid == 100 ? "Compiler" : nil
        }
        #expect(result.sum == 515.0 * 100 / 256)
        #expect(result.top == [.init(name: "Build", mostly: "Compiler", cpu: 201)])
        #expect(named == [10, 100])
    }

    @Test func aBatteryTemperatureNeedsNoSeparatePowerSourceQuery() {
        var probes = 0
        func battery(_ present: Bool?) -> Bool? { probes += 1; return present }
        var seen = LiveStats(at: .distantPast)
        StatsReader.sensors(&seen, .init(battery: 31), at: 1, hasBattery: battery(true))
        #expect(probes == 0 && seen.celsius(.battery) == 31 && !seen.isUnread(.battery))
        for present: Bool? in [false, true, nil] {
            var missing = LiveStats(at: .distantPast)
            StatsReader.sensors(&missing, .init(), at: 2, hasBattery: battery(present))
            #expect(missing.isUnread(.battery) == (present != false))
        }
        #expect(probes == 3)
    }
}
