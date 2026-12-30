import Foundation
import HelperCore

extension BackupPlan {
    func previous(_ db: Database) async throws -> BackupStatus? {
        guard let json = try await db.get(statusKey) else { return nil }
        return try JSONDecoder().decode(BackupStatus.self, from: Data(json.utf8))
    }

    // A status read compares metadata with the local ledger, without copying chats or scanning the share.
    func inspect(_ last: BackupStatus, db: Database?) async -> BackupStatus {
        var result = last
        result.sources = []
        for source in sources {
            let previous = last.sources.first { $0.id == source.id }
            // By then all there was had been saved. `verifiedTo` can be older: it is when the piece that was read back longest ago was read.
            let since = (previous?.error == nil ? last.lastFinished : nil) ?? previous?.verifiedTo ?? Date()
            var report = BackupSource(id: source.id, title: source.title, found: 0, saved: 0, skipped: 0,
                                      oldestUnprotected: previous?.oldestUnprotected,
                                      verifiedTo: previous?.verifiedTo, error: previous?.error)
            do {
                let location = destination.appending(path: source.id)
                if db != nil { try directory(location) }
                var known: [String: Entry] = [:], lost = 0, unchecked = 0
                var ranges: [String: [Int64: Entry]] = [:]     // table, then bookmark: the newest version
                if let db {
                    // This Mac's own notes say what was saved. Only the drive can say that it is still there.
                    let there = try OpenFolder(location).list(), bad = try await Manifest.bad(location, db), place = [Database.Value.text(location.path)]
                    var marks: [String: String] = [:]
                    for row in (try? await db.run("SELECT name,mark FROM backup_seen WHERE source=?", place)) ?? [] {
                        if let name = row["name"]?.string { marks[name] = row["mark"]?.string }
                    }
                    func size(_ mark: String) -> Substring { mark.prefix { $0 != " " } }
                    /// There, and no shorter or longer than when it was last read.
                    func stands(_ name: String) -> Bool {
                        guard let mark = there[name], !bad.contains(name) else { return false }
                        return marks[name].map { size($0) == size(mark) } ?? true
                    }
                    /// Just as it was when this Mac last read it in full. Nothing else is proof that it can still be read.
                    func checked(_ name: String) -> Bool { there[name] != nil && marks[name] == there[name] }
                    for row in try await db.run("SELECT name,batch FROM backup_manifest WHERE source=? ORDER BY seq", place) {
                        guard case let .blob(batch) = row["batch"], let name = row["name"]?.string, stands(name) else { throw ArchiveError.corrupt }
                        guard checked(name) else { unchecked += 1; continue }
                        for entry in try JSONDecoder().decode([Entry].self, from: batch) {
                            if let end = entry.bookmark { ranges[entry.key, default: [:]][end] = entry } else { known[entry.key] = entry }
                        }
                    }
                    func drops(_ entry: Entry) -> Bool {
                        if !entry.parts.allSatisfy({ stands($0.name) }) { lost += 1; return true }
                        if !entry.parts.allSatisfy({ checked($0.name) }) { unchecked += 1; return true }
                        return false
                    }
                    for (key, entry) in known where drops(entry) { known[key] = nil }
                    for (table, all) in ranges { for (end, entry) in all where drops(entry) { ranges[table]?[end] = nil } }
                }
                if lost > 0 { report.issue(ArchiveError.corrupt) } else if unchecked > 0 { report.error = "Saved chats are waiting to be checked. Save again."; report.unprotected(since: since) }
                if source.kind == .t3, let root = source.roots.first {
                    if absent(root) && ranges.isEmpty && lost == 0 && unchecked == 0 { result.sources.append(report); continue }
                    let store = try ReadOnlyStore(messages: root)
                    try store.atOneMoment { for table in try store.messageTables() {
                        let bookmark = ranges[table.name]?.keys.max() ?? 0
                        let total = ranges[table.name]?.values.reduce(0) { $0 + ($1.count ?? 0) } ?? 0
                        let coverage = try store.coverage(table, after: bookmark)
                        let retained = max(0, coverage.total - coverage.pending)
                        report.found += coverage.total
                        report.saved += min(retained, total)
                        if table.last < bookmark || retained != total {
                            report.error = "Messages vanished or changed. Earlier versions are kept."
                            report.unprotected(since: since)
                        }
                        if coverage.pending > 0 {
                            report.unprotected(since: coverage.first ?? since)
                        }
                    } }
                    // A message can change without any new one. Only the next backup reads them all, so until then this is not known.
                    if report.error == nil, let db, let was = try await db.get(databaseKey(location)), was != Self.databaseMark(root) {
                        report.unprotected(since: since)
                        report.error = "Changes are waiting to be saved."
                    }
                } else {
                    var seen = Set<String>()
                    for (index, root) in source.roots.enumerated() {
                        if absent(root) && (known.isEmpty || source.roots.contains { !absent($0) }) { continue }
                        try source.scan(root, trouble: { report.issue($0, at: since) }) { file, path in
                            let path = source.saved(path, in: index), key = source.identity(path)
                            seen.insert(key)
                            report.found += 1
                            let stamp = try Stamp(file)
                            if access(file.path, R_OK) != 0 { report.issue(ArchiveError.unreadable, at: stamp.modified) }
                            else if known[key]?.stamp == stamp { report.saved += 1 }
                            else { report.unprotected(since: stamp.wal ?? stamp.modified) }
                        }
                    }
                    if report.error != ArchiveError.unreadable.reason && lost == 0 && unchecked == 0 && source.kind != .setup && known.values.contains(where: { !seen.contains($0.key) && source.accepts($0.path) }) {
                        report.error = "A chat vanished. Earlier versions are kept."
                        report.unprotected(since: since)
                    }
                }
            } catch { report.issue(error, at: since) }
            report.skipped = report.found - report.saved
            if report.skipped > 0 && report.error == nil { report.error = "Changes are waiting to be saved." }
            result.sources.append(report)
        }
        let tooOld = result.sources.contains { item in
            item.oldestUnprotected.map { Date().timeIntervalSince($0) >= 12 * 3600 } ?? false
        }
        if last.lastFinished == nil {
            result.health = .problem
            result.message = "Nothing saved and checked yet. Save now." + driveWarning
        } else if tooOld || result.sources.contains(where: { $0.error != nil || $0.verifiedTo == nil }) {
            result.health = tooOld || last.health == .problem || result.sources.contains { $0.verifiedTo == nil }
                ? .problem : .warning
            let warning = tooOld ? "Changes have waited at least 12 hours. Save now." : "Check the affected sources and save again."
            result.message = warning + driveWarning
        }
        return result
    }

    func databaseKey(_ location: URL) -> String { "backup.database." + digest(Data(location.path.utf8)) }
    /// Moves whenever anything is written to a database, with or without its log.
    static func databaseMark(_ file: URL) -> String {
        [file.path, file.path + "-wal"].map { path in
            var info = stat()
            guard stat(path, &info) == 0, info.st_size > 0 else { return "-" }
            return "\(info.st_size) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
        }.joined(separator: " ")
    }

    var driveWarning: String {
        guard let drive = device(destination), sources.contains(where: { source in
            source.kind != .setup && source.roots.contains { device($0) == drive }
        }) else { return "" }
        return " The chats in use are on the same drive, so one fault can take both."
    }
}

extension BackupSource {
    mutating func unprotected(since date: Date) {
        oldestUnprotected = min(oldestUnprotected ?? date, date)
    }
}
