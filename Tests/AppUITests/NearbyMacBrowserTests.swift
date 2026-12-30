import Network
import Synchronization
import Testing
import dnssd
@testable import AppUI

@MainActor @Suite struct NearbyMacBrowserTests {
    /// Holds old callbacks on purpose, including after cancellation. Never opens a browser.
    @MainActor private final class Source {
        var updates: [NearbyMacBrowser.Receive] = []
        nonisolated let stops = Mutex(0)
        var cancellations: Int { stops.withLock { $0 } }
        func open(_ update: @escaping NearbyMacBrowser.Receive) -> @Sendable () -> Void {
            updates.append(update)
            return { [self] in stops.withLock { $0 += 1 } }
        }
    }

    private func service(_ name: String, type: String = "_mah-pair._tcp", domain: String = "local.") -> NWEndpoint {
        .service(name: name, type: type, domain: domain, interface: nil)
    }
    private var denied: NWError { .dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied)) }

    @Test func browsingOnlyStartsOnRequestAndStopsOnce() throws {
        let source = Source(), model = NearbyMacBrowser(browse: source.open)
        model.ownName = "Session-A"
        #expect(source.updates.isEmpty && !model.searching && !model.denied && !model.failed)
        model.start()
        model.start()
        #expect(model.searching && source.updates.count == 1)
        let update = try #require(source.updates.first)
        update(.results([service("Session-A"), service("Session-B")]))
        #expect(model.peers.map(\.label) == ["Session-B"])
        model.stop()
        model.stop()
        #expect(source.cancellations == 1 && !model.searching && model.peers.isEmpty)
        update(.state(.ready))
        update(.results([service("late")]))
        #expect(!model.searching && model.peers.isEmpty)
    }

    @Test func resultsReplaceTheListAndFollowTheListenersActualName() throws {
        let source = Source(), model = NearbyMacBrowser(browse: source.open)
        model.start()
        let update = try #require(source.updates.first), a = service("A1"), b = service("B2")
        let otherLink = service("a1", type: "_MAH-PAIR._TCP.", domain: "LOCAL")
        update(.results([b, otherLink, a, b]))
        #expect(model.peers.map(\.id) == ["a1", "b2"])
        #expect(model.peers.map(\.endpoint) == [a, b])
        update(.results([a, otherLink, b]))
        #expect(model.peers.map(\.endpoint) == [a, b])
        model.ownName = "a1"
        #expect(model.peers.map(\.endpoint) == [b])
        model.ownName = "B2"
        #expect(model.peers.map(\.endpoint) == [a])
        update(.results([otherLink]))
        #expect(model.peers.map(\.endpoint) == [otherLink])
        update(.results([]))
        #expect(model.peers.isEmpty && model.searching)
    }

    @Test func rejectsOtherServicesAndUnsafeNames() throws {
        let source = Source(), model = NearbyMacBrowser(browse: source.open)
        model.start()
        let update = try #require(source.updates.first), valid = service("D74A")
        update(.results([
            .unix(path: "/synthetic"), service("ssh", type: "_ssh._tcp"),
            service("other", domain: "example.org."), service(""), service("  "),
            service("A\nB"), service("A\u{202E}B"), service(String(repeating: "a", count: 64)), valid
        ]))
        #expect(model.peers.map(\.endpoint) == [valid])
    }

    @Test func policyDenialCanRecoverOrBeRetried() throws {
        let source = Source(), model = NearbyMacBrowser(browse: source.open)
        model.start()
        let update = try #require(source.updates.first)
        update(.results([service("A")]))
        update(.state(.waiting(denied)))
        update(.results([service("B")]))
        #expect(model.denied && !model.failed && !model.searching && model.peers.isEmpty)
        update(.state(.ready))
        update(.results([service("C")]))
        #expect(model.searching && !model.denied && model.peers.map(\.label) == ["C"])
        update(.state(.failed(denied)))
        update(.state(.cancelled))
        #expect(model.denied && !model.failed && model.peers.isEmpty && source.cancellations == 1)
        model.start()
        #expect(model.searching && !model.denied && source.updates.count == 2)
    }

    @Test func retryIgnoresOldCallbacksAndReleasesTheLastBrowser() throws {
        let source = Source()
        var model: NearbyMacBrowser? = NearbyMacBrowser(browse: source.open)
        model?.start()
        let old = try #require(source.updates.first)
        old(.state(.waiting(.posix(.ENETDOWN))))
        #expect(model?.failed == true && model?.denied == false)
        model?.start()
        let latest = try #require(source.updates.dropFirst().first)
        latest(.results([service("new")]))
        old(.state(.failed(denied)))
        old(.results([service("old")]))
        old(.state(.cancelled))
        #expect(model?.searching == true && model?.peers.map(\.label) == ["new"])
        #expect(source.cancellations == 1)
        model = nil
        #expect(source.cancellations == 2)
    }

    @Test func failureDuringStartReleasesTheSearchAndKeepsTheError() {
        let source = Source()
        let model = NearbyMacBrowser { update in
            let end = source.open(update)
            update(.state(.failed(.posix(.ENETDOWN))))
            return end
        }
        model.start()
        #expect(source.cancellations == 1 && model.failed && !model.denied && !model.searching)
        model.stop()
        #expect(source.cancellations == 1 && !model.failed)
    }
}
