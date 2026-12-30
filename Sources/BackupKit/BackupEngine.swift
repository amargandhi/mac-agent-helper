import Foundation
import HelperCore

public actor BackupEngine: BackupService {
    private let context: HelperContext?
    private let explicit: BackupPlan?
    private var active = false
    private var last: BackupStatus?
    private var inspection: (at: ContinuousClock.Instant, of: [[String]], BackupStatus)?

    private(set) var looked = 0                             // full inspections so far, for the tests

    private let sourceHome: URL?

    public init(_ context: HelperContext) { self.init(context, sourceHome: nil) }
    /// A made-up home, for the tests.
    init(_ context: HelperContext, sourceHome: URL?) {
        self.context = context
        self.sourceHome = sourceHome
        explicit = nil
    }

    public init(sources: [String: URL], destination: URL, manifest: URL? = nil) {
        context = nil
        sourceHome = nil
        explicit = BackupPlan(sources: Source.explicit(sources), destination: destination, local: manifest)
    }

    public init(source: URL, destination: URL) {
        self.init(sources: ["chats": source], destination: destination)
    }

    public init(home: URL, destination: URL, manifest: URL? = nil) {
        context = nil
        sourceHome = nil
        explicit = BackupPlan(sources: Source.standard(home: home), destination: destination, local: manifest)
    }

    private func plan() async throws -> BackupPlan {
        if let explicit { return explicit }
        guard let context else { throw ArchiveError.unavailable }
        return try BackupPlan(config: await context.config.value, db: context.db, sourceHome: sourceHome)
    }

    private func unavailable(_ error: Error) -> BackupStatus {
        let message = (error as? Failure)?.message ?? (error as? ArchiveError)?.reason ?? ArchiveError.unavailable.reason
        return BackupStatus(running: false, destination: nil, lastFinished: nil, sources: [], health: .problem,
                            message: message)
    }

    public func status() async -> BackupStatus {
        if active {
            var current = last ?? BackupStatus(running: true, destination: nil, lastFinished: nil, sources: [],
                                               health: .unknown, message: "")
            current.running = true
            current.message = "Checking what is saved."
            return current
        }
        do {
            let plan = try await plan()
            try plan.validate(create: false, allowUnstarted: true)
            let exists = FileManager.default.fileExists(atPath: plan.destination.path)
            if !exists && last?.destination == plan.destination.path { return unavailable(ArchiveError.unavailable) }
            // Also before the first backup, when there is no folder yet. The sources were read in full every 15 seconds until then.
            let of = [["\(exists)"]] + plan.sources.map { [$0.id] + $0.roots.map { $0.path + (absent($0) ? " absent" : "") } }
            if context != nil, let (at, was, cached) = inspection, was == of,
               cached.destination == plan.destination.path, ContinuousClock.now < at + .seconds(120),
               plan.sources.allSatisfy({ $0.roots.allSatisfy { access($0.path, R_OK) == 0 || absent($0) } }) {
                return cached
            }
            let db = try exists ? plan.connection() : plan.database
            let previous: BackupStatus?
            if let db { previous = try await plan.previous(db) } else { previous = nil }
            if !exists && previous != nil { return unavailable(ArchiveError.unavailable) }
            let status = previous ?? BackupStatus(running: false, destination: plan.destination.path, lastFinished: nil,
                                                  sources: [], health: .unknown, message: "Nothing saved and checked yet.")
            let result = await plan.inspect(status, db: previous == nil ? nil : db)
            inspection = (.now, of, result); looked += 1
            return result
        } catch { return unavailable(error) }
    }

    public func backup(progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> BackupStatus {
        guard !active else { throw Failure(.limit, "Chats are being saved now.", fix: "Wait for it to finish.") }
        active = true
        defer { active = false; inspection = nil }
        do {
            let plan = try await plan()
            let result = try await plan.run(progress: progress)
            last = result
            return result
        } catch {
            let result = unavailable(error)
            last = result
            return result
        }
    }

    public func restore(_ id: String, to folder: URL) async throws -> URL { try await restore(id, to: folder, mac: nil) }
    /// `mac`: the name of another Mac's folder in the backup. Only for a person who asked for that Mac by name.
    public func restore(_ id: String, to folder: URL, mac: String?) async throws -> URL {
        defer { inspection = nil }                          // it may have found damage
        do {
            let plan = try await plan()
            return try await plan.restore(id, to: folder, mac: mac)
        } catch let failure as Failure { throw failure }
        catch {
            throw Failure(.failed, "Restore did not finish. " + ((error as? ArchiveError)?.reason ?? "Check the saved chat."),
                          fix: "Check the drive and choose a new folder.")
        }
    }
}
