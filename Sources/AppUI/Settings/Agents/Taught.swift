import SwiftUI
import HelperCore

/// What Claude and Codex have been told on this Mac. Read and changed off the main thread.
@MainActor @Observable final class Taught {
    private(set) var pieces: [AgentPiece]?      // nil until the first look
    private(set) var problem: Failure?          // nothing could be read
    private(set) var problems: [String: Failure] = [:]
    private(set) var busy: Set<String> = []
    private(set) var hasCopies = false
    @ObservationIgnored private let setup: AgentSetup?
    @ObservationIgnored private let madeUp: Bool
    init(_ setup: AgentSetup? = .current()) { self.setup = setup; madeUp = false }
    /// For pictures.
    init(madeUp: [AgentPiece], copies: Bool = false) { setup = nil; self.madeUp = true; pieces = madeUp; hasCopies = copies }

    /// Everything a new session needs. The start-up check is a taste, so it is never counted as missing.
    var toAdd: [AgentPiece] { (pieces ?? []).filter { $0.kind != .startHook && ($0.state == .missing || $0.state == .old) } }
    var isReady: Bool? { pieces.map { !$0.isEmpty && toAdd.isEmpty } }

    func load() async {
        guard !madeUp else { return }
        guard let setup else { problem = Failure(.notFound, SettingsWords.agentFilesMissing); return }
        do { (pieces, hasCopies) = try await Self.look(setup); problem = nil } catch { problem = AgentFilesText.failure(error) }
    }
    func install(_ list: [AgentPiece]) async { for p in list { await change(p) { try $0.install(p) } } }
    func remove(_ p: AgentPiece) async { await change(p) { try $0.remove(p) } }

    private func change(_ p: AgentPiece, _ work: @escaping @Sendable (AgentSetup) throws -> Void) async {
        guard let setup, busy.insert(p.id).inserted else { return }
        do { try await Self.work(setup, work); problems[p.id] = nil } catch { problems[p.id] = AgentFilesText.failure(error) }
        busy.remove(p.id); await load()
    }
    @concurrent private static func look(_ s: AgentSetup) async throws -> ([AgentPiece], Bool) { (try s.pieces(), AgentSetup.hasCopies) }
    @concurrent private static func work(_ s: AgentSetup, _ f: @Sendable (AgentSetup) throws -> Void) async throws { try f(s) }
}
