import AppKit
import SwiftUI
import Testing
import HelperCore
@testable import AppUI

/// What a person saw go wrong in Settings, the set-up and the menu, held in place.
@Suite(.serialized) @MainActor struct SettingsPolishTests {
    private let now = Date()

    // MARK: Nothing pressed is lost
    /// A second press while the helper still answers the first was dropped, so a switch pressed twice stayed on. Now it goes next, one at a time, and the last one holds.
    @Test func aPressBeforeTheAnswerGoesNext() async throws {
        let sent = OnItsWay<Int>(); var asked: [Int] = [], open = 0, most = 0
        func send(_ v: Int) async -> Bool { open += 1; most = max(most, open); asked.append(v); try? await Task.sleep(for: .milliseconds(20)); open -= 1; return true }
        let work = try #require(sent.pick(1, now: 0, send)); await Task.yield()
        #expect(sent.wanted == 1 && sent.pick(1, now: 0, send) == nil && sent.pick(2, now: 0, send) == nil && sent.pick(3, now: 0, send) == nil && sent.wanted == 3)
        await work.value; #expect(asked == [1, 3] && most == 1 && sent.wanted == nil)
        #expect(sent.pick(0, now: 0, send) == nil && sent.wanted == nil)      // what already is asks nothing
        let no = try #require(sent.pick(5, now: 0) { _ in false }); await no.value; #expect(sent.wanted == nil)      // refused: what the helper has is shown again
        let back = try #require(sent.pick(1, now: 0, send)); await Task.yield(); sent.pick(0, now: 0, send); await back.value; #expect(asked == [1, 3, 1, 0])
    }
    /// The graph in an open account is not the card "Graphs" at the top of the same page.
    @Test func theTwoGraphsOfTheMenuPageHaveTwoNames() { #expect(MenuLayout.openGraph != SettingsWords.graphs && !MenuLayout.openGraph.isEmpty && !MenuLayout.openGraph.hasSuffix(".")) }

    // MARK: Two texts never share a place
    /// The row "History" and a count are two things, so one replaces the other. A count rolls into a count.
    @Test func onlyCountsRoll() {
        var h = PanelPicture.History(chats: nil, saved: ""); #expect(h.isNamed && h.line == PanelWords.history)
        h.chats = "12 chats today"; #expect(!h.isNamed); h.chats = nil; h.working = "3 working"; #expect(!h.isNamed)
    }
    /// Pictures of the card while the helper comes back: at no moment is there more ink where the words are than in the fuller of the two.
    @Test func theWordsOfTheWokenHelperNeverLieOnTheOldOnes() async throws {
        let s = PanelPreview.helperDown.store; s.settle(); let a = try #require(s.picture.alert); var b = a; b.title = PanelWords.helperBack; b.lines = []; b.button = ""
        let turn = Turn(), h = NSHostingView(rootView: Card(store: s, before: a, after: b, turn: turn)), w = NSWindow(contentRect: .init(x: -20000, y: -20000, width: 360, height: 140), styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentView = h; w.orderFrontRegardless(); defer { w.close() }; try await Task.sleep(for: .milliseconds(400))
        func ink() -> Double { let r = h.bitmapImageRepForCachingDisplay(in: h.bounds)!; h.cacheDisplay(in: h.bounds, to: r); var n = 0.0; let k = r.pixelsWide / 360
            for y in stride(from: 0, to: r.pixelsHigh, by: 2) { for x in stride(from: 14 * k, to: 230 * k, by: 2) { n += Double(1 - (r.colorAt(x: x, y: y)?.usingColorSpace(.deviceGray)?.whiteComponent ?? 1)) } }; return n }
        let before = ink(); Motion.run(Motion.move) { turn.isBack = true }; var most = 0.0
        for _ in 0..<12 { try await Task.sleep(for: .milliseconds(25)); most = max(most, ink()) }
        let after = ink(); #expect(most <= max(before, after) * 1.08, "\(before) \(most) \(after)")
    }
    @Observable final class Turn { var isBack = false }
    private struct Card: View { let store: PanelStore, before, after: PanelPicture.Alert, turn: Turn; var body: some View { PanelHelperCard(store: store, alert: turn.isBack ? after : before, isBack: turn.isBack).frame(width: 360, height: 140).background(.white).environment(\.colorScheme, .light) } }

    // MARK: Good news makes no room for itself
    @Test func goodNewsIsThereFromTheFirstFrameOrWaits() {
        let d = UserDefaults(suiteName: "polish.\(UUID().uuidString)")!; #expect(GoodNewsDesk(defaults: d).take() == nil)
        let s = PanelPreview.helperDown.store; s.settle(); s.whenGladdened {}; #expect(s.news == nil)
    }

    // MARK: Words of time and state
    @Test func theNextSaveIsSaidAsAPersonSaysIt() throws {
        let c = Calendar.current, noon = try #require(c.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 12)))
        func at(_ day: Int, _ h: Int) -> Date { c.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h))! }
        let clock = Figures.clock(at(28, 0)); #expect(When.inWords(at(27, 18), now: noon) == say("Time.today", Figures.clock(at(27, 18)))); #expect(When.inWords(at(28, 0), now: noon) == say("Time.tomorrow", clock))
        #expect(When.inWords(at(30, 0), now: noon).contains("Wednesday") && !When.inWords(at(30, 0), now: noon).contains("Wed "))
    }
    @Test func aPriceSaysIfItHasBegun() throws {
        func price(_ day: String) throws -> ModelPrice { let d = try #require(Day(day)); return ModelPrice(from: d, rates: .init(1, 2), source: "x", checked: d) }
        let day = try Date("2026-12-27", strategy: .iso8601.year().month().day()); #expect(try PriceSaid.hasBegun(price("2026-12-27"), day.addingTimeInterval(60)) && !PriceSaid.hasBegun(price("2026-12-28"), day.addingTimeInterval(60)))
    }
    @Test func websitesWaitForTheAdministratorsYes() { #expect(ChosenCards.waits(.object(["setting": "ask"])) && !ChosenCards.waits(.object(["setting": "ours"])) && !ChosenCards.waits(.object([:]))) }
    @Test func theHeaderOfHistorySaysWhatComesNext() {
        let next = now.addingTimeInterval(3600), base: [String: JSONValue] = ["state": "checked", "on": true, "lastChecked": Wire.value(now), "counts": .object(["items": 4812])]
        let with = CopiesState(.object(base.merging(["next": Wire.value(next)]) { $1 })); #expect(with.detail.contains(SettingsWords.nextCopy(When.at(next))) && !with.detail.contains("4,812")); #expect(CopiesState(.object(base)).detail.contains("4,812"))
    }

    // MARK: What cannot be used is not offered
    /// A place without room says how much it has and how much is needed, and only the one already chosen can still be pressed.
    @Test func aFullPlaceIsShutAndSaysWhy() {
        var s = Spot(value: "/x", kind: .internal, title: nil, drive: nil, medium: nil, free: 20_000_000_000, floor: 15_000_000_000)
        #expect(s.isSmall(for: 6_000_000_000) && !s.isSmall(for: 4_000_000_000) && s.room == 5_000_000_000); s.free = 1; #expect(s.room == 0); s.free = nil; #expect(s.room == nil && !s.isSmall(for: 9))
        let t = SetupWord.smallOf(5_000_000_000, 6_000_000_000); #expect(t.contains(Figures.bytes(Int64(5_000_000_000))) && t.contains(Figures.bytes(Int64(6_000_000_000))))
    }
    /// One caution for all Macs that cannot open the NAS, not one on each line.
    @Test func macsThatCannotOpenThePlaceShareOneLine() {
        let one = SetupWord.unreached(["Air"], "UNAS"), two = SetupWord.unreached(["Air", "mini"], "UNAS"); #expect(one != two && two.contains("Air") && two.contains("mini") && two.contains("UNAS") && !two.contains("Setup."))
    }
    /// The one thing a note still needs stands on the iCloud line with the Mac's name, and not beside a Mac that seems to answer.
    @Test func whatICloudStatusNeedsIsSaidOnce() {
        func r(_ s: MailboxReport.State, _ m: MailboxReport.Mac.State) -> MailboxReport { MailboxReport(on: s != .off, state: s, everyMac: true, wrote: nil, macs: [.init(id: "air", title: "Air", state: m, seen: nil)]) }
        #expect(ConnectWords.lacksKey(r(.ready, .needsKey))?.contains("Air") == true && ConnectWords.lacksKey(r(.ready, .ready)) == nil && ConnectWords.lacksKey(r(.noDrive, .needsKey)) == nil && ConnectWords.lacksKey(r(.off, .needsKey)) == nil)
    }
    /// The country and the time are on the page. The address is in the tooltip.
    @Test func noAddressStandsOnThePage() {
        let t = VPNSaid.exit(SettingsPreview.vpn), at = SettingsPreview.vpn["exit"]?.words("address", max: 45); #expect(at != nil && !t.contains(at!))
    }

    // MARK: One face from the icon to the last page
    /// The face of the set-up is the mark of the icon: ink from edge to edge with two eyes left out of it, whatever its size.
    @Test func theFaceOfTheSetUpIsTheMark() throws {
        func ink(_ solid: Bool) throws -> (whole: Double, eye: CGFloat) {
            let i = try #require(FaceView.picture(.rest, full: 0, size: .init(width: 72, height: 52), scale: 2, ink: .black, part: .lid, isSolid: solid)), r = NSBitmapImageRep(cgImage: i); var n = 0.0
            for y in 0..<i.height { for x in 0..<i.width { n += Double(r.colorAt(x: x, y: y)?.alphaComponent ?? 0) } }
            let k = 8.0, eye = r.colorAt(x: Int((8.5 + 0.5 - 2.34) * k), y: Int((8.5 - FaceView.top) * k))?.alphaComponent ?? 1; return (n / Double(i.width * i.height), eye)
        }
        let mark = try ink(true), lines = try ink(false); #expect(mark.whole > 3 * lines.whole && mark.eye < 0.05 && lines.eye > 0.95, "\(mark) \(lines)")
    }

    // MARK: The menu bar page
    /// The choices are as wide with a short menu beside them as with a long one: only the window decides.
    @Test func theChoicesNeverMoveWithTheMenu() async throws {
        var wide: [CGFloat] = []
        for p in [PanelPreview.busy, .byAccount] {
            let h = NSHostingController(rootView: SettingsRoot(store: SettingsStore(model: p.store.model, preview: .ready), navigator: SettingsNavigator(tab: .menubar))); h.sizingOptions = []
            let w = NSWindow(contentViewController: h); w.isReleasedWhenClosed = false; w.setContentSize(.init(width: 1100, height: 680)); w.setFrameOrigin(.init(x: -20000, y: -20000)); w.orderFrontRegardless(); defer { w.close() }
            try await Task.sleep(for: .milliseconds(900)); func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
            wide.append(try #require(all(w.contentView!).filter { $0.frame.width >= 400 }.map(\.frame.width).min()))
        }
        #expect(wide.count == 2 && abs(wide[0] - wide[1]) < 0.5, "\(wide)")
    }
}
