#if !DEBUG
import Darwin
import Foundation
import HelperCore
import Synchronization
import Testing
@testable import MacKit

/// What the looks of a day cost when git really makes them: JOBDAY=FOLDER with the list that JobDayTests left there. JOBFILES sets how many files a checkout has.
@Suite(.serialized) struct JobGitCostTests {
    private func used(_ who: Int32) -> Double { var r = rusage(); getrusage(who, &r); return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6 }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["JOBDAY"] != nil)) func theLooksOfADay() async throws {
        let base = ProcessInfo.processInfo.environment["JOBDAY"]!, files = ProcessInfo.processInfo.environment["JOBFILES"].flatMap(Int.init) ?? 1000
        let looks = try String(contentsOfFile: base + "/looks", encoding: .utf8).split(separator: "\n").map { $0.split(separator: " ").compactMap { Int($0) } }
        let p = try GitLookTests.Place(); defer { p.done() }
        let tops = Set(looks.map { $0[0] }).sorted(); var at: [Int: String] = [:], heads: [Int: String] = [:]
        for i in tops {
            let f = try p.repo("p\(i)"); at[i] = f
            try p.sh("cd \(f) && for d in {1..\(max(1, files / 50))}; do mkdir -p s$d && for n in {1..50}; do echo \"let a = $n\" > s$d/f$n.swift; done; done && git add -A && git commit -qm files")
        }
        let engine = MacEngine(HelperContext(config: try ConfigStore(url: URL(fileURLWithPath: p.home + "/config.json")), db: try Database(path: ":memory:"))), programs = Mutex(0), launch = p.look.launch
        var counted = p.look; counted.launch = { a, b, c, d in programs.withLock { $0 += 1 }; return launch(a, b, c, d) }
        // First every look once with a count of the programs, then again through the helper's own way with the processor's clock.
        for pass in 0..<2 {
            var own = 0.0, git = 0.0, compared = 0, unread = 0
            for (n, l) in looks.enumerated() {
                let f = at[l[0]]!
                if l[1] == 1 {
                    // Two of three chats left a commit, and one of three a file that is not committed.
                    if n % 3 != 0 { try p.sh("cd \(f) && echo \"let b = \(n + pass * 100_000)\" >> s1/f1.swift && git commit -qam step") } else { try p.sh("cd \(f) && echo \(n + pass * 100_000) > s1/f2.swift") }
                    compared += 1
                } else { try p.sh("cd \(f) && git checkout -q -- .") }
                let a = used(RUSAGE_SELF), b = used(RUSAGE_CHILDREN), since = l[1] == 1 ? heads[l[0]] : nil
                let look = pass == 0 ? counted.look(checkout: f, since: since) : await engine.look(checkout: f, since: since)
                own += used(RUSAGE_SELF) - a; git += used(RUSAGE_CHILDREN) - b
                if look?.uncommitted == nil || l[1] == 1 && look?.files == nil { unread += 1 }; if l[1] == 0 { heads[l[0]] = look?.head }
            }
            var r = rusage(); getrusage(RUSAGE_CHILDREN, &r)
            print("GIT pass=\(pass) files=\(files) looks=\(looks.count) compared=\(compared) unread=\(unread) programs=\(programs.withLock { $0 }) git_cpu_s=\(String(format: "%.2f", git)) own_cpu_s=\(String(format: "%.2f", own)) biggest_child_MB=\(String(format: "%.1f", Double(r.ru_maxrss) / 1e6))")
            #expect(unread == 0)
        }
    }
}
#endif
