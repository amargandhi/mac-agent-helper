import AppKit
import SwiftUI
import Testing
@testable import AppUI
import HelperCore

@Suite(.serialized, StillWindows()) @MainActor struct ChatCardWindowTests {
    private enum Sample: CaseIterable { case full, old, child, gaps, files }
    private static let width = ChatsPage.Room(1180, hasSide: true).side
    private static let now = Date(timeIntervalSince1970: 1_798_344_000)
    private static let sha = "abcdeffedcba"

    private static func store(_ sample: Sample, model: AppModel) -> DashStore {
        let s = DashStore(model: model, part: .chats, defaults: nil), chats = s.chats
        s.clock = { now }
        var f = RunFact(mac: "pro", run: "a", provider: .codex, stop: .finished)
        var c = JobCard(id: f.id)
        f.project = "Orchard"
        switch sample {
        case .full:
            f.started = now - 3600; f.ended = now - 60; f.tokens = RunTokens(input: 820, output: 141)
            c.words = RunWords(first: "Check the harvest", last: "All crates counted")
            c.start = .init(at: now - 3600, head: "abcdef123456", branch: "harvest", uncommitted: 0)
            c.changes = .init(at: now, head: sha, uncommitted: 0, files: 3, added: 18, removed: 7)
            c.commits = [.init(sha: "123456abcdef", files: 1, added: 8, removed: 4, paths: ["Apple.swift"]),
                         .init(sha: sha, files: 2, added: 10, removed: 3, paths: ["Pear.swift", "Plum.swift"])]
            c.tests = (1...50).map { .init(id: $0, at: now - Double(51 - $0) * 60, family: .swiftTesting, result: .passed, ran: 37, passed: 37) }
            c.testsInAll = 50; c.testsPassed = 50
            c.rules = [.init(mark: "first", kind: .project, name: "Orchard rules", bytes: 120, at: now - 3600),
                       .init(mark: "second", kind: .skill, name: "Counting", bytes: 85, at: now - 3500)]
        case .old: c.gaps = [.older]
        case .child: f.parent = "main"; c.gaps = [.parentCheckout]
        case .gaps: c.gaps = JobCard.Gap.allCases
        case .files:
            let paths = (1...100).map { "Sources/Orchard/Harvest/Crate-\($0).swift" }
            c.commits = [.init(sha: sha, files: 100, paths: paths)]
        }
        chats.reads.keep(RunFactPage(runs: [f], titles: [f.run: "Count the fruit"]), for: chats.query, now: now)
        chats.reads.keep(words: c.words ?? RunWords(), of: f.id, now: now, card: c)
        chats.choose([f.id])
        return s
    }

    private static func window(_ s: DashStore, _ scheme: ColorScheme) -> NSWindow {
        let size = CGSize(width: width, height: 760)
        let w = NSWindow(contentRect: .init(origin: .init(x: -9000, y: -9000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
        let h = NSHostingView(rootView: ChatSide(store: s, chats: s.chats).environment(\.colorScheme, scheme).environment(\.locale, Language.current.locale))
        h.sizingOptions = []; h.safeAreaRegions = []; w.isReleasedWhenClosed = false; w.contentView = h
        w.orderFrontRegardless(); w.setContentSize(size); h.layoutSubtreeIfNeeded()
        return w
    }

    /// SwiftUI makes its accessibility tree after launch, once a client asks for it.
    /// Do both in the test child only, leaving other suites' NSApplication alone.
    private static func launch() {
        NSApplication.shared.finishLaunching()
        _ = AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    /// Ask only this window. Two chats can have buttons with the very same name.
    private static func elements(_ root: AnyObject) -> [AnyObject] {
        var out: [AnyObject] = []
        // SwiftUI nodes implement the AppKit selectors without declaring protocol conformance.
        for child in root.accessibilityChildren?() ?? [] {
            out.append(child as AnyObject); out += elements(child as AnyObject)
        }
        return out
    }
    private static func words(_ item: AnyObject) -> [String] {
        let value: Any? = item.accessibilityValue?()
        return [item.accessibilityTitle?(), item.accessibilityLabel?(), value as? String].compactMap { $0 }.filter { !$0.isEmpty }
    }
    private static func button(_ w: NSWindow, _ title: String) throws -> AnyObject {
        let buttons = elements(w).filter { $0.accessibilityRole?() == .button || $0.accessibilityRole?() == .link }
        return try #require(buttons.first { words($0).contains { $0.contains(title) } }, "Missing button \(title)")
    }
    private static func layout(_ w: NSWindow) throws -> [String] {
        let h = try #require(w.contentView); h.layoutSubtreeIfNeeded()
        func scroll(_ v: NSView) -> NSScrollView? { (v as? NSScrollView) ?? v.subviews.lazy.compactMap(scroll).first }
        // The window has a fixed size. The document it scrolls can still be too wide.
        let size = try #require(scroll(h)?.documentView?.frame.size)
        try #require(size.height.isFinite && size.height > 0 && size.width > 0 && size.width <= width + 1, "\(size)")
        var all: [String] = []
        for item in elements(w) where item.accessibilityRole?() != .scrollBar {
            let text = words(item); if text.isEmpty { continue }
            let frame = try #require(item.accessibilityFrame?())
            try #require(frame.height.isFinite && frame.width <= width + 1, "\(text) \(frame)")
            all += text
        }
        try #require(all.contains { $0.contains("Count the fruit") })
        return all
    }
    private static func open(_ w: NSWindow, _ title: String) async throws -> [String] {
        let b = try button(w, title)
        try #require(b.accessibilityPerformPress?() == true)
        try await Task.sleep(for: .milliseconds(350))
        return try layout(w)
    }

    /// Language.current is chosen once. Each language gets a fresh process so the headings change too.
    @Test func theSideFitsInEnglish() async {
        await #expect(processExitsWith: .success) { try await ChatCardWindowTests.check("en-GB") }
    }
    @Test func theSideFitsInChinese() async {
        await #expect(processExitsWith: .success) { try await ChatCardWindowTests.check("zh-Hans") }
    }
    @Test func theSideFitsInJapanese() async {
        await #expect(processExitsWith: .success) { try await ChatCardWindowTests.check("ja") }
    }
    private static func check(_ code: String) async throws {
        setenv("AGENTHELPER_LANGUAGE", code, 1)
        try #require(Language.current.code == code)
        launch()
        let fleet = FleetSnapshot(me: "pro", macs: [], accounts: [], needs: [], events: [])
        let headings = [say("Job.changes"), say("Job.commits"), say("Job.tests"), say("Job.rules")]
        for scheme in [ColorScheme.light, .dark] { for sample in Sample.allCases {
            let s = store(sample, model: AppModel(previewFleet: fleet, series: [:]))
            let c = try #require(s.chats.card), w = window(s, scheme)
            defer { w.close() }
            try await Task.sleep(for: .milliseconds(80))
            let all = try layout(w)
            for gap in c.gaps { try #require(all.contains(say("Job.gap.\(gap.rawValue)")), "\(sample) \(gap)") }
            switch sample {
            case .full:
                for title in headings { try #require(all.contains(title), "\(title)") }
                try #require(all.contains { $0.contains("Counting") })
                let last = try #require(c.tests.last), shown = try await open(w, CardWords.summary(c, last))
                for t in c.tests { try #require(shown.contains(CardWords.test(t)), "Test \(t.id)") }
            case .old, .child, .gaps:
                try #require(Set(all).isDisjoint(with: headings))
                try #require(!all.contains { $0.contains("0") || $0.contains(say("Job.noFiles")) }, "\(all)")
                if sample == .child { try #require(all.contains(ChatWords.showParent)) }
            case .files:
                let first = try await open(w, sha)
                try #require(first.contains(say("Job.page", 1, 2)))
                let second = try await open(w, DashWords.forward)
                try #require(second.contains(say("Job.page", 2, 2)))
                let paths = try #require(c.commits.first?.paths)
                for (i, path) in paths.enumerated() {
                    let name = SettingsWords.quote(path)
                    try #require(first.contains(name) == (i < 50) && second.contains(name) == (i >= 50), "\(name)")
                }
            }
        } }
    }

    @Test func nothingMovesWhileTheChatIsLeftAlone() async {
        await #expect(processExitsWith: .success) { try await ChatCardWindowTests.checkStill() }
    }
    private static func checkStill() async throws {
        launch()
        let fleet = FleetSnapshot(me: "pro", macs: [], accounts: [], needs: [], events: [])
        let s = Self.store(.full, model: AppModel(previewFleet: fleet, series: [:])), w = Self.window(s, .light)
        defer { w.close() }
        let h = try #require(w.contentView)
        func picture() throws -> Data {
            h.layoutSubtreeIfNeeded()
            let b = try #require(h.bitmapImageRepForCachingDisplay(in: h.bounds))
            h.cacheDisplay(in: h.bounds, to: b)
            return try #require(b.representation(using: .png, properties: [:]))
        }
        try await Task.sleep(for: .milliseconds(500))
        let words = try Self.layout(w); try #require(words.contains(say("Job.commits")))
        let before = try picture()
        try await Task.sleep(for: .milliseconds(173))
        let after = try picture()
        try #require(before == after)
    }
}

/// macOS opens and closes a window with a title bar in an animation of its own. It holds one of the 64 threads that the shared queues have until it has ended, and while the display sleeps it never ends: after the 64th window no test got an answer from its helper any more, and a run of all tests one after the other stood still.
/// The traits of all tests are made before the first test begins, whichever tests are asked for, so this one holds for the whole test program.
struct StillWindows: SuiteTrait {
    init() { Self.once }
    private static let once: Void = UserDefaults.standard.register(defaults: ["NSAutomaticWindowAnimationsEnabled": false])
}
@Suite @MainActor struct StillWindowsTests {
    /// All tests together open far more windows than there are threads.
    @Test func manyWindowsLeaveTheSharedQueuesFree() async {
        _ = NSApplication.shared
        for i in 0..<70 {
            let w = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false); w.isReleasedWhenClosed = false
            w.contentView = NSView(); w.orderFrontRegardless(); try? await Task.sleep(for: .milliseconds(10)); if i % 2 == 0 { w.close() } else { w.orderOut(nil) }
        }
        let answers = AsyncStream<Bool> { c in
            DispatchQueue.global(qos: .userInitiated).async { c.yield(true); c.finish() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { c.yield(false); c.finish() }
        }
        var first: Bool?; for await a in answers where first == nil { first = a }
        #expect(first == true, "the shared queues have no thread left")
    }
}
