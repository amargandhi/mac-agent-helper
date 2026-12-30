import Accessibility
import Foundation
import Observation
import ReplayKit

/// Neon writes these. See docs/LANGUAGES.md.
enum ReplaySaveWords {
    static let save = say("ReplaySave.save"), still = say("ReplaySave.still"), share = say("ReplaySave.share"), options = say("ReplaySave.options"), graph = say("ReplaySave.graph")
    static let making = say("ReplaySave.making"), cancel = say("ReplaySave.cancel"), saved = say("ReplaySave.saved"), ready = say("ReplaySave.ready"), shareReady = say("ReplaySave.shareReady"), file = say("ReplaySave.file")
    static func title(_ m: ReplayMetric) -> String { switch m { case .branches: say("ReplaySave.graph.agents"); case .spend: say("ReplaySave.graph.spend"); case .tokens, .usage: say("ReplaySave.graph.tokens") } }
    static func problem(_ p: ReplaySaver.Problem) -> String {
        switch p { case .data: say("ReplaySave.problem.data"); case .size: say("ReplaySave.problem.size"); case .place: say("ReplaySave.problem.place"); case .other: say("ReplaySave.problem.other") }
    }
    @MainActor static func speak(_ s: String) { AccessibilityNotification.Announcement(s).post() }
}

/// Makes one replay when somebody asks for it: a file in Downloads, or one that waits for the Share sheet. Nothing is made, read or sent before that.
@MainActor @Observable final class ReplaySaver {
    enum Problem: Error, Equatable { case data, size, place, other }
    /// `ready`: a file of our own in the temporary folder, for the Share sheet alone.
    enum Phase: Equatable { case idle, making, saved(URL), ready(URL), failed(Problem) }
    typealias Write = @Sendable (ReplayCard, URL, ReplayFormat) throws -> Void

    private(set) var phase = Phase.idle
    /// The last one that was saved. The menu leads to it after the words beside the button have gone.
    private(set) var last: URL?
    var isMaking: Bool { phase == .making }

    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var isForSharing = false
    @ObservationIgnored private var begun = Date.distantPast
    private let downloads: () -> URL?, temporary: () -> URL, write: Write, spoken: @MainActor (String) -> Void

    /// The folders are looked up at the click: a page makes many of these and most are never used.
    init(downloads: @autoclosure @escaping () -> URL? = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first, temporary: @autoclosure @escaping () -> URL = FileManager.default.temporaryDirectory,
         write: @escaping Write = { try ReplayFile.write($0, to: $1, format: $2) }, spoken: @escaping @MainActor (String) -> Void = ReplaySaveWords.speak) {
        self.downloads = downloads; self.temporary = temporary; self.write = write; self.spoken = spoken
    }

    func save(_ format: ReplayFormat, _ card: @MainActor () throws -> ReplayCard) { start(format, card, sharing: false) }
    func share(_ format: ReplayFormat, _ card: @MainActor () throws -> ReplayCard) { start(format, card, sharing: true) }

