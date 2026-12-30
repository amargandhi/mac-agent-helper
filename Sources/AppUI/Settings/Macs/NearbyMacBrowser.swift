import Foundation
import HelperCore
import Network
import Observation
import dnssd

/// Browses only the local pairing service. Its name identifies an advertising session, never a trusted Mac.
@MainActor @Observable final class NearbyMacBrowser {
    struct Peer: Identifiable, Hashable, Sendable {
        let id: String
        let label: String
        let endpoint: NWEndpoint
    }

    private enum Phase { case idle, searching, denied, failed }
    private var phase = Phase.idle
    var searching: Bool { phase == .searching }
    var denied: Bool { phase == .denied }
    var failed: Bool { phase == .failed }

    /// The listener can report its actual service name after the first results arrive.
    var ownName: String?
    private var found: [Peer] = []
    var peers: [Peer] {
        guard let own = ownName?.lowercased() else { return found }
        return found.filter { $0.id != own }
    }

    enum Event: Sendable {
        case state(NWBrowser.State)
        case results([NWEndpoint])
    }
    typealias Receive = @MainActor @Sendable (Event) -> Void
    typealias Browse = @MainActor (@escaping Receive) -> @Sendable () -> Void
    private let browse: Browse
    @ObservationIgnored private var cancel: (@Sendable () -> Void)?
    @ObservationIgnored private var turn = 0

    init() { browse = Self.bonjour }
    init(browse: @escaping Browse) { self.browse = browse }
    deinit { cancel?() }

    func start() {
        guard !searching else { return }
        finish(.searching)
        let current = turn
        let end = browse { [weak self] event in
            guard let self, self.turn == current else { return }
            self.receive(event)
        }
        if current == turn { cancel = end } else { end() }
    }

    func stop() { finish(.idle) }

    private func finish(_ next: Phase) {
        turn &+= 1
        let end = cancel
        cancel = nil
        if !found.isEmpty { found = [] }
        phase = next
        end?()
    }

    private func receive(_ event: Event) {
        switch event {
        case .results(let endpoints):
            guard searching else { return }
            let next = Self.sessions(endpoints)
            if next != found { found = next }
        case .state(let state):
            switch state {
            case .setup: break
            case .ready: phase = .searching
            case .waiting(let error):
                // Network can resume this same search after the owner changes Local Network access.
                if !found.isEmpty { found = [] }
                phase = Self.problem(error)
            case .failed(let error): finish(Self.problem(error))
            case .cancelled: finish(.idle)
            @unknown default: finish(.failed)
            }
        }
    }

    private static func problem(_ error: NWError) -> Phase {
        error == .dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied)) ? .denied : .failed
    }

    private static let service = "_mah-pair._tcp"
    private static func bonjour(_ receive: @escaping Receive) -> @Sendable () -> Void {
        let browser = NWBrowser(for: .bonjour(type: service, domain: "local."), using: .tcp)
        // Serial delivery keeps a removal behind its addition. No polling or per-result tasks.
        browser.stateUpdateHandler = { [weak browser] state in
            MainActor.assumeIsolated {
                receive(.state(state))
                if case .ready = state, let browser { receive(.results(browser.browseResults.map(\.endpoint))) }
            }
        }
        browser.browseResultsChangedHandler = { results, _ in
            MainActor.assumeIsolated { receive(.results(results.map(\.endpoint))) }
        }
        browser.start(queue: .main)
        return { browser.cancel() }
    }

    /// Use the whole result set so departures disappear. A service seen on two links has one row.
    /// Keep the endpoint exactly as returned by Network, including its interface.
    private static func sessions(_ endpoints: [NWEndpoint]) -> [Peer] {
        var byID: [String: (peer: Peer, rank: (Int, String, String, String))] = [:]
        for endpoint in endpoints {
            guard case let .service(name, type, domain, interface) = endpoint,
                  [service, service + "."].contains(type.lowercased()),
                  ["local", "local."].contains(domain.lowercased()),
                  (1...63).contains(name.utf8.count) else { continue }
            let label = Text.safe(name, max: 63)
            guard !label.isEmpty, label == name else { continue }
            let id = name.lowercased(), rank = (interface?.index ?? 0, name, type, domain)
            if let kept = byID[id], kept.rank <= rank { continue }
            byID[id] = (Peer(id: id, label: label, endpoint: endpoint), rank)
        }
        return byID.values.map(\.peer).sorted { $0.id < $1.id }
    }
}
