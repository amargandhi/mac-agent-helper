import Foundation
import HelperCore
import Testing
@testable import MacKit

/// This Mac's own git, gh and repositories, only when asked for: AGENTHELPER_GITHUB_REAL=1. It prints counts and times, and never a name.
@Suite struct GitHubRealTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["AGENTHELPER_GITHUB_REAL"] == "1")) func countsOnly() async throws {
        let r = GitHubReader(), fm = FileManager.default, top = NSHomeDirectory() + "/Developer"; var folders: [String] = []
        for a in (try? fm.contentsOfDirectory(atPath: top)) ?? [] where !a.hasPrefix(".") { let f = top + "/" + a; folders.append(f); for b in ((try? fm.contentsOfDirectory(atPath: f)) ?? []).prefix(200) where !b.hasPrefix(".") && fm.fileExists(atPath: f + "/" + b + "/.git") { folders.append(f + "/" + b) } }
        func timed<T>(_ f: () async -> T) async -> (T, Double) { let t = Date(); let x = await f(); return (x, Date().timeIntervalSince(t)) }
        func by<T: Hashable>(_ l: [T]) -> String { Dictionary(grouping: l, by: { $0 }).map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", ") }
        let (l, t1) = await timed { await r.logins() }; print("REAL gh \(l.gh.rawValue), logins \(l.logins.count): \(by(l.logins.map(\.state.rawValue))); may write code: \(by(l.logins.map { "\($0.mayPush.map(String.init) ?? "not told")" })); \(String(format: "%.2f", t1)) s")
        let (c, t2) = await timed { await r.copies(in: folders, known: Set(l.logins.map(\.host))) }; print("REAL git \(c.git.rawValue), folders \(folders.count), copies \(c.found.count), left out \(c.notLooked); way: \(by(c.found.map(\.way.rawValue))); not fully read \(c.found.filter { $0.copy.uncommitted == nil || $0.copy.unpushed == nil }.count); open work \(c.found.filter { ($0.copy.uncommitted ?? 0) + ($0.copy.unpushed ?? 0) > 0 }.count); \(String(format: "%.2f", t2)) s")
        let w = Array(c.whole.values); print("REAL repositories \(w.count), commits not pushed, each once: \(w.compactMap(\.unpushed).sorted(by: >).prefix(6).map(String.init).joined(separator: " ")); on no open branch \(w.compactMap(\.elsewhere).reduce(0, +)); not read \(w.filter { $0.unpushed == nil }.count); more copies \(w.map(\.more).sorted(by: >).prefix(6).map(String.init).joined(separator: " ")); without an address \(c.noAddress)")
        var m = GitHubMac(id: "m", title: "M"); m.git = c.git; m.gh = l.gh; m.logins = l.logins; m.why = l.why
        for a in l.logins where a.active && a.state == .works {
            let names = Array(Set(c.found.filter { $0.host == a.host }.map(\.name))).sorted(), (x, t3) = await timed { await r.access(host: a.host, names: names) }
            for n in names { var g = GitHubRepo(host: a.host, name: n); g.way = c.found.first { $0.name == n }?.way; if let s = x.found?[n] { g.access = s.access; g.archived = s.archived; g.why = s.why }; m.repos.append(g) }
            print("REAL asked \(names.count), answered \(x.found?.count ?? 0), why \(x.why?.rawValue ?? "-"): \(by((x.found ?? [:]).values.map(\.access.rawValue))); \(String(format: "%.2f", t3)) s")
        }
        for i in m.repos.indices { m.repos[i].judge(m) }; print("REAL push: \(by(m.repos.map { $0.push.rawValue + ($0.pushWhy.map { " " + $0.rawValue } ?? "") }))")
    }
}