    private func start(_ format: ReplayFormat, _ card: @MainActor () throws -> ReplayCard, sharing: Bool) {
        guard !isMaking else { return }
        dropReady(); turn += 1
        let made: ReplayCard; do { made = try card() } catch { return fail(error) }
        let folder = sharing ? nil : downloads(); guard sharing || folder != nil else { return fail(Problem.place) }
        let mine = turn, temporary = temporary(), write = write, name = ReplaySaveWords.file
        isForSharing = sharing; begun = Date(); phase = .making; spoken(ReplaySaveWords.making)
        // It holds on to itself, so that a replay somebody saved is finished even when they look at something else.
        work = Task { [self] in
            let job = Task.detached(priority: .userInitiated) { try Self.make(made, format, name: name, into: folder, by: temporary, write) }
            let result = await withTaskCancellationHandler { await job.result } onCancel: { job.cancel() }
            finish(result, mine, sharing: sharing)
        }
    }
    private func finish(_ result: Result<URL, any Error>, _ mine: Int, sharing: Bool) {
        let isCurrent = mine == turn; if isCurrent { work = nil }
        switch result {
        case .success(let url) where sharing: if isCurrent { phase = .ready(url); spoken(ReplaySaveWords.ready) } else { Self.remove(url) }
        // Cancelled a moment too late: the file is there, so the menu still leads to it.
        case .success(let url): last = url; if isCurrent { phase = .saved(url); spoken(ReplaySaveWords.saved) }
        case .failure(let e): if isCurrent { fail(e) }
        }
    }
    private func fail(_ e: any Error) {
        if e is CancellationError { phase = .idle; return }
        let p: Problem = switch e {
        case let p as Problem: p
        case ReplayError.noData, ReplayError.invalidData: .data
        case ReplayError.tooLarge: .size
        // A full disk, or a folder it may not write in.
        case is POSIXError: .place
        default: .other
        }
        phase = .failed(p); spoken(ReplaySaveWords.problem(p))
    }

    /// `byClick`: the second half of a double-click on Save does not take the first one back.
    func cancel(byClick interval: TimeInterval = 0) {
        guard isMaking, Date().timeIntervalSince(begun) >= interval else { return }
        turn += 1; work?.cancel(); work = nil; phase = .idle
    }
    /// The words have been there long enough. A problem stays until the next try.
    func settle() { if case .saved = phase { phase = .idle } }
    /// The Share sheet was closed without a choice, or something else is made now.
    func dropReady() { if case .ready(let url) = phase { Self.remove(url); phase = .idle } }
    /// A service has the file. It stays in the temporary folder, which macOS clears.
    func handedOver() { if case .ready = phase { phase = .idle } }
    /// The place it stands in has gone. No Share sheet opens for it any more, but what was to be saved is saved.
    func left() { if isMaking, isForSharing { cancel() }; dropReady() }

    // MARK: Files

    nonisolated private static func remove(_ made: URL) { try? FileManager.default.removeItem(at: made.deletingLastPathComponent()) }
    /// Made whole in a folder of its own first, so that a half-made file is never seen in Downloads.
    nonisolated static func make(_ card: ReplayCard, _ format: ReplayFormat, name: String, into folder: URL?, by temporary: URL, _ write: Write) throws -> URL {
        let own = temporary.appending(path: "Replay-\(UUID().uuidString)", directoryHint: .isDirectory), file = own.appending(path: "\(name).\(format.rawValue)")
        do {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try write(card, file, format); try Task.checkCancellation()
            guard let folder else { return file }
            let there = try put(file, in: folder, name: name); try? FileManager.default.removeItem(at: own); return there
        } catch { try? FileManager.default.removeItem(at: own); throw error }
    }
    /// The first free name. The system itself refuses a taken one, so nothing is overwritten and the folder is never listed.
    nonisolated static func put(_ made: URL, in folder: URL, name: String) throws -> URL {
        for n in 1...999 {
            let to = folder.appending(path: "\(name)\(n == 1 ? "" : " \(n)").\(made.pathExtension)")
            if renamex_np(made.path, to.path, UInt32(RENAME_EXCL)) == 0 { return to }
            switch errno {
            case EEXIST: continue
            case EXDEV, ENOTSUP, EINVAL: if try copy(made, to: to) { return to }      // Downloads on another disk, or one that cannot promise it
            default: throw Problem.place
            }
        }
        throw Problem.place
    }
    /// False when the name is taken. What it began and could not finish is its own, and is taken away.
    nonisolated static func copy(_ made: URL, to: URL) throws -> Bool {
        let data = try Data(contentsOf: made), fd = open(to.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
        guard fd >= 0 else { if errno == EEXIST { return false }; throw Problem.place }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { try file.write(contentsOf: data); try file.close() } catch { unlink(to.path); throw Problem.place }
        return true
    }
}
