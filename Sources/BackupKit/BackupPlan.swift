import Foundation
import HelperCore

struct BackupPlan: Sendable {
    let sources: [Source]
    let destination: URL
    let database: Database?
    let root: StorageRoot?
    let local: URL?
    let floor: Int64

    let writer: String

    init(config: Config, db: Database, sourceHome: URL? = nil, writer: String = thisWriter) throws {
        guard let id = config.libraryRootID, let root = config.roots.first(where: { $0.id == id }),
              root.path.hasPrefix("/"), component(config.macID) else {
            throw Failure(.notMet, "No folder for saved chats is set.", fix: "Choose a folder in the main window → History → History Settings.")
        }
        self.root = root
        database = db
        local = nil
        floor = try keepFree(root.driveID.flatMap { config.driveLabels[$0]?.keepFreeGB } ?? config.defaultKeepFreeGB)
        self.writer = writer
        // Each folder has one Mac writing to it. Another Mac with the same name gets a folder of its own.
        let folder = URL(fileURLWithPath: root.path).appending(path: "backup"), usual = folder.appending(path: config.macID)
        // One with copies in it and no mark is from an earlier version, of whichever Mac: a copied Mac ID makes two of them look alike.
        // It stays readable and is not written to.
        destination = Self.isOurs(usual, writer) ? usual : folder.appending(path: config.macID + "-" + writer)
        let home = sourceHome ?? ProcessInfo.processInfo.environment["AGENTHELPER_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        sources = Source.standard(home: home, extra: config.claudeFolders)
    }

    init(sources: [Source], destination: URL, local: URL?, writer: String = thisWriter) {
        self.sources = sources
        self.destination = destination
        self.writer = writer
        self.local = local ?? destination.deletingLastPathComponent()
            .appending(path: ".backup-\(Text.shortHash(destination.path)).sqlite")
        database = nil
        floor = 0
        root = nil
    }

    static let mark = ".written-by"
    /// A folder with our mark, or one that nobody has used. One that cannot be read is neither.
    private static func isOurs(_ folder: URL, _ writer: String) -> Bool {
        if absent(folder) { return true }
        if !absent(folder.appending(path: mark)) { return (try? String(contentsOf: folder.appending(path: mark), encoding: .utf8)) == writer }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return false }
        return !names.contains { !$0.hasPrefix(".") }
    }
    /// Creating the mark is the claim, as every drive can refuse to create a file twice. An earlier version knows no marks, so it is
    /// looked at again whether anybody began to write there since the folder was chosen.
    private func claim() throws {
        guard !writer.isEmpty else { throw ArchiveError.nameless }
        let file = destination.appending(path: Self.mark)
        guard Self.isOurs(destination, writer) else { throw ArchiveError.taken }
        do { try Data(writer.utf8).write(to: file, options: .withoutOverwriting) }
        catch let error as CocoaError where error.code == .fileWriteFileExists {}
        guard try String(contentsOf: file, encoding: .utf8) == writer else { throw ArchiveError.taken }
    }

    var statusKey: String { "backup.status." + digest(Data(destination.path.utf8)) }

    func connection() throws -> Database {
        if let database { return database }
        guard let local else { throw ArchiveError.unavailable }
        return try Database(path: local.path)
    }

