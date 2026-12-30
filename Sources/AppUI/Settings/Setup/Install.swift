import Foundation
import HelperCore

/// One installation as a person follows it: a few rows, each ticked only when the installer says that part is done.
struct InstallProgress {
    enum Row: CaseIterable { case connect, copy, place, start, undo }
    enum State: Equatable { case waiting, running, done, failed, held }
    private(set) var stages: [InstallStage: InstallEvent.State] = [:]
    private(set) var result: InstallResult?, failure: InstallFailure?
    var notSaved: Failure?, isListed = false      // another Mac also has to be put on this Mac's list

    init() {}
    init(_ all: [InstallRun.Update]) { all.forEach { take($0) } }
    mutating func take(_ u: InstallRun.Update) {
        switch u {
        case .stage(let e): stages[e.stage] = e.state; if let f = e.failure { failure = f }
        case .ended(let r): result = r; if let f = r.failure { failure = f }
        }
    }
    var isInstalled: Bool { result?.outcome.worked == true }
    /// In place, and the installer was to open it and could not. Then nothing else is on the screen, so the window that asked for it stays.
    var isNotOpen: Bool { isInstalled && stages[.open] == .failed }
    /// In place, and the helper starts by itself once the person has turned it on. Nothing went wrong.
    var isWaiting: Bool { result?.outcome == .waiting }
    private var isHeld: Bool { failure?.reason == .loginItems }
    /// The rows from the start, so nothing jumps. Undoing shows only when it happens.
    func rows(other: Bool) -> [(row: Row, state: State)] {
        Row.allCases.filter { switch $0 { case .connect: other; case .undo: stages[.undo] != nil; default: true } }.map { ($0, state(of: $0)) }
    }
    func state(of r: Row) -> State {
        let all = Self.parts(r), seen = all.compactMap { stages[$0] }
        if r == .start, isWaiting || isHeld && result == nil { return .held }
        return seen.contains(.failed) ? .failed : stages[all.last!] == .done ? .done : seen.isEmpty ? .waiting : .running
    }
    private static func parts(_ r: Row) -> [InstallStage] {
        switch r { case .connect: [.connect]; case .copy: [.send, .check, .copy]; case .place: [.stop, .switch]; case .start: [.start]; case .undo: [.undo] }
    }
}
/// The other Macs, one after another, so each row says what is true of that Mac. Nothing starts without the button that names them.
@MainActor @Observable final class InstallGuide {
    private(set) var runs: [String: InstallProgress] = [:]
    private(set) var now: String?      // the Mac being installed
    private(set) var queue: [String] = []      // the ones that come after it
    @ObservationIgnored private let start: (PeerSpec) -> AsyncStream<InstallRun.Update>
    init(runs: [String: InstallProgress] = [:], now: String? = nil, start: @escaping (PeerSpec) -> AsyncStream<InstallRun.Update> = { InstallRun.other($0.hosts.first ?? $0.id, also: Array($0.hosts.dropFirst()), id: $0.uuid) }) { self.runs = runs; self.now = now; self.start = start }

    /// Nothing is going on and nothing went wrong.
    var isQuiet: Bool { now == nil && runs.values.allSatisfy(\.isListed) }
    func isDone(_ id: String) -> Bool { runs[id]?.isListed == true }
    /// One that failed does not stop the next. Trying again repeats only what is not done. `title` is read when the Mac is put on the list, so a name given meanwhile counts.
    func install(on macs: [PeerSpec], _ store: SettingsStore, title: (PeerSpec) -> String = { $0.title }, listed: (String) async -> Void = { _ in }) async {
        guard now == nil else { return }
        queue = macs.map(\.id).filter { !isDone($0) }; defer { now = nil; queue = [] }
        for m in macs where !isDone(m.id) {
            now = m.id; queue.removeAll { $0 == m.id }
            var p = runs[m.id] ?? InstallProgress()
            if !p.isInstalled {
                p = InstallProgress(); runs[m.id] = p
                for await u in start(m) { p.take(u); runs[m.id] = p }
            }
            p.notSaved = nil
            if p.isInstalled {
                let key = "peer/" + m.id
                p.isListed = await store.savePeer(key, id: m.id, title: title(m), hosts: m.hosts, syncChats: false)
                if !p.isListed { p.notSaved = store.problems[key] ?? Failure(.unconfirmed, SettingsWords.unconfirmed("peer-add")) }
            }
            runs[m.id] = p; if p.isListed { await listed(m.id) }
        }
    }
    /// Installed, and only its switch was missing. Asked quietly: until somebody has been at that Mac it simply does not answer.
    func lookAgain(_ macs: [PeerSpec], _ store: SettingsStore, title: (PeerSpec) -> String, listed: (String) async -> Void) async {
        guard now == nil else { return }
        for m in macs where runs[m.id]?.isWaiting == true && !isDone(m.id) {
            guard (try? await store.ask("peer-add", ["id": .string(m.id), "title": .string(title(m)), "hosts": .array(m.hosts.map(JSONValue.string)), "sync_chats": false])) != nil else { continue }
            runs[m.id]?.isListed = true; await store.catchUp(); await listed(m.id)
        }
    }
}
extension InstallProgress {
    /// What went wrong on `mac`, or that it stopped without a result. The installer speaks English to agents and logs, so its reason is said here in the reader's language, and its own words stay under the pointer.
    func problem(isRunning: Bool, other: Bool = false, mac: String) -> Failure? {
        // The installer's words name System Settings in full. Here a button opens it.
        if isHeld { return isWaiting || isRunning ? nil : Failure(.failed, SettingsWords.helperOff, fix: other ? SettingsWords.helperOnThere : SettingsWords.helperOnFirst) }
        if isNotOpen { return notSaved }      // every part is done, and the button opens it
        if let f = failure { let k = f.reason.key; return Failure(.failed, say("Install.\(k)", mac), fix: say("Install.\(k).fix")) }
        if let notSaved { return notSaved }
        return isRunning || isInstalled ? nil : Failure(.unconfirmed, SettingsWords.unconfirmed("install"))
    }
    /// The installer's own words, for the pointer.
    var said: String { failure.map { Text.safe([$0.message, $0.fix].filter { !$0.isEmpty }.joined(separator: " "), max: 400) } ?? "" }
}
extension InstallFailure.Reason: CaseIterable {
    public static let allCases: [Self] = [.newer, .signedOut, .loginItems, .oldMacOS, .space, .inTheWay, .busy, .signature, .unreachable, .noAnswer, .other]
    /// Every reason has a line and a way on in every language. Login Items has its own, with a button.
    var key: String { switch self { case .newer: "newer"; case .signedOut: "signedOut"; case .oldMacOS: "oldMacOS"; case .space: "space"; case .inTheWay: "inTheWay"; case .busy: "busy"; case .signature: "signature"; case .unreachable: "unreachable"; case .noAnswer: "noAnswer"; case .loginItems, .other: "other" } }
}
