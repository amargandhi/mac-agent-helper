import AppKit
import Foundation
import SwiftUI
import Testing
@testable import AppUI
@testable import HelperCore

/// What was mended in History and Reviews: a list by days, alike chats in one row, names, columns that fit, chips that are whole.
@MainActor @Suite(.serialized) struct HistoryMendTests {      // one name at a time is open for writing
    private let now = Date(timeIntervalSince1970: 1_798_300_000)
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return c }
    private func line(_ id: String, _ title: String, _ hours: Double, project: String? = "P", stop: RunStop = .open, tokens: Int? = 1000, names: ChatLine.Names = .init()) -> ChatLine {
        var f = RunFact(mac: "pro", run: id, provider: .codex); f.lastRequest = now.addingTimeInterval(-hours * 3600); f.project = project; f.app = "Codex exec"; f.stop = stop; f.tokens = tokens.map { RunTokens(input: $0) }
        return ChatLine(f, title: title, names: names, now: now)
    }

    // MARK: The list

    @Test func aDayStandsOverItsChats() {
        let all = [line("a", "One two three", 1), line("b", "Four five six", 2), line("c", "Seven eight nine", 26), line("d", "Ten eleven twelve", 80)], d = ChatRows().days(all, now: now, utc)
        #expect(d.map { $0.rows.map(\.id) } == [["pro/a", "pro/b"], ["pro/c"], ["pro/d"]] && Set(d.map(\.title)).count == 3)
        #expect(d[0].note.contains(ChatWords.chats(2)) && d[0].note.contains(PanelWords.tokens(2000)) && d.map(\.id) == d.map(\.id).sorted(by: >))
        // Half of a day is no whole day, so its sum is not told.
        var part = ChatRows(); part.isWhole = false; #expect(part.days(all, now: now, utc).last?.note == "" && part.days(all, now: now, utc)[0].note != "")
        var other = ChatRows(); other.key = .tokens; #expect(other.days(all, now: now, utc).isEmpty)
        var old = ChatRows(); old.isUp = true; #expect(old.days(all, now: now, utc).first?.rows.first?.id == "pro/d")
    }
    @Test func aChatAtWorkStandsFirstAndSaysSo() {
        let n = ChatLine.Names(working: ["pro/w"]), all = [line("a", "One two three", 0.1, names: n), line("w", "Four five six", 0.2, names: n)], d = ChatRows().days(all, now: now, utc)
        #expect(d.first?.rows.map(\.id) == ["pro/w"] && d.first?.title == say("Chats.workingNow") && all[1].mark == .live && all[1].result == say("Dash.working") && all[1].reason == all[1].result && all[0].mark == .open)
    }
    @Test func alikeChatsWithinAnHourAreOneRow() {
        let all = (0..<5).map { line("r\($0)", "You are a reviewer. Look at page \($0)", 1 + Double($0) * 0.5) } + [line("far", "You are a reviewer. Look at page 9", 9), line("other", "Something else here", 1.2), line("p", "You are a reviewer. Look at it", 1.3, project: "Q")]
        var r = ChatRows(); r.folds = []; let one = r(all), rows = r.folded(one)
        let f = rows.first { !$0.fold.isEmpty }; #expect(rows.count == 4 && f?.fold.count == 5 && f?.count == 5000 && f?.title == "You are a reviewer. Look at page…")
        r.folds = [f!.id]; let open = r.folded(one); #expect(open.count == 9 && open.count { $0.isInFold } == 5)
        r.folds = nil; #expect(r.folded(one).count == 8)
        let takes = (0..<3).map { line("t\($0)", "Render take \($0) with titles", 1 + Double($0) * 0.1) }; r.folds = []; #expect(r.folded(takes).map(\.title) == ["Render take…"])
        // Two are no crowd.
        r.folds = []; #expect(r.folded(Array(all.prefix(2))).count == 2)
    }
    @Test func alikeChatsAreToldApartByWhatDiffers() {
        func parts(_ t: [String], named: Set<String> = []) -> [String?] { ChatLine.telling(t.enumerated().map { line("r\($0.offset)", $0.element, 1 + Double($0.offset) * 0.1, names: .init(macs: ["pro": "Pro"], named: named)) }).map(\.part) }
        #expect(parts(["You are a strict reviewer. Look at the overview and grade it", "You are a strict reviewer. Look at the settings window and grade it", "You are a strict reviewer. Look at the timeline"]) == ["Overview and grade it", "Settings window and grade it", "Timeline"])
        // What all of them end with is as little use as what they begin with.
        #expect(parts(["You are a strict reviewer. Look at the overview and grade it", "You are a strict reviewer. Look at the settings window and grade it"]) == ["Overview", "Settings window"])
        // Never in the middle of a word, and a number keeps the word before it.
        #expect(parts(["Check the setup page", "Check the settings page"]) == ["Setup", "Settings"] && parts(["Render take 1 again", "Render take 12 again"]) == ["Take 1", "Take 12"])
        // Without spaces between the words, too.
        #expect(parts(["请严格审查时间线并打分", "请严格审查设置窗口并打分"]) == ["时间线", "设置窗口"])
        // Nothing differs: the time and the Mac.
        let same = parts(["Check the setup page", "Check the setup page"]); #expect(same.allSatisfy { $0?.hasSuffix("Pro") == true } && same[0] != same[1])
        // A name somebody gave is never shortened, and does not decide what the others share.
        #expect(parts(["Look at the overview now", "Mine", "Look at the timeline now"], named: ["r1"]) == ["Overview", nil, "Timeline"])
        #expect(parts(["One thing", "Another thing"]) == [nil, nil])
        // A sign belongs to its number, and two different titles stay different.
        #expect(parts(["Check the value +5", "Check the value -5"]) == ["Value +5", "Value -5"]); #expect(parts(["Check the page: one", "Check the page one"]).allSatisfy { $0 == nil })
    }
    @Test func theCrowdThatIsOpenCanBeRead() {
        let s = DashPreview.crowdOpen.store(at: now), c = s.chats; defer { withExtendedLifetime(s) {} }; let inside = c.rows.filter(\.isInFold); #expect(inside.count == ChatLine.most + 1 && inside.last?.rest ?? 0 >= 12 && inside.dropLast().allSatisfy { $0.part != nil && $0.title.hasPrefix("You are") || !$0.title.hasPrefix("You are") } && Set(inside.compactMap(\.part)).count >= 7)
        #expect(inside.dropLast().allSatisfy { $0.same.isSuperset(of: [.project, .app, .model]) })
        // The end stands on the row above once, and again only where a chat broke or waits.
        let top = c.rows.first { !$0.fold.isEmpty && c.rows.contains { r in r.isInFold } }!; #expect(inside.dropLast().allSatisfy { $0.same.contains(.result) == ($0.result == top.result && ![.bad, .asks].contains($0.mark)) || $0.mark != top.mark })
        // The last row opens the others, and is no chat.
        let more = inside.last!; #expect(more.title == say("Chats.more", more.rest) && c.chats([more.id]).isEmpty); c.choose(rows: [more.id]); #expect(c.rows.filter(\.isInFold).count == ChatLine.most + more.rest && !c.rows.contains { $0.rest > 0 })
    }
    @Test func aModelIsCalledByItsName() { #expect(ChatLine.short("claude-opus-5-5") == "Opus 5.5" && ChatLine.short("claude-20261227") == "claude-20261227" && ChatLine.short("claude-") == "claude-") }
    @Test func whatBrokeInsideIsSeenOnTheOneRow() {
        let all = (0..<4).map { line("r\($0)", "Render the take again \($0)", 1 + Double($0) * 0.1, stop: $0 == 2 ? .error : .finished) }; var r = ChatRows(); r.folds = []
        #expect(r.folded(all).first?.mark == .bad)
    }
    @Test func fortyNearlyTheSameTitlesTakeFewRows() throws {
        let s = DashPreview.crowd.store(at: now), c = s.chats, folds = c.rows.filter { !$0.fold.isEmpty }
        #expect(!c.groups.isEmpty && c.groups.flatMap(\.rows).map(\.id) == c.rows.map(\.id) && folds.reduce(0) { $0 + $1.fold.count } >= 40 && folds.count <= 6)
        // A fold is all its chats, for choosing them and for what is done with them.
        let f = try #require(folds.first); c.choose(rows: [f.id]); #expect(c.chosen == Set(f.fold) && c.chosenRows == [f.id] && c.lines(c.chosen).count == f.fold.count)
        c.unfold(f.id, true); #expect(c.rows.count { $0.isInFold } == min(f.fold.count, ChatLine.most + 1)); c.unfold(f.id, false); #expect(!c.rows.contains { $0.isInFold })
        #expect(c.chats([f.id]) == Set(f.fold))
        // Looked for by a word, each stands for itself.
        s.search = "strict"; #expect(!c.rows.contains { !$0.fold.isEmpty })
    }

    // MARK: The columns

    @Test(arguments: [380, 450, 518, 584, 700, 800, 900, 1000, 1180, 1340, 1720]) func columnsAddUpToWhatIsSeen(_ w: Int) {
        for has in [true, false] { let f = ChatFit(CGFloat(w), hasProjects: has), sum = f.name + f.others + ChatFit.usual(f.count); #expect(sum <= CGFloat(w) && sum > CGFloat(w) - 1.01 && f.name >= 150, "\(w) \(f)") }
    }
    /// Nothing lies over the list: both have room, or the chat has the page.
    @Test func theListAndTheChatShareTheWidth() {
        for w in stride(from: 500, through: 1800, by: 7) { let r = ChatsPage.Room(CGFloat(w), hasSide: true); #expect(r.isPage ? r.side == CGFloat(w) && w < 673 : r.list + r.side + 1 == CGFloat(w) && r.list >= ChatsPage.Room.least, "\(w) \(r)"); #expect(ChatsPage.Room(CGFloat(w), hasSide: false).list == CGFloat(w)) }
        #expect(ChatsPage.Room(1700, hasSide: true).side == 380 && ChatsPage.Room(900, hasSide: true).side == 352)
    }
    /// The heading is never wider than its room. If it were, the window would grow with every layout and never come to rest.
    @Test(arguments: [560, 640, 733, 900, 1100, 1536]) func theHeadingFitsItsRoom(_ w: Int) throws {
        let c = DashPreview.agents.store(at: now).chats, h = NSHostingView(rootView: ChatHead(chats: c, days: try #require(c.days), width: CGFloat(w))); #expect(h.fittingSize.width <= CGFloat(w))
    }
    /// The sidebar goes only where the list would lose its columns, and never because a window is still being built.
    @Test func theSidebarGoesOnlyInANarrowWindow() {
        #expect(!DashboardRoot.needsRoom(0, sidebar: 184) && !DashboardRoot.needsRoom(1180, sidebar: 184) && !DashboardRoot.needsRoom(1180, sidebar: 220) && DashboardRoot.needsRoom(900, sidebar: 184) && DashboardRoot.needsRoom(1100, sidebar: 184))
        // Without it the least window has room for both.
        #expect(!ChatsPage.Room(900, hasSide: true).isPage)
    }
    /// The line under the list names its first cause and how many more there are, and the row that opens says all of them.
    @Test func theFootNamesACause() throws {
        let f = DashPreview.agents.store(at: now).chats.foot, g = try #require(f.gap); #expect(f.notes.count > 2 && g.hasSuffix(say("Chats.more", f.notes.count - 1)) && g.contains("Air"))
    }
    /// In a list under another row, what broke says so when the row above does not say the same.
    @Test func aChildThatEndedInAnotherWaySaysSo() throws {
        var p = try #require(DashPreview.agents.store(at: now).chats.rows.first { $0.fold.isEmpty }), a = p, b = p; p.mark = .used; p.result = "x"; p.reason = "x"; a.mark = .bad; a.result = "y"; b.mark = .used; b.result = "x"
        let u = ChatLine.under(p, [a, b], isWhole: true); #expect(!u[0].same.contains(.result) && u[1].same.contains(.result))
    }
    @Test(arguments: [(900.0, false), (900.0, true), (1180.0, false), (1180.0, true), (1720.0, false)]) func theTableIsAsWideAsItIsSeen(_ width: Double, _ open: Bool) async throws {
        let s = (open ? DashPreview.run : .agents).store, w = NSWindow(contentRect: .init(x: -9000, y: -9000, width: width, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; let host = NSHostingView(rootView: ChatsPage(store: s)); host.sizingOptions = []; w.contentView = host; w.orderFrontRegardless(); w.setContentSize(.init(width: width, height: 700)); defer { w.close() }
        func table(_ v: NSView) -> NSTableView? { (v as? NSTableView) ?? v.subviews.lazy.compactMap(table).first }
        var seen = 0.0, whole = 0.0
        for _ in 0..<60 { try await Task.sleep(for: .milliseconds(50)); host.layoutSubtreeIfNeeded(); guard let t = table(host), let c = t.enclosingScrollView else { continue }
            seen = c.contentView.bounds.width; whole = t.rect(ofColumn: t.numberOfColumns - 1).maxX; if seen > 0, whole <= seen, whole > seen - 24, !c.hasHorizontalScroller { break } }
        #expect(seen > 0 && whole <= seen && whole > seen - 24, "seen \(seen), columns \(whole)")
        // The chosen row has round corners at every size, also after the window has changed.
        for n in [900.0, 1180, 900] { w.setContentSize(.init(width: n, height: 700)); for _ in 0..<20 { try await Task.sleep(for: .milliseconds(25)); host.layoutSubtreeIfNeeded() }; if let t = table(host) { #expect(t.effectiveStyle == .inset) } }
    }

    /// Nothing in the note at the foot takes the keys, and Escape still closes it.
    @Test func escapeClosesTheNoteAtTheFoot() throws {
        final class Box { var isOpen = true }; let b = Box(), w = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false); w.isReleasedWhenClosed = false; defer { w.close() }
        let host = NSHostingView(rootView: Text("x").endsWithEscape(Binding { b.isOpen } set: { b.isOpen = $0 })); w.contentView = host; w.orderFrontRegardless(); host.layoutSubtreeIfNeeded()
        let e = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        #expect(host.performKeyEquivalent(with: e) && !b.isOpen)
    }
    /// The sidebar closes, a chat is closed or the window grows: a column that comes then has its words too.
    @Test func aColumnThatComesLaterIsNotEmpty() async throws {
        let s = DashPreview.agents.store, w = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 700, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; let host = NSHostingView(rootView: ChatsPage(store: s)); host.sizingOptions = []; w.contentView = host; w.orderFrontRegardless(); w.setContentSize(.init(width: 700, height: 600)); defer { w.close() }
        func table(_ v: NSView) -> NSTableView? { (v as? NSTableView) ?? v.subviews.lazy.compactMap(table).first }
        /// How many of the columns have ink in the first rows with a chat.
        func full() -> (has: Int, all: Int) {
            host.layoutSubtreeIfNeeded(); guard let t = table(host), t.numberOfRows > 5 else { return (0, 0) }
            // One without room is hidden: the table stays the same one, and only what is seen counts.
            let there = t.tableColumns.indices.filter { !t.tableColumns[$0].isHidden }, has = there.filter { c in (2..<6).contains { r in
                // Without any screen, as on a build Mac that is locked, nothing new is drawn. There only the columns are counted.
                if NSScreen.screens.isEmpty { return true }
                let box = t.frameOfCell(atColumn: c, row: r).insetBy(dx: 0, dy: 3); guard box.width > 4, let b = t.bitmapImageRepForCachingDisplay(in: box) else { return false }
                t.cacheDisplay(in: box, to: b); var seen: Set<Int> = []
                for x in stride(from: 0, to: b.pixelsWide, by: 2) { for y in stride(from: 0, to: b.pixelsHigh, by: 2) { if let k = b.colorAt(x: x, y: y) { seen.insert(Int(k.alphaComponent * 20) * 100 + Int(k.brightnessComponent * 20)) } } }
                return seen.count > 3
            } }
            return (has.count, there.count)
        }
        func soon(_ n: Int) async throws -> (has: Int, all: Int) { var f = full(); for _ in 0..<60 { if f.all == n, f.has == n { break }; try await Task.sleep(for: .milliseconds(50)); f = full() }; return f }
        /// Every cell stands where its column is: a column that went took its place with it.
        func apart() -> [String] {
            guard let t = table(host) else { return ["no table"] }; var bad: [String] = []
            t.enumerateAvailableRowViews { v, r in guard !v.isGroupRowStyle else { return }; for c in t.tableColumns.indices where !t.tableColumns[c].isHidden { if let cell = t.view(atColumn: c, row: r, makeIfNecessary: false) { let f = t.frameOfCell(atColumn: c, row: r); if abs(cell.frame.minX - f.minX) > 1 { bad.append("row \(r) column \(c)") } } } }; return bad
        }
        let few = try await soon(5); #expect(few == (5, 5)); w.setContentSize(.init(width: 1100, height: 600)); let more = try await soon(7); #expect(more == (7, 7), "\(more)")
        w.setContentSize(.init(width: 700, height: 600)); _ = try await soon(5); w.setContentSize(.init(width: 900, height: 600)); let again = try await soon(6); #expect(again == (6, 6), "\(again)")
        for _ in 0..<30 where !apart().isEmpty { try await Task.sleep(for: .milliseconds(50)) }; #expect(apart().isEmpty)
        // However the window changed, the columns stand in their order, and the list where it was.
        #expect(table(host)?.tableColumns.filter { !$0.isHidden }.map(\.title) == [ChatWords.chat, ChatWords.field(.project), ChatWords.model, ChatWords.tokens, ChatWords.result, ChatWords.when])
        let clip = try #require(table(host)?.enclosingScrollView?.contentView); clip.scroll(to: .init(x: clip.bounds.minX, y: 200)); try await Task.sleep(for: .milliseconds(100)); let was = clip.bounds.minY; let old = table(host); w.makeFirstResponder(old); try await Task.sleep(for: .milliseconds(100)); w.setContentSize(.init(width: 1100, height: 600)); let wide = try await soon(7); #expect(wide == (7, 7) && table(host) === old, "made anew it would hold the window")
        for _ in 0..<40 where w.firstResponder !== table(host) || abs((table(host)?.enclosingScrollView?.contentView.bounds.minY ?? 0) - was) > 40 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(w.firstResponder === table(host))
        #expect(was > 100 && abs((table(host)?.enclosingScrollView?.contentView.bounds.minY ?? 0) - was) < 40)
    }

    // MARK: Projects

    /// One project has one colour: in History, in Tokens and in the panel's graph, whether somebody chose it or not.
    @Test func aProjectHasOneColourEverywhere() throws {
        let t = ProjectTones(), names = ["Website", "Notes", "Film Cutter", "Renders"]; t.learn([("Notes", "purple"), ("Website", nil)]); let web = t["Website"], notes = t["Notes"]
        #expect(notes == ProjectInk.chosen("purple") && web != notes && web != ProjectInk.others)
        // A report brings more names. What had a colour keeps it, and what was chosen is not forgotten.
        func rows(_ n: [String]) -> [UsageRow] { n.map { .init(id: "project/" + $0, title: $0, figures: .init(), share: 0) } }
        let more = t.colours(of: rows(names)); #expect(more["project/Website"] == web && more["project/Notes"] == notes && Set(more.values).count == names.count); t.learn([("Notes", nil)]); #expect(t["Notes"] != ProjectInk.others)
        t.rename("Renders", to: "Films"); #expect(t["Films"] == more["project/Renders"] && t.all["Renders"] == nil)
        t.learn([("Website", "teal")]); #expect(t["Website"] == ProjectInk.chosen("teal")); #expect(t["Never heard of"] == ProjectInk.others && t[""] == ProjectInk.others)
        // The pages of one window look it up in the same place.
        let s = DashPreview.usage.store(at: now); s.pick(group: .project); let rows = (s.usage.rows ?? []).filter { !$0.id.isEmpty }; try #require(!rows.isEmpty); #expect(rows.allSatisfy { $0.ink == s.model.tones[$0.title] && s.chats.colour(of: $0.title) == $0.ink })
        s.model.tones.learn([(rows[0].title, "brown")]); s.draw(); #expect(s.usage.rows?.first { $0.id == rows[0].id }?.ink == ProjectInk.chosen("brown") && s.chats.colour(of: rows[0].title) == ProjectInk.chosen("brown"))
    }
    /// The graph of the panel finds them by the same names.
    @Test func thePanelHasTheColoursOfTheWindow() throws {
        let s = PanelPreview.graphProjects.store, t = s.model.tones, l = try #require(s.picture.graph?.total?.lines).filter { t.all[$0.name] != nil }; #expect(l.count >= 2 && l.allSatisfy { $0.colour == t[$0.name] })
        t.learn([(l[0].name, "brown")]); s.update(animated: false); #expect(s.picture.graph?.total?.lines.first { $0.id == l[0].id }?.colour == ProjectInk.chosen("brown"))
    }
    /// Seven have a colour of their own, those of the front of the list, and the rest wait in grey for somebody to pick one.
    @Test func afterSevenColoursAProjectIsGrey() {
        let c = ProjectInk.colours((0..<21).map { ("Project \($0)", nil) }), own = c.filter { $0.value != ProjectInk.others }
        #expect(own.count == 7 && Set(own.values).count == 7 && Set(own.keys) == Set((0..<7).map { "Project \($0)" }))
        #expect(ProjectInk.colours((0..<21).map { ("Project \($0)", $0 == 20 ? "brown" : nil) })["Project 20"] == ProjectInk.chosen("brown"))
    }
    /// Every one of them is seen on both grounds.
    @Test func theColoursOfProjectsStandOutOnBothGrounds() throws {
        func light(_ c: Color, _ s: ColorScheme) -> Double { var e = EnvironmentValues(); e.colorScheme = s; let r = c.resolve(in: e); return 0.2126 * Double(r.linearRed) + 0.7152 * Double(r.linearGreen) + 0.0722 * Double(r.linearBlue) }
        for s in [ColorScheme.light, .dark] { for i in 0..<7 { for g in [Look.ground, Look.side] { let a = light(ProjectInk.place(i), s), b = light(g, s); #expect((max(a, b) + 0.05) / (min(a, b) + 0.05) >= 3, "\(i) \(s)") } } }
    }

    @Test func aChipIsWholeOrInTheList() {
        let w: [CGFloat] = [100, 90, 80, 120, 60]
        #expect(ChipRoom.shown(w, room: 600, more: 70, always: false) == [0, 1, 2, 3, 4])
        let some = ChipRoom.shown(w, room: 300, more: 70, always: false); #expect(some == [0, 1] && some.reduce(0) { $0 + w[$1] + ChipRoom.gap } + 76 <= 300)
        // The one that is chosen is always seen.
        let chosen = ChipRoom.shown(w, keep: [3], room: 330, more: 70, always: false); #expect(chosen.contains(3) && chosen.reduce(0) { $0 + w[$1] + ChipRoom.gap } + 76 <= 330)
        #expect(ChipRoom.shown([], room: 300, more: 70, always: true) == [])
    }
    @Test func realProjectsComeFirstInTheRow() {
        let chips: [CGFloat] = [130, 128, 110, 104]; func row(_ room: CGFloat, keep: [Int] = [], needsNone: Bool = false) -> ChipRoom.Row { ChipRoom.row(4, keep: keep, room: room, more: 80, always: false, none: 118, needsNone: needsNone, lead: { $0 ? 45 : 95 }, chip: { chips[$0] - ($1 ? 40 : 0) }) }
        // With room for all of it, all of it.
        #expect(row(760) == .init(shown: [0, 1, 2, 3], isShort: false, hasNone: true))
        // The chats without a project never take the place of one.
        let less = row(560); #expect(!less.hasNone && less.shown == [0, 1] && !less.isShort)
        // The one of the open chat, and the one that is chosen, are always there.
        #expect(row(560, keep: [3]).shown.contains(3) && Set(row(560, keep: [2, 3]).shown).isSuperset(of: [2, 3]))
        // Where two have no room the figures go first.
        let small = row(400); #expect(small.isShort && small.shown.count >= 2)
        #expect(row(560, needsNone: true).hasNone)
        for room in stride(from: 200, through: 900, by: 20) { let r = row(CGFloat(room), keep: [3]), sum = r.shown.reduce(CGFloat(0)) { $0 + chips[$1] - (r.isShort ? 40 : 0) + ChipRoom.gap } + (r.isShort ? 45 : 95) + ChipRoom.gap + (r.hasNone ? 118 + ChipRoom.gap : 0) + (r.shown.count < 4 || !r.hasNone ? 80 : 0); #expect(sum <= CGFloat(room) + 1 || r.shown.count < 2, "\(room) \(r)") }
    }
    @Test func theFirstFiveProjectsHaveTheFiveInks() {
        let names = ["Agent Helper", "Film Cutter", "Website", "Renders", "Notes"], c = ProjectInk.colours(names.map { ($0, nil) }); let five = Set(["green", "pink", "yellow", "blue", "purple"].compactMap { ProjectInk.chosen($0) })
        #expect(Set(c.values) == five)
        // Neighbours in the row are never the same.
        let many = (0..<14).map { "Project \($0)" }, d = ProjectInk.colours(many.map { ($0, nil) }); #expect(zip(many.prefix(7), many.prefix(7).dropFirst()).allSatisfy { d[$0] != d[$1] })
    }
    @Test func aNewProjectIsMadeOnlyWithAName() async throws {
        let s = DashPreview.manyProjects.store(at: now), c = s.chats; defer { withExtendedLifetime(s) {} }; #expect(c.projects.count { !$0.isFolder } > 10 && c.archived.count == 1)
        c.startProject(["pro/r1"]); #expect(Renaming.shared.open == ChatStore.newKey && c.newWith == ["pro/r1"]); Renaming.shared.open = nil; #expect(await c.make("")); #expect(c.moved == nil)
    }

    // MARK: Names and what a search finds

    @Test func aChatIsCalledWhatItsPersonSays() async throws {
        let s = DashPreview.agents.store(at: now), c = s.chats, id = "pro/r1"; #expect(c.canName(id) && !c.isNamed(id)); c.choose([id])
        #expect(await c.rename(chat: id, to: "Colour of clips")); #expect(c.rows.first { $0.id == id }?.title == "Colour of clips" && c.detail?.title == "Colour of clips" && c.isNamed(id))
        #expect(await c.rename(chat: id, to: "")); #expect(!c.isNamed(id) && c.rows.first { $0.id == id }?.title != "Colour of clips")
    }
    @Test func aSlowSecondClickWritesTheNameAsInTheFinder() async throws {
        let c = SlowClick(); c.wait = 0.05; var chosen: String? = "pro/r1", got: [String] = []; c.ask = .init(only: { chosen }, isName: { $0.x > 20 && $0.x < 100 }, act: { got.append($0) });
        func click(isChosen: Bool = true, x: CGFloat = 50, count: Int = 1, to: CGFloat = 0, isPlain: Bool = true) { c.press(isChosen: isChosen, at: .init(x: x, y: 5), count: count, isPlain: isPlain); c.lift(at: .init(x: x + to, y: 5)) }
        let rest = { try await Task.sleep(for: .milliseconds(160)) }
        // The click that chooses, one beside the name, a drag, one with a key and a double-click all leave it alone.
        click(isChosen: false); try await rest(); click(x: 150); try await rest(); click(to: 35); try await rest(); click(isPlain: false); try await rest(); click(); click(count: 2); try await rest(); #expect(got.isEmpty)
        click(); chosen = "pro/r2"; try await rest(); #expect(got.isEmpty); click(); c.cancel(); try await rest(); #expect(got.isEmpty)
        c.isStill = { false }; click(); try await rest(); #expect(got.isEmpty); c.isStill = { true }
        click(); for _ in 0..<600 where got.isEmpty { try await Task.sleep(for: .milliseconds(50)) }; try await rest(); #expect(got == ["pro/r2"])
        let s = DashPreview.agents.store(at: now); s.chats.choose(["pro/r1"]); s.chats.slowClick(on: "pro/r1"); #expect(Renaming.shared.open == ChatStore.rowKey("pro/r1")); Renaming.shared.open = nil; s.chats.slowClick(on: "pro/r3"); #expect(Renaming.shared.open == nil)
    }
    @Test func aFoundMessageOpensItsChatAndTheSearchStays() async throws {
        let s = DashPreview.messages.store(at: now), h = try #require(s.history.hits); #expect(h.map(\.chat) == ["pro/r1", "pro/r8"])
        s.open(hit: h[0]); #expect(s.hit == "h1" && s.chats.detail?.id == "pro/r1" && s.messagesFor != nil && s.place.scope == .messages)
        await s.chats.look(for: h.compactMap(\.chat)); #expect(s.chats.found["pro/r1"]?.project == "Film Cutter")
        s.open(hit: nil); #expect(s.chats.detail == nil && s.messagesFor != nil)
        let saved = DashPreview.saved.store(at: now); #expect(saved.history.hits?.first?.chat == "pro/r1" && saved.history.hits?.first?.provider == .codex)
    }

    @Test func aBarSaysWhatItIs() throws {
        let s = try #require(DashPreview.run.store(at: now).chats.story); #expect(!s.work.isEmpty)
        for l in s.subs {
            let t = s.words(at: (l.from + l.to) / 2, row: l.row) ?? "", isShared = s.subs.contains { $0.row == l.row && $0.id != l.id }
            #expect(!t.isEmpty && (isShared || t.contains(l.title)))
        }
        // Between two stretches of work it says how long nothing was done, and outside of all of them nothing.
        for (a, b) in zip(s.work, s.work.dropFirst()) where (b.lowerBound - a.upperBound) * s.length >= 60 { #expect(s.words(at: (a.upperBound + b.lowerBound) / 2, row: nil) != nil) }
    }
    @Test func theOnesInProgressAreCounted() throws {
        let g = DashPreview.agents.store(at: now).chats.groups; if let l = g.first(where: { $0.title == say("Chats.workingNow") }) { #expect(!l.note.isEmpty && l.note.contains(where: \.isNumber)) }
    }

    // MARK: Pictures

    @Test func theNamesOverANarrowPlotHaveTheLinesTheyNeed() {
        func l(_ n: String) -> RunningLine { .init(id: n, name: n, colour: .red, points: [.init(x: 0, y: 0), .init(x: 0.5, y: 1), .init(x: 1, y: 30_000_000)]) }
        let f = { (v: Double) in Figures.tokens(Int(v)) }
        #expect(RunningChart.nameRows([l("このチャット")], f, in: 284) == 1 && RunningChart.nameRows([l("このチャットだけの使用量"), l("サブエージェントの使用量")], f, in: 284) == 2 && RunningChart.nameRows([l("このチャットだけの使用量"), l("サブエージェントの使用量")], f, in: 600) == 1)
    }
    @Test func theHeadAddsUpAndKnowsTheDaysBefore() throws {
        let d = try #require(DashPreview.agents.store(at: now).chats.days); #expect(d.counts && d.bars.last?.sum == d.bars.compactMap(\.tokens).reduce(0, +) && zip(d.bars, d.bars.dropFirst()).allSatisfy { $0.sum <= $1.sum } && d.before.count == d.bars.count && (d.before.last ?? 0) > 0)
    }

    @Test func theTwoNamesInTheHeadNeverMeet() {
        for a in stride(from: 0.0, through: 1, by: 0.1) { for b in stride(from: 0.0, through: 1, by: 0.1) { let y = ChatDays.names(a, b, in: 44), z = y.before ?? 0; #expect(abs(y.now - z) >= 15.9 && min(y.now, z) >= -4 && max(y.now, z) <= 44.1, "\(a) \(b) \(y)") } }
        #expect(ChatDays.names(0.5, nil, in: 44).before == nil)
    }
    @Test func manyReadingsAreDrawnAsOneSmoothLine() throws {
        let p = (0...300).map { UnitPoint2(x: Double($0) / 300, y: Double($0 / 10)) }, few = RunningLine.thin(p, keep: [0.4, 0.55])
        #expect(few.count <= 28 && few.first == p.first && few.last == p.last && few.contains { $0.x == 0.4 } && few.contains { $0.x == 0.55 } && zip(few, few.dropFirst()).allSatisfy { $0.x < $1.x && $0.y <= $1.y })
        // Each of them is what had really been used by then.
        #expect(few.allSatisfy { q in p.last { $0.x <= q.x + 1e-9 }?.y == q.y }); #expect(RunningLine.thin(Array(p.prefix(20))).count == 20)
        let l = RunningLine(id: "a", name: "", colour: .red, points: p, few: few); #expect(l.total == 30 && l.reading(at: 0.5) == 15)
        let s = DashPreview.run.store(at: now).chats.story, own = try #require(s?.lines.first); #expect(own.points.count > 24 && (own.few?.count ?? 99) <= 28)
        // Every pause that is asked for stays, also with many of them.
        let keep = (1...20).map { Double($0) / 21 }, all = RunningLine.thin(p, keep: keep); #expect(keep.allSatisfy { k in all.contains { $0.x == k } } && all.count <= 30)
    }
    @Test func theScaleLeavesLittleAir() {
        #expect(RunningChart.scale(41e6) == (45e6, 3)); for k in 10...99 { #expect(RunningChart.scale(Double(k)).top / Double(k) <= 1.35, "\(k)") }
        for n in 1...60 { for h in [64.0, 120] { let s = RunningChart.scale(Double(n), height: h, isCount: true), step = s.top / Double(s.steps); #expect(step == step.rounded() && s.top >= Double(n), "\(n)") } }
    }

    @Test(arguments: [true, false]) func theToolbarHasOneButtonForTheSidebar(_ has: Bool) async throws {
        let w = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 1180, height: 700), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false); w.isReleasedWhenClosed = false
        let host = NSHostingController(rootView: DashboardRoot(store: DashPreview.agents.store, hasSidebar: has)); host.sizingOptions = []; host.sceneBridgingOptions = [.title, .toolbars]; w.contentViewController = host; w.orderFrontRegardless(); w.setContentSize(.init(width: 1180, height: 700)); defer { w.close() }
        for _ in 0..<60 { if (w.toolbar?.items.count ?? 0) > 2 { break }; try await Task.sleep(for: .milliseconds(50)) }
        let items = try #require(w.toolbar?.items); #expect(items.count > 2 && !items.contains { $0.itemIdentifier == .toggleSidebar || $0.itemIdentifier.rawValue.localizedCaseInsensitiveContains("togglesidebar") }, "\(items.map(\.itemIdentifier.rawValue))")
    }

    // MARK: Reviews

    @Test func aDayStandsUnderItselfInBothTimeLines() throws {
        let m = MarkedDays(.week, now: now), q = ReviewWhy.query(.week, mac: nil).range(now), w = try #require(DashPreview.blocked.store(at: now).agents.why)
        #expect(m.ticks.count == 7 && m.ticks == w.ticks); #expect(m.ticks.enumerated().allSatisfy { abs($1.x - (Double($0) + 0.5) / 7) < 1e-9 }); #expect(m.place(q.lowerBound) == 0 && m.place(q.lowerBound.addingTimeInterval(-60)) == nil)
    }
    @Test func aDayOf25HoursHasRoomForAllOfThem() throws {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/London")!
        let end = try #require(c.date(from: .init(year: 2026, month: 10, day: 26, hour: 12))), m = MarkedDays(.week, now: end, c), late = try #require(c.date(from: .init(year: 2026, month: 10, day: 26, hour: 11, minute: 50)))
        // The clocks went back on the Sunday, the sixth of the seven days.
        let sunday = try #require(c.date(from: .init(year: 2026, month: 10, day: 25, hour: 23, minute: 59))); #expect(try #require(m.place(sunday)) < 6.0 / 7 && m.place(sunday)! > 5.99 / 7); #expect(try #require(m.place(late)) > 6.0 / 7)
    }
    @Test func closingAFoundMessageLetsGoOfIt() throws {
        let s = DashPreview.hitOpen.store(at: now); #expect(s.hit != nil); s.closeChat(); #expect(s.hit == nil && s.chats.chosen.isEmpty)
    }
    @Test func aFixAfterWhichItCameBackDidNotWork() throws {
        let s = try #require(DashPreview.blocked.store(at: now).agents.stops.first); #expect(s.after == .again && !s.tools.isEmpty)
        #expect(say("Chats.stops.tried") != say("Chats.stops.fixed"))
    }

    @Test func theMostCommonErrorLeadsAndOpensItsChats() throws {
        let s = DashPreview.blocked.store(at: now), p = s.agents; #expect(p.stops.map(\.count) == p.stops.map(\.count).sorted(by: >) && p.stops.first?.runs == 4)
        let top = try #require(p.stops.first); #expect(top.chats.allSatisfy { $0.hasPrefix("pro/") } && !top.at.isEmpty); s.showChats(of: top); #expect(s.part == .chats && s.place.chats.picked == top.chats)
        #expect((DashPreview.fewStops.store(at: now).agents.why?.count ?? 9) < ReviewWhy.enough)
    }
    @Test func everyGroupOfTheCheckIsThereAtOnce() { let p = DashPreview.models.store(at: now).models; for g in ModelsPicture.Group.allCases { #expect(p.findings(g).count == p.counts[g]) } }

    // MARK: The mouse and the keys themselves, through the window

    /// `isKey`: a field takes the caret. Not in the chip's test, where a caret that a click brings ends the run loop of the test itself.
    private func hosted(_ v: some View, _ size: CGSize, isKey: Bool = true) -> NSWindow {
        _ = NSApplication.shared; let w = (isKey ? KeyWindow.self : NSWindow.self).init(contentRect: .init(origin: .init(x: -9000, y: -9000), size: size), styleMask: isKey ? [.titled, .resizable, .fullSizeContentView] : .borderless, backing: .buffered, defer: false); w.isReleasedWhenClosed = false
        let h = NSHostingView(rootView: v.frame(width: size.width, height: size.height, alignment: .topLeading)); h.sizingOptions = []; h.safeAreaRegions = []; w.contentView = h; w.orderFrontRegardless(); w.setContentSize(size); if isKey { w.makeKey() }; return w
    }
    private final class KeyWindow: NSWindow { override var canBecomeKey: Bool { true }; override var isKeyWindow: Bool { true } }
    /// `y` from the top.
    private func click(_ w: NSWindow, _ x: CGFloat, _ y: CGFloat, _ times: Int = 1) async throws {
        for i in 1...times { for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { let e = try #require(NSEvent.mouseEvent(with: t, location: .init(x: x, y: w.contentView!.bounds.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: i, clickCount: i, pressure: 1)); w.sendEvent(e) } }; try await Task.sleep(for: .milliseconds(20))
    }
    private func key(_ w: NSWindow, _ code: UInt16, _ t: String) async throws { for k in [NSEvent.EventType.keyDown, .keyUp] { w.sendEvent(try #require(NSEvent.keyEvent(with: k, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: t, charactersIgnoringModifiers: t, isARepeat: false, keyCode: code))) }; try await Task.sleep(for: .milliseconds(60)) }
    private func soon(_ f: () -> Bool) async throws -> Bool { for _ in 0..<1500 where !f() { try await Task.sleep(for: .milliseconds(20)) }; return f() }

    @Test func aChipIsPickedByOneClickAndRenamedByTwo() async throws {
        let s = DashPreview.agents.store, c = s.chats, p = try #require(c.projects.first), w = hosted(ProjectStrip(store: s, chats: c, width: 900).padding(.top, 60), .init(width: 900, height: 120), isKey: false); defer { w.close(); Renaming.shared.open = nil }
        try await Task.sleep(for: .milliseconds(200)); let x = DashLook.edge + ChipRoom.width(say("Chats.allProjects"), isOn: true, hasDot: false) + ChipRoom.gap + 11 + 15 + 20
        try await click(w, x, 79, 2); #expect(try await soon { Renaming.shared.open == p.key }); try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.1)); #expect(s.place.chats.only[.project] == nil, "two clicks write its name and pick nothing")
        Renaming.shared.open = nil; try await Task.sleep(for: .milliseconds(200)); try await click(w, x, 79); #expect(try await soon { s.place.chats.only[.project] == p.name }); #expect(Renaming.shared.open == nil)
    }
    @Test func aResultIsOpenedByAClickAndByTheArrows() async throws {
        let s = DashPreview.messages.store, w = hosted(ChatsPage(store: s), .init(width: 1000, height: 600)); defer { w.close() }
        try await Task.sleep(for: .milliseconds(300)); try await click(w, 200, 75); #expect(try await soon { s.hit == "h1" && s.chats.detail?.id == "pro/r1" }, "\(s.hit ?? "none")")
        try await key(w, 125, "\u{F701}"); #expect(try await soon { s.hit == "h2" && s.chats.detail?.id == "pro/r8" }, "\(s.hit ?? "none")"); try await key(w, 53, "\u{1B}"); #expect(s.hit == nil && s.messagesFor != nil, "Escape closes the chat and keeps the search")
    }
    @Test func returnWritesTheNameOfTheChosenChat() async throws {
        let s = DashPreview.agents.store, w = hosted(ChatsPage(store: s), .init(width: 1180, height: 700)); defer { w.close(); Renaming.shared.open = nil }
        func table(_ v: NSView) -> NSTableView? { (v as? NSTableView) ?? v.subviews.lazy.compactMap(table).first }
        // The columns stand once the projects are read, and until then the list is another table.
        #expect(try await soon { s.chats.canSort && (table(w.contentView!)?.numberOfRows ?? 0) > 0 }); try await Task.sleep(for: .milliseconds(400))
        let t = try #require(table(w.contentView!)); w.makeFirstResponder(t); s.chats.choose(["pro/r1"])
        #expect(try await soon { w.firstResponder is NSTableView && w.firstResponder === table(w.contentView!) }, "the keyboard goes over to the narrower table"); try await Task.sleep(for: .milliseconds(300))
        try await key(w, 36, "\r"); #expect(try await soon { Renaming.shared.open == ChatStore.rowKey("pro/r1") }, "\(Renaming.shared.open ?? "none")")
    }

    // MARK: Saved chats

    /// Where the ink of a page begins and ends, in points from its left edge.
    private func edges(_ view: some View, _ width: CGFloat) async throws -> (left: CGFloat, right: CGFloat)? {
        let w = NSWindow(contentRect: .init(x: -9000, y: -9000, width: width, height: 1000), styleMask: [.borderless], backing: .buffered, defer: false); w.isReleasedWhenClosed = false; defer { w.close() }
        let host = NSHostingView(rootView: view.frame(width: width, height: 1000)); host.sizingOptions = []; w.contentView = host; w.orderFrontRegardless()
        var seen: (CGFloat, CGFloat)?
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(50)); host.layoutSubtreeIfNeeded()
            guard let b = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }; host.cacheDisplay(in: host.bounds, to: b)
            let scale = CGFloat(b.pixelsWide) / width, rows = stride(from: 0, to: b.pixelsHigh * 9 / 10, by: 3), hasInk = { (x: Int) in rows.contains { (b.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.02 } }
            if let l = (0..<b.pixelsWide).first(where: hasInk), let r = (0..<b.pixelsWide).last(where: hasInk) { let now = (CGFloat(l) / scale, CGFloat(r + 1) / scale); if let s = seen, s == now { return now }; seen = now }
        }
        return seen
    }
    /// In the window of the review, with the sidebar closed, in the least window and in a wide one: as much room at the left as at the right, and as much as History Settings has.
    @Test(arguments: [500.0, 700, 716, 900, 996, 1180, 1536]) func savedChatsStandInTheMiddle(_ width: Double) async throws {
        let s = DashPreview.history.store
        guard let e = try await edges(HistoryPage(store: s), width) else { #expect(NSScreen.screens.isEmpty, "nothing was drawn"); return }
        let side = max(24, (width - 600) / 2); #expect(abs(e.left - side) <= 1 && abs(width - e.right - side) <= 1, "\(width): \(e.left) and \(width - e.right)")
    }
    /// The head says when it was saved and when it is next. Off, paused or in trouble it has the helper's own words and never a time that looks safe.
    @Test func theHeadOfSavedChatsSaysHowItStands() throws {
        func head(_ r: HistoryReport) -> (title: String, detail: String) { OwnCopies(r, now: now).head(r) { _ in "T" } }
        let fine = head(DashPreview.copies(now)), paused = head(DashPreview.copies(now, paused: true)), off = head(DashPreview.copies(now, on: false))
        #expect(fine.title == ChatWords.saved("T") && fine.detail == SettingsWords.nextCopy("T"))
        #expect(paused.title == DashWords.copiesPaused && !paused.detail.isEmpty && !paused.detail.contains("T ") && off.title == DashWords.copiesOff && !off.detail.isEmpty)
        var bad = DashPreview.copies(now); bad.state = "incomplete"; bad.message = "3 chats could not be read."; #expect(head(bad).title == DashWords.copiesIncomplete && head(bad).detail == bad.message)
    }
    /// A long message goes on under its name. It never makes the column wider.
    @Test(arguments: [500.0, 996]) func aLongSyncMessageStaysInItsCard(_ width: Double) async throws {
        let s = DashPreview.history.store, long = String(repeating: "The other Mac answered, but its folder could not be read. ", count: 6)
        let i = try #require(s.model.fleet?.macs.firstIndex { $0.sync?.perPeer.isEmpty == false }); s.model.fleet!.macs[i].sync!.perPeer[0].error = long; s.model.fleet!.macs[i].sync!.perPeer[0].reachable = true; s.draw()
        #expect(s.history.copies.contains { $0.level == .fast && $0.details.contains { $0.contains("could not be read") } })
        guard let e = try await edges(HistoryPage(store: s), width) else { #expect(NSScreen.screens.isEmpty); return }
        #expect(abs(e.left - (width - e.right)) <= 1 && e.right - e.left <= 601, "\(e)")
    }
}
