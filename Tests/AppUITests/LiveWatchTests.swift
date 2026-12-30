import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// The real loop of the window that shows live readings, against a helper on a socket that answers when there is something new.
@MainActor @Suite(.serialized) struct LiveWatchTests {
    private final class Source: @unchecked Sendable {
        private let l = NSLock(); private var w = LiveWindow(mac: "pro"), asked: [Request] = [], down = false
        var isDown: Bool { get { l.withLock { down } } set { l.withLock { down = newValue } } }
        var asks: [Request] { l.withLock { asked } }
        func answer(_ r: Request) -> Answer {
            guard r.verb == "live" else { return Answer(req: r.id) }
            l.withLock { asked.append(r) }
            if isDown { return Answer(req: r.id, outcome: .notDone, error: Failure(.peerDown, "Away", retry: "safe")) }
            let after = r.args["after"]?.double
            if after != nil { usleep(400_000) }          // the next reading is due
            return l.withLock {
                w.add(LivePoint(at: Date(), cpu: Double(asked.count), memory: 5, gpu: nil, working: 1)); w.every = 2
                return Answer(req: r.id, data: Wire.value(w.since(after, now: Date().timeIntervalSince1970)))
            }
        }
    }
    private func soon(_ f: () -> Bool) async throws -> Bool { for _ in 0..<1000 where !f() { try await Task.sleep(for: .milliseconds(20)) }; return f() }

    @Test func eachReadingIsInTheWindowAtOnceAndAClosedWindowAsksNoMore() async throws {
        let source = Source(), path = NSTemporaryDirectory() + "lw\(getpid()).s", server = try TinyHelper(path) { source.answer($0) }; defer { server.stop() }
        let mac = try #require(DashPreview.macLive.store.macs.macs.first { $0.isMe })
        let m = AppModel(socket: path), s = DashStore(model: m, part: .compare); s.seen(true)
        let w = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 60, height: 40), styleMask: .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: LiveWatch(store: s, macs: [mac], part: .compare)); w.orderFrontRegardless(); defer { w.close() }

        #expect(try await soon { m.liveWindows["pro"]?.points.isEmpty == false }); #expect(source.asks.first?.args == ["wait": false])
        var late: [Double] = [], cursor = m.liveWindows["pro"]?.cursor
        for _ in 0..<5 {
            #expect(try await soon { m.liveWindows["pro"]?.cursor != cursor }); cursor = m.liveWindows["pro"]?.cursor
            late.append(Date().timeIntervalSince1970 - (cursor ?? 0))
        }
        print("from the reading to the window, seconds:", late.map { ($0 * 1000).rounded() / 1000 })
        #expect(late.sorted()[2] < 1 && source.asks.dropFirst().allSatisfy { $0.args["wait"] == true && $0.args["after"] != nil })
        #expect((m.liveWindows["pro"]?.points.count ?? 0) >= 6)

        source.isDown = true
        #expect(try await soon { m.liveWindows["pro"]?.stale == true }); #expect((m.liveWindows["pro"]?.points.count ?? 0) >= 6)
        source.isDown = false
        #expect(try await soon { m.liveWindows["pro"]?.stale == false })

        s.seen(false)          // covered or closed
        #expect(try await soon { m.liveWindows["pro"]?.stale == true })
        try await Task.sleep(for: .seconds(1)); let n = source.asks.count
        try await Task.sleep(for: .seconds(2)); #expect(source.asks.count == n)
    }
}
