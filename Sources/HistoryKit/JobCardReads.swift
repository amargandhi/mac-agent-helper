import Foundation
import HelperCore

extension HistoryEngine: JobCarding {
    public func jobCard(_ run: String, after: Int? = nil, limit: Int = JobCard.page, git: (any CheckoutLooking)? = nil) async throws -> JobCard? {
        try await prepare()
        let mac = await context.config.value.macID
        guard let read = try await context.db.reading({ d in
            try CardRead.read(run, mac, after, min(200, max(1, limit)), git != nil, d)
        }) else { return nil }
        var card = read.card
        card.words = try await runWords(run)
        if let git, !card.commits.isEmpty {
            let found = await read.files(git)
            for i in card.commits.indices {
                var c = card.commits[i]
                let matches = found.filter { $0.sha.hasPrefix(c.sha) || c.sha.hasPrefix($0.sha) }
                guard matches.count == 1, let m = matches.first else { continue }
                c.paths = m.paths; c.files = c.files ?? m.files; c.added = c.added ?? m.added; c.removed = c.removed ?? m.removed
                card.commits[i] = c
            }
        }
        return card
    }
}

/// Only this reading knows where to ask for file names. Neither the folder nor the names go back into the tables.
private struct CardRead: Sendable {
    var card: JobCard, path: String? = nil, cwd: String? = nil
    typealias Row = [String: Database.Value]
    static func read(_ run: String, _ mac: String, _ after: Int?, _ limit: Int, _ files: Bool, _ d: isolated Database) throws -> Self? {
        guard let r = try d.run("""
            SELECT n.id run,m.id mac,h.path FROM (SELECT 1)
            LEFT JOIN usage_name n ON n.text=?1 LEFT JOIN usage_name m ON m.text=?2 LEFT JOIN history_runs h ON h.id=?1
            WHERE h.id IS NOT NULL OR EXISTS (SELECT 1 FROM run_fact WHERE run=n.id AND mac=m.id)
            """, [.text(run), .text(mac)]).first else { return nil }
        var read = Self(card: JobCard(id: mac + "/" + run), path: r["path"]?.string)
        guard let id = r["run"]?.int, let me = r["mac"]?.int else { read.card.gaps = [.older]; return read }
        let a: [Database.Value] = [.int(id), .int(me)], mine = "run=? AND mac=? AND segment=0"
        var c = read.card
        for row in try d.run("SELECT * FROM job_commit WHERE \(mine) ORDER BY at,sha LIMIT 200", a) {
            guard let sha = row["sha"]?.string else { continue }
            c.commits.append(.init(sha: sha, at: date(row), files: number(row, "files"), added: number(row, "added"), removed: number(row, "removed")))
        }
        let page = try d.run("SELECT * FROM job_test WHERE \(mine) AND call<? ORDER BY call DESC LIMIT ?", a + [.int(Int64(after ?? .max)), .int(Int64(limit + 1))])
        for row in page.prefix(limit).reversed() {
            guard let call = number(row, "call") else { continue }
            let family = JobCard.Family(rawValue: number(row, "family") ?? -1) ?? .other, result = JobCard.Result(rawValue: number(row, "result") ?? -1) ?? .unknown
            c.tests.append(.init(id: call, at: date(row), family: family, result: result,
                                 ran: number(row, "ran"), passed: number(row, "passed"), failed: number(row, "failed"), skipped: number(row, "skipped")))
        }
        if page.count > limit { c.next = c.tests.first?.id }
        for row in try d.run("SELECT result,count(*) n FROM job_test WHERE \(mine) GROUP BY result", a) {
            guard let n = number(row, "n") else { continue }; c.testsInAll += n
            switch JobCard.Result(rawValue: number(row, "result") ?? -1) {
            case .passed: c.testsPassed = n
            case .failed: c.testsFailed = n
            default: break
            }
        }
        for row in try d.run("SELECT hash,kind,name,bytes,at FROM job_rule_use JOIN job_rules ON rule=id WHERE \(mine) ORDER BY at,id", a) {
            guard let mark = hex(row, "hash"), let bytes = number(row, "bytes"), let at = date(row) else { continue }
            c.rules.append(.init(mark: mark, kind: .init(rawValue: number(row, "kind") ?? -1) ?? .other, name: row["name"]?.string, bytes: bytes, at: at))
        }
        read.card = c
        var last = try d.run("SELECT max(last) t FROM run_fact WHERE run=? AND mac=?", a).first?["t"]?.double
        // A chat at work may wait up to a quarter of an hour to be joined. Until then its own requests say that it went on.
        if try !d.run("SELECT 1 x FROM run_dirty WHERE run=?", [a[0]]).isEmpty, let at = try d.run("SELECT max(at) t FROM usage_request WHERE run=? AND mac=?", a).first?["t"]?.double { last = max(last ?? at, at) }
        read.checkout(try d.run("SELECT * FROM job_start WHERE \(mine)", a).first, last: last)
        if files, !c.commits.isEmpty {
            // A sub-agent may have a joined run but no entry in the chat index.
            if read.path == nil {
                read.path = try d.run("""
                    SELECT path FROM usage_file WHERE instr(CAST(mark AS TEXT),?1)>0 AND iif(json_valid(CAST(mark AS TEXT)),
                    coalesce(json_extract(CAST(mark AS TEXT),'$.state.run'),json_extract(CAST(mark AS TEXT),'$.state.tally.run')),NULL)=?1 ORDER BY modified DESC LIMIT 1
                    """, [.text(run)]).first?["path"]?.string
            }
            if let path = read.path {
                read.cwd = try d.run("SELECT iif(json_valid(CAST(mark AS TEXT)),json_extract(CAST(mark AS TEXT),'$.state.cwd'),NULL) cwd FROM usage_file WHERE path=?", [.text(path)]).first?["cwd"]?.string
            }
        }
        return read
    }
    static func date(_ r: Row, _ key: String = "at") -> Date? { guard let t = r[key]?.double, t < 1e11 else { return nil }; return Date(timeIntervalSince1970: t) }
    static func number(_ r: Row, _ key: String) -> Int? { r[key]?.int.map { Int($0) } }
    static func hex(_ r: Row, _ key: String) -> String? { guard case .blob(let data)? = r[key] else { return nil }; return JobTables.hex(data) }

