import AppKit
import SwiftUI
import Testing
@testable import AppUI
@testable import HelperCore

/// How long a click in History holds the main thread, with 90 days of made-up chats.
@MainActor @Suite(.serialized) struct HistorySpeedTests {
    /// Asks the main thread every few milliseconds, from outside, whether it is free.
    final class Watch: @unchecked Sendable {
        private let lock = NSLock(), timer = DispatchSource.makeTimerSource(queue: .init(label: "watch", qos: .userInteractive)); private var out = false, longest = 0.0, busy = 0.0, free = 0.0
        init() {
            timer.schedule(deadline: .now(), repeating: .milliseconds(3)); timer.setEventHandler { [self] in
                lock.lock(); guard !out else { return lock.unlock() }; out = true; lock.unlock(); let t = CACurrentMediaTime()
                DispatchQueue.main.async { [self] in let now = CACurrentMediaTime(), d = now - t; lock.lock(); out = false; if d > longest { longest = d }; if d > 0.008 { busy += d; free = now }; lock.unlock() }
            }; timer.resume()
        }
        func clear() { lock.lock(); longest = 0; busy = 0; free = CACurrentMediaTime(); lock.unlock() }
        var got: (longest: Double, busy: Double, quiet: Double) { lock.lock(); defer { lock.unlock() }; return (longest, busy, CACurrentMediaTime() - free) }
        func stop() { timer.cancel() }
    }
    static func live(_ n: Int, page: Int?) -> (DashStore, [RunFact], Date) {
        let model = AppModel(socket: ""), now = Date(); model.fleet = DashPreview.fleet(now, trouble: false); model.connection = .live
        let s = DashStore(model: model, part: .chats, defaults: nil); s.clock = { now }; let all = ChatPreview.facts(now, count: n, days: 88)
        s.reads.fill(now); ChatPreview.fill(projects: s.chats.reads, all, now); var q = ChatQuery(); q.span = .quarter
        fill(s, q, all, now, page); s.narrow { $0.span = .quarter }; s.visible(true); return (s, all, now)
    }
    static func fill(_ s: DashStore, _ q: ChatQuery, _ all: [RunFact], _ now: Date, _ page: Int?) {
        ChatPreview.fill(s.chats.reads, q, all, now)
        if let page { let f = ChatPreview.matching(all, q, now); if f.count > page { s.chats.reads.keep(RunFactPage(runs: Array(f.prefix(page)), next: "n", total: f.count + 1, coverage: ChatPreview.coverage(now), titles: ChatPreview.titles(all)), for: q, now: now) } }
    }
    /// 90 days with 3000 chats, of which the newest 200 are listed, as after opening the page, and then all of them. Printed, because a busy Mac makes any limit wrong now and then; the limit here only finds what is many times too slow.
    @Test(arguments: [200, nil] as [Int?]) func aClickIsAnsweredAtOnce(_ page: Int?) async throws {
        let (s, all, now) = Self.live(3000, page: page), w = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 1180, height: 760), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; let host = NSHostingView(rootView: ChatsPage(store: s)); host.sizingOptions = []; w.contentView = host; w.orderFrontRegardless(); w.setContentSize(.init(width: 1180, height: 760)); defer { w.close() }
        let watch = Watch(); defer { watch.stop() }; let c = s.chats
        func still(_ least: Double = 0.25) async throws { for _ in 0..<400 { try await Task.sleep(for: .milliseconds(20)); if watch.got.quiet > least { return } } }
        try await still(1)
        var lines: [String] = [], held: [Double] = []
        func press(_ name: String, _ act: () -> Void) async throws {
            var best = (Double.infinity, 0.0, 0.0, 0.0), done = 0.0; try await still(); watch.clear(); let t = CACurrentMediaTime(); act(); let a = CACurrentMediaTime() - t; host.layoutSubtreeIfNeeded(); let b = CACurrentMediaTime() - t; await Task.yield(); try await still(); let g = watch.got; done = CACurrentMediaTime() - t - g.quiet; best = (g.longest, a, b, g.busy)
            held.append(best.0); lines.append("SPEED \(page ?? 0) \(name.padding(toLength: 22, withPad: " ", startingAt: 0)) longest \(Int(best.0 * 1000)) ms, work \(Int(best.1 * 1000)), first picture \(Int(best.2 * 1000)), busy in all \(Int(best.3 * 1000)), done \(Int(done * 1000)), rows \(c.rows.count)")
        }
        var q = ChatQuery(); q.span = .quarter; var week = ChatQuery(); week.span = .week; Self.fill(s, week, all, now, page)
        func with(_ f: ChatField, _ v: String) -> ChatQuery { var x = q; x.only[f] = v; return x }
        for x in [with(.project, "Website"), with(.model, "claude-opus-5-5")] { Self.fill(s, x, all, now, page) }; try await still()
        for turn in 1...2 {
            let ids = c.rows.filter { $0.fold.isEmpty && !$0.isSub }.prefix(12).map(\.id)
            try await press("\(turn) open a chat") { c.choose(rows: [ids[2]]) }
            try await press("\(turn) another chat") { c.choose(rows: [ids[5]]) }
            try await press("\(turn) close it") { s.closeChat() }
            try await press("\(turn) project") { c.only(.project, "Website") }
            try await press("\(turn) all projects") { c.only(.project, nil) }
            try await press("\(turn) model") { c.only(.model, "claude-opus-5-5") }
            try await press("\(turn) any model") { c.only(.model, nil) }
            try await press("\(turn) stop, waits") { c.only(.stop, "finished") }
            try await press("\(turn) its answer") { Self.fill(s, with(.stop, "finished"), all, now, page); s.draw() }
            try await press("\(turn) any stop") { c.only(.stop, nil) }
            try await press("\(turn) a week") { c.span(.week) }
            try await press("\(turn) 90 days") { c.span(.quarter) }
            try await press("\(turn) the same again") { s.draw() }
        }
        print(lines.joined(separator: "\n"))
        #expect(c.rows.count > 100 && held.sorted()[held.count / 2] < 1)
    }
    /// What was clicked says so at once, and the rows of before stand there until the answer is here. The table is one and the same all the while: to make it anew is what held the window.
    @Test func theListStaysUntilTheAnswerIsHere() async throws {
        let (s, all, now) = Self.live(600, page: 200), w = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 1180, height: 760), styleMask: [.titled, .resizable], backing: .buffered, defer: false), c = s.chats
        w.isReleasedWhenClosed = false; let host = NSHostingView(rootView: ChatsPage(store: s)); host.sizingOptions = []; w.contentView = host; w.orderFrontRegardless(); w.setContentSize(.init(width: 1180, height: 760)); defer { w.close() }
        func find(_ v: NSView) -> NSTableView? { (v as? NSTableView) ?? v.subviews.lazy.compactMap(find).first }
        func soon(_ f: () -> Bool) async throws -> Bool { for _ in 0..<200 { host.layoutSubtreeIfNeeded(); if f() { return true }; try await Task.sleep(for: .milliseconds(20)) }; return false }
        func seen(_ t: NSTableView) -> [String] { t.tableColumns.filter { !$0.isHidden }.map(\.title) }
        #expect(try await soon { find(host).map { $0.numberOfRows > 50 && seen($0).count == 7 } ?? false }); let t = try #require(find(host)), wide = seen(t), rows = c.rows.map(\.id)
        c.choose([rows[3]]); #expect(try await soon { seen(t).count < wide.count }); #expect(find(host) === t); s.closeChat(); #expect(try await soon { seen(t) == wide }); #expect(find(host) === t)
        /// The list goes down for the chip of a filter, and never lies over it.
        func top() -> CGFloat { t.enclosingScrollView.map { host.convert($0.bounds, from: $0).minY } ?? 0 }
        let high = top()
        let clip = try #require(t.enclosingScrollView?.contentView); clip.scroll(to: .init(x: clip.bounds.minX, y: 300))
        c.only(.stop, "finished"); #expect(c.menus.first { $0.id == .stop }?.chosen == "finished", "in the next picture"); #expect(c.isWaiting && c.rows.map(\.id) == rows && c.isAnswered)
        s.draw(); host.layoutSubtreeIfNeeded(); #expect(c.isWaiting && c.rows.map(\.id) == rows && c.isHeadOld && find(host) === t)
        try await Task.sleep(for: .milliseconds(10)); s.draw(); try await Task.sleep(for: .milliseconds(30)); host.layoutSubtreeIfNeeded(); #expect(top() > high + 30, "at once, and not after the fade")
        var q = ChatQuery(); q.span = .quarter; q.only[.stop] = "finished"; Self.fill(s, q, all, now, 200); s.draw()
        #expect(try await soon { !c.isWaiting }); #expect(c.rowsOf == q && c.rows.map(\.id) != rows && !c.isHeadOld); #expect(try await soon { clip.bounds.minY < 40 }, "read from its top"); #expect(find(host) === t)
        #expect(top() > high + 30)
        // Asked and refused: what stood there would be the answer to something else.
        c.only(.stop, "error"); #expect(c.isWaiting); await c.read(); #expect(try await soon { !c.isWaiting && c.rows.isEmpty })
    }
}