    func validate(create: Bool, allowUnstarted: Bool = false) throws {
        guard !sources.isEmpty, sources.allSatisfy({ component($0.id) }) else { throw ArchiveError.unsafePath }
        let parent = destination.deletingLastPathComponent()
        let base = root == nil ? parent : parent.deletingLastPathComponent()
        try directory(base)
        if let root {
            let values = try base.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeIsLocalKey, .volumeIsInternalKey])
            if root.kind == .network && values.volumeIsLocal != false { throw ArchiveError.unavailable }
            if root.kind == .external && values.volumeIsInternal == true { throw ArchiveError.unavailable }
            if let drive = root.driveID, drive.hasPrefix("net:") {
                let volume = try base.resourceValues(forKeys: [.volumeURLForRemountingKey])
                guard let remote = volume.volumeURLForRemounting, let host = remote.host,
                      let share = remote.pathComponents.dropFirst().first,
                      drive.lowercased() == "net:\(host)/\(share)".lowercased() else {
                    throw ArchiveError.unavailable
                }
            }
            if let drive = root.driveID, UUID(uuidString: drive) != nil,
               values.volumeUUIDString?.lowercased() != drive.lowercased() { throw ArchiveError.unavailable }
        }
        let target = destination.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        for source in sources {
            for url in source.roots {
                let path = url.resolvingSymlinksInPath().standardizedFileURL.path + "/"
                guard !target.hasPrefix(path), !path.hasPrefix(target) else { throw ArchiveError.unsafePath }
            }
        }
        if allowUnstarted && !FileManager.default.fileExists(atPath: destination.path) { return }
        try directory(parent, create: create)
        try directory(destination, create: create)
    }

    func run(progress: @escaping @Sendable (String) -> Void) async throws -> BackupStatus {
        let lock = try BackupLock(destination)
        defer { withExtendedLifetime(lock) {} }
        try validate(create: true)
        try claim()
        // Held open for the whole run. Everything goes into this very folder, or nowhere.
        let home = try OpenFolder(destination)
        func stillOurs() throws {
            try validate(create: false)
            try home.check()
            guard try home.read(Self.mark) == Data(writer.utf8) else { throw ArchiveError.taken }
        }
        let db = try connection()
        var others = 0, earlier = 0, gaps = 0
        var reports: [BackupSource] = []
        let prior = try await previous(db)
        for source in sources {
            let title = source.title
            progress("Checking \(title).")
            var report = BackupSource(id: source.id, title: title, found: 0, saved: 0, skipped: 0,
                                      oldestUnprotected: nil, verifiedTo: nil, error: nil)
            do {
                try checkLoad()
                try stillOurs()
                var manifest = try await Manifest(folder: destination.appending(path: source.id), in: home, db: db, create: true, floor: floor)
                do {
                try await manifest.recheck()
                if source.kind == .t3, let file = source.roots.first {
                    if !absent(file) || !manifest.entries.isEmpty {
                        guard let free = freeBytes(manifest.folder.url), free > floor + Int64(Part.limit) else { throw ArchiveError.full }
                        let mark = Self.databaseMark(file)
                        try await exportMessages(file, manifest: &manifest, status: &report, progress: progress)
                        try await db.set(databaseKey(manifest.folder.url), mark)
                    }
                } else {
                    others += try await source.backUpFiles(into: &manifest, status: &report, floor: floor, progress: progress)
                }
                } catch {
                    // Whatever the run before this one said about the whole is over: this one saw something it could not save.
                    if (try? stillOurs()) != nil { _ = try? await manifest.finish(complete: false) }
                    throw error
                }
                if report.saved != report.found && report.error == nil { report.issue(ArchiveError.changed) }
                let new = try await manifest.finish(complete: report.saved == report.found)
                if manifest.damagedLists > 0 || new > 0 {
                    report.also("A list of saved chats was missing or damaged on the drive. Chats still on this Mac are saved again.")
                }
                earlier += manifest.damagedEarlier
                gaps += Manifest.count(manifest.missing) - new
                try stillOurs()
                // Not the time of this run, but of the oldest check among the pieces it relies on.
                if report.error == nil { report.verifiedTo = manifest.provedTo }
            } catch {
                report.saved = 0
                report.skipped = report.found
                report.issue(error)
            }
            if report.error != nil, let old = prior?.sources.first(where: { $0.id == source.id }) {
                report.verifiedTo = old.verifiedTo
                if let oldest = old.oldestUnprotected { report.unprotected(since: oldest) }
            }
            reports.append(report)
            progress("\(title) verified \(report.saved) of \(report.found).")
        }
        let healthy = reports.allSatisfy { $0.error == nil && $0.verifiedTo != nil }
            && reports.contains { $0.found > 0 }
        var message = healthy ? (reports.contains { $0.oldestUnprotected != nil } ? "All sources verified. Chats still being written are finished next time." : "All sources verified.") : "Not everything was saved. Check the affected sources."
        if others > 0 { message += others == 1 ? " 1 other file in these folders is not included." : " \(others) other files in these folders are not included." }
        if earlier > 0 { message += earlier == 1 ? " 1 earlier version is damaged on the drive." : " \(earlier) earlier versions are damaged on the drive." }
        if gaps > 0 { message += " Some lists of earlier versions are gone from the drive." }
        message += driveWarning
        // A run that the drive or its space cut short is not the last finished one, so the next is tried soon and not a whole interval later.
        let stuck = reports.contains { r in [ArchiveError.full, .scratchFull, .unavailable, .taken].contains { r.error?.contains($0.reason) == true } }
        let result = BackupStatus(running: false, destination: destination.path, lastFinished: stuck ? prior?.lastFinished : Date(),
                                  sources: reports, health: healthy ? .ok : .problem, message: message)
        try home.check()
        let json = try JSONEncoder().encode(result)
        try await db.set(statusKey, String(decoding: json, as: UTF8.self))
        return result
    }
}

