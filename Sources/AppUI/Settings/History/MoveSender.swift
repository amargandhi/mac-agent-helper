import SwiftUI
import HelperCore

/// Sends moves one after another. Stopping keeps the answer to the one already sent and sends no more.
@MainActor @Observable final class MoveSender {
    private(set) var started: Set<String> = []
    private(set) var problems: [String: Failure] = [:]
    private(set) var isSending = false
    private(set) var isStopped = false
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Marked as sending before anything is sent, so a second press does nothing. `then` hears whether every move was taken.
    func start(_ ids: [String], send: @escaping (String) async throws -> Void, then: @escaping (Bool) async -> Void) {
        guard !isSending, !ids.isEmpty else { return }
        isSending = true; isStopped = false
        task = Task {
            for id in ids { guard !isStopped else { break }; do { try await send(id); started.insert(id); problems[id] = nil } catch { problems[id] = SettingsStore.failure(error) } }
            let all = !isStopped && ids.allSatisfy(started.contains); isSending = false; await then(all)
        }
    }
    func stop() { if isSending { isStopped = true } }
    func finished() async { await task?.value }
}
