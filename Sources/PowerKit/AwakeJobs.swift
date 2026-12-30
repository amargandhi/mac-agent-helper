import Foundation
import HelperCore

/// Copies and downloads that say how far they are, as Finder shows them. Nothing is guessed from a file's size:
/// a job runs until its own app says it has finished, failed or been cancelled, or stops reporting it.
final class AwakeJobs: @unchecked Sendable {
    private struct Job { var id: String, file: URL, progress: Progress?, seen: Date }
    var changed: (@Sendable () -> Void)?
    private let lock = NSLock(); private var jobs: [String: Job] = [:], folders: [String: (token: Any?, since: Date, used: Date)] = [:], places: [String: String] = [:]     // places: job id -> file, for one asked for before a restart
    static let settle: TimeInterval = 10

    /// macOS may ask a slow drive about a folder it is told to watch. That happens here, never where it is decided what keeps the Mac awake.
    private let watching = DispatchQueue(label: "agenthelper.awake.jobs", qos: .utility, attributes: .concurrent)
    /// A.mov and a.mov can be two files.
    static func id(_ file: URL) -> String { "t_" + Text.shortHash(file.standardizedFileURL.path.utf8.map { String($0, radix: 16) }.joined(separator: ".")) }

    /// Starts listening if it has not, then gives what is running there now.
    func list(_ folder: URL) async -> [AwakeChoice] {
        let f = folder.standardizedFileURL, new = listen(f); if new { try? await Task.sleep(for: .seconds(1.5)) }
        return lock.withLock { self.jobs.values.filter { $0.file.deletingLastPathComponent().path == f.path && Self.isRunning($0.progress) }.map { j in AwakeChoice(id: "job:" + j.id, kind: "job", title: Text.safe(j.file.lastPathComponent, max: 60), now: .yes, note: Self.words(j.progress)) }.sorted { $0.title < $1.title } }
    }
    /// The file a job is about, to be kept with a session so it can be found again after the helper restarts.
    func file(_ id: String) -> String? { lock.withLock { jobs[id]?.file.path } }

    /// `looking`: asked for before a restart and not seen again yet. The others are known. `wanted` keeps their folders open; folders nobody waits for are closed after ten minutes.
    func running(wanted: Set<String>) -> (state: [String: Bool], looking: Set<String>, titles: [String: String]) {
        let now = Date(), missing = lock.withLock { wanted.filter { jobs[$0] == nil } }
        for id in missing { if let p = lock.withLock({ places[id] }) { listen(Self.folder(p)) } }
        return lock.withLock {
            for id in wanted { if let f = (jobs[id]?.file ?? places[id].map { URL(fileURLWithPath: $0, isDirectory: false) })?.deletingLastPathComponent().path { folders[f]?.used = now } }
            for (k, v) in folders where now.timeIntervalSince(v.used) > 600 { if let t = v.token { watching.async { Progress.removeSubscriber(t) } }; folders[k] = nil; jobs = jobs.filter { $0.value.file.deletingLastPathComponent().path != k } }
            let looking = wanted.filter { id in jobs[id] == nil && places[id].map { p in folders[Self.folder(p).path].map { now.timeIntervalSince($0.since) < Self.settle } ?? false } == true }
            let state = Dictionary(uniqueKeysWithValues: jobs.map { ($0.key, Self.isRunning($0.value.progress)) })
            return (state, looking, jobs.mapValues { $0.file.lastPathComponent })
        }
    }
    private static func folder(_ file: String) -> URL { URL(fileURLWithPath: file, isDirectory: false).deletingLastPathComponent() }
    func remember(_ id: String, file: String) { lock.withLock { places[id] = file } }

    @discardableResult private func listen(_ folder: URL) -> Bool {
        let path = folder.path, now = Date()
        guard lock.withLock({ if folders[path] != nil { folders[path]?.used = now; return false }; folders[path] = (nil, now, now); return true }) else { return false }
        watching.async { [weak self] in
        let token = Progress.addSubscriber(forFileURL: folder) { [weak self] p in
            guard let self, let file = p.fileURL ?? p.userInfo[.fileURLKey] as? URL else { return nil }
            let id = Self.id(file); lock.withLock { self.jobs[id] = Job(id: id, file: file, progress: p, seen: Date()) }; changed?()
            return { [weak self] in self?.lock.withLock { if self?.jobs[id]?.progress === p { self?.jobs[id]?.progress = nil } }; self?.changed?() }
        }
            // Nobody waits for it any more: stop at once.
            guard let self, lock.withLock({ if self.folders[path] == nil { return false }; self.folders[path]?.token = token; return true }) else { Progress.removeSubscriber(token); return }
        }
        return true
    }
    private static func isRunning(_ p: Progress?) -> Bool { p.map { !$0.isFinished && !$0.isCancelled } ?? false }
    private static func words(_ p: Progress?) -> String {
        let what = switch p?.fileOperationKind { case .downloading?: "Downloading"; case .copying?: "Copying"; case .uploading?: "Uploading"; case .receiving?: "Receiving"; case .decompressingAfterDownloading?: "Unpacking"; default: "In progress" }
        return p.map { $0.isIndeterminate ? what : "\(what), \(Int($0.fractionCompleted * 100))%" } ?? what
    }
}