extension BackupSource {
    mutating func issue(_ error: Error, at date: Date = Date()) {
        self.error = (error as? ArchiveError)?.reason ?? (error as? ZstdReader.Fault)?.errorDescription ?? "Could not finish. Check space and file access, then retry."
        unprotected(since: date)
    }
}

extension BackupSource {
    /// Adds to what is already wrong.
    mutating func also(_ text: String) {
        error = [error, text].compactMap { $0 }.joined(separator: " ")
        unprotected(since: Date())
    }
}

extension Source {
    /// Returns how many files in these folders are of a kind that is not saved.
    func backUpFiles(into manifest: inout Manifest, status: inout BackupSource,
                     floor: Int64 = 0, progress: @Sendable (String) -> Void) async throws -> Int {
        var (known, broken) = manifest.newest()
        let wasBroken = broken.count
        var others = 0
        var files: [(URL, String)] = []
        var missingRoot = false
        for (index, root) in roots.enumerated() {
            // A tool never used here has nothing to protect. Chats that were saved before and are gone are reported below.
            if absent(root) && (known.isEmpty && broken.isEmpty || roots.contains { !absent($0) }) { continue }
            do {
                try scan(root, trouble: { missingRoot = true; status.issue($0) }, other: { _ in others += 1 }) { files.append(($0, saved($1, in: index))) }
            } catch {
                missingRoot = true
                status.issue(ArchiveError.unreadable)
            }
        }
        let live = Set(files.map { identity($0.1) })
        status.found = files.count
        var shrunk = 0
        for (file, path) in files {
            let key = identity(path)
            var changed = Date(), bad = Set<String>()
            let made = NewParts()
            let update: Entry?
            do {
                try checkLoad()
                let stamp = try Stamp(file)
                changed = stamp.wal ?? stamp.modified
                let old = known[key]
                if let old, old.stamp == stamp, !old.path.hasSuffix(".zst") {
                    guard access(file.path, R_OK) == 0 else { throw ArchiveError.unreadable }
                    update = manifest.confirmed(old) ? nil : old.again(stamp)
                } else {
                    guard let free = freeBytes(manifest.folder.url), free - max(0, stamp.size - (old?.bytes ?? 0)) >= floor else { throw ArchiveError.full }    // and again before every piece
                    update = try save(file, path: path, stamp: stamp, old: old, in: manifest.folder, made: made) { bad.insert($0) }
                }
            } catch {
                status.issue(error, at: changed)
                if error as? ArchiveError == .full || Task.isCancelled { break }
                continue
            }
            do { try await manifest.spoil(bad) } catch { made.undo(in: manifest.folder); throw error }
            // A failed checkpoint must stop this source. A later batch cannot skip a sequence.
            if let update {
                try await manifest.add(update, read: update.parts.map(\.name) != known[key]?.parts.map(\.name))
                known[key] = update
                broken.remove(key)
                if update.stamp != (try? Stamp(file)) {
                    status.unprotected(since: Date())       // it grew meanwhile: what is saved is whole, the rest is next
                }
            }
            if known[key]?.shrank == true { shrunk += 1 }
            status.saved += 1
            if status.saved.isMultiple(of: 100) { progress("\(title) checked \(status.saved) of \(status.found).") }
        }
        try await manifest.flush()
        status.skipped = status.found - status.saved
        let gone = known.values.filter { !live.contains($0.key) && accepts($0.path) }.count
        if !missingRoot && (gone > 0 || shrunk > 0) && kind != .setup {
            let warning = "\(shrunk) shortened, \(gone) vanished. Earlier versions are kept."
            status.error = [status.error, warning].compactMap { $0 }.joined(separator: " ")
            status.oldestUnprotected = status.oldestUnprotected ?? Date()
        }
        if !broken.isEmpty {
            status.also("\(broken.count) saved \(broken.count == 1 ? "file is" : "files are") missing or damaged on the drive and could not be saved again.")
        } else if wasBroken > 0 {
            status.also("\(wasBroken) saved \(wasBroken == 1 ? "file was" : "files were") missing or damaged on the drive. Saved again just now.")
        }
        return others
    }
}