    mutating func checkout(_ row: Row?, last: Double?) {
        if row == nil, card.testsInAll == 0, card.commits.isEmpty { card.gaps = [.older]; return }
        let r = row ?? [:], flags = JobFlags(rawValue: r["flags"]?.int ?? 0), dirty = Self.number(r, "dirty"), head = Self.hex(r, "head")
        if let at = Self.date(r) { card.start = .init(at: at, head: head, branch: r["branch"]?.string, uncommitted: dirty, told: flags.contains(.told)) }
        if card.start == nil { card.gaps.append(.older) } else if !flags.contains(.looked) { card.gaps.append(.start) }
        if let dirty, dirty > 0 { card.gaps.append(.dirtyStart) }
        if flags.contains(.parent) { card.gaps.append(.parentCheckout) }
        if flags.contains(.shared) { card.gaps.append(.shared) } else if flags.isSuperset(of: [.broken, .looked]), !flags.contains(.parent) { card.gaps.append(.unwatched) }
        if flags.contains(.noFolder) { card.gaps.append(.noFolder) }
        if let at = Self.date(r, "end_at") {
            var end = JobCard.Changes(at: at, head: Self.hex(r, "end_head") ?? head, uncommitted: Self.number(r, "end_dirty"))
            if flags.contains(.followed) { card.gaps.append(.followed) }
            // A reported revision alone is not a clean checkout observation. Ignore any stale counts in the row.
            if card.start != nil, dirty == 0, flags.contains(.looked), flags.isDisjoint(with: [.shared, .broken, .parent, .followed, .failed, .noFolder]) {
                if r["files"]?.int == nil { card.gaps.append(.compare) }
                end.files = Self.number(r, "files"); end.added = Self.number(r, "added"); end.removed = Self.number(r, "removed")
            }
            card.changes = end
            // It is looked at again half an hour later at the earliest, and not at all when the helper was away.
            if let last, last > at.timeIntervalSince1970 { card.gaps.append(.wentOn) }
        } else if flags.isDisjoint(with: [.parent, .noFolder]) { card.gaps.append(flags.contains(.followed) && !flags.contains(.shared) ? .followed : .end) }
        if flags.contains(.failed) { card.gaps.append(.compare) }
        if flags.contains(.lostCommit) { card.gaps.append(.commits) }
        if flags.contains(.lostTest) { card.gaps.append(.tests) }
    }

    func files(_ git: any CheckoutLooking) async -> [JobCard.Commit] {
        guard let path else { return [] }
        // A slow checkout must not cost us the rest of the card. Stop waiting even if the drive does not answer.
        let (stream, answer) = AsyncStream<[JobCard.Commit]>.makeStream()
        let seconds = Shell.remaining(5), end = ContinuousClock.now + .seconds(seconds)
        let task = Task.detached {
            defer { answer.finish() }
            guard let dir = cwd ?? UsageStore.place(in: path)?.cwd, Clean.allowed(dir), let top = WorkFolder.checkout(dir), !Task.isCancelled else { return }
            let commits = await Shell.$deadline.withValue(end) { await git.files(of: card.commits.map(\.sha), in: top.folder.path) }
            answer.yield(commits)
        }
        let deadline = Deadlines.shared.after(seconds, slack: 0) { answer.finish() }
        defer { Deadlines.shared.cancel(deadline); task.cancel() }
        for await commits in stream { return commits }
        return []
    }
}
