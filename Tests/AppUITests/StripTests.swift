import AppKit
import SwiftUI
import Testing
@testable import AppUI
@testable import HelperCore

@Suite @MainActor struct StripTests {
    private func model(_ items: [StripItem], two: Bool = false) -> AppModel { let m = PanelPreview.byAccount.store.model; m.panel.strip = MenuStrip(items, twoLines: two); return m }
    private func picture(_ m: AppModel) -> StripPicture { StripFacts(m).picture }
    static let every: [StripItem] = StripItem.Kind.allCases.map { StripItem($0) }

    /// Whatever a figure is, and when nothing is known, each part stands where it stood.
    @Test func aFigureNeverMovesAnything() throws {
        for two in [false, true] {
            let m = model(Self.every, two: two), before = StripDrawing.layout(picture(m)); #expect(before.places.count == Self.every.count)
            for (cpu, used) in [(0.0, 0.0), (7, 9), (100, 100)] {
                m.fleet!.macs[0].host = HostStats(cpuPercent: cpu, load1: 1, cores: 8, memoryUsedPercent: cpu, memoryPressure: "normal", onBattery: false, batteryPercent: Int(cpu), ownerIdleSeconds: nil)
                for a in m.fleet!.accounts.indices { for w in (m.fleet!.accounts[a].limits.value ?? []).indices { m.fleet!.accounts[a].limits.value![w].usedPercent = used } }
                #expect(StripDrawing.layout(picture(m)) == before, "\(cpu)")
            }
            m.connection = .down("Offline"); let p = picture(m); #expect(StripDrawing.layout(p) == before)
            #expect(p.cells.filter { !$0.item.isFace && ![.awake, .vpn].contains($0.item.kind) }.allSatisfy { $0.value == ($0.item.kind == .cost ? "$ " : "") + StripCell.dash } && p.spoken.contains(PanelWords.unknown))
        }
    }
    /// The widest figure of each kind has room, in every kind of figure there is.
    @Test func everyFigureFitsItsRoom() {
        func wide(_ s: String) -> CGFloat { NSAttributedString(string: s, attributes: [.font: StripDrawing.large.font]).size().width }
        func fits(_ s: String, _ k: StripItem.Kind) { let room = StripWords.widest(k).map(wide).max() ?? 0; #expect(wide(s) <= room + 0.6, "\(k) \(s)") }
        for n in stride(from: 60.0, to: 40 * 86400, by: 3500) { fits(StripWords.span(n), .reset) }
        for n in [0, 9, 950, 99_900, 1_200_000, 88_800_000, 999_000_000, 8_800_000_000] { fits(Figures.tokens(n), .tokens) }
        for n: Int64 in [0, 9_000_000, 88_000_000_000, 888_000_000_000, 1_900_000_000_000, 7_600_000_000_000] { fits(Figures.bytes(n), .free) }
        for n in [0.4, 1, 88, 100] { fits(PanelWords.percent(n), .used) }
    }
    @Test func thePriceSaysWhenItIsOnlyTheLeast() throws {
        let m = model([.init(.cost)]); func cell(_ c: UsageCost) throws -> StripCell { m.today!.total.cost = c; return try #require(picture(m).cells.first) }
        let whole = try cell(.init(usd: 31, priced: 10)), part = try cell(.init(usd: 31, priced: 10, unpriced: 5)), none = try cell(.init(unpriced: 5))
        #expect(whole.value == Figures.dollars(31) && whole.spoken.contains(DashWords.cost)); #expect(part.value == "≥ " + Figures.dollars(31) && part.spoken.contains(say("Panel.money.atLeast", Figures.dollars(31))))
        #expect(none.value == "$ " + StripCell.dash && none.spoken.contains(PanelWords.unknown)); #expect([whole, part, none].allSatisfy { $0.sign == .none }, "one dollar sign is enough"); #expect(StripWords.cost(.init(usd: 0.004, priced: 1, unpriced: 1)) == "≥ " + Figures.dollars(0))
        let room = StripWords.widest(.cost).map { NSAttributedString(string: $0, attributes: [.font: StripDrawing.large.font]).size().width }.max()!
        for v in [0, 0.004, 0.5, 9.99, 88, 888, 8888.0] { for left in [0, 1] { let s = StripWords.cost(.init(usd: v, priced: 1, unpriced: left)); #expect(NSAttributedString(string: s, attributes: [.font: StripDrawing.large.font]).size().width <= room + 0.6, "\(s)") } }
    }
    @Test func twoSmallLinesTakeLessRoom() {
        let items = Self.every.filter { !$0.isFace }, one = StripDrawing.layout(picture(model(items))), two = StripDrawing.layout(picture(model(items, two: true)))
        #expect(two.width < one.width * 0.62 && two.places.filter { $0.line == .whole }.count <= 1 && one.places.allSatisfy { $0.line == .whole })
        // A ring needs the whole height, so what stands before it stays by itself.
        #expect(StripDrawing.layout(picture(model([.init(.cpu), .init(.memory, look: .ring), .init(.gpu), .init(.tokens)], two: true))).places.map(\.line) == [.whole, .whole, .upper, .lower])
    }

    // MARK: The real item
    private func hung(_ m: AppModel, _ work: (NSStatusItem, FacePlayer, StatusStrip) throws -> Void) throws {
        let item = NSStatusBar.system.statusItem(withLength: MenuBarIcons.width); defer { NSStatusBar.system.removeStatusItem(item) }; item.isVisible = false
        let face = FacePlayer(try #require(item.button)); try work(item, face, StatusStrip(item: item, face: face, model: m))
    }
    @Test func nothingIsDrawnWhenNothingChanged() throws {
        let m = model([.init(.face), .init(.cpu), .init(.used, look: .ring)]); let t = Date()
        try hung(m) { item, face, strip in
            strip.draw(m.menuBar, now: t, room: 900); let first = face.given, wide = item.length; #expect(wide > 60 && strip.drawings == 1)
            for _ in 0..<40 { m.fleet = m.fleet; strip.draw(m.menuBar, now: t, room: 900) }
            #expect(face.given == first && strip.drawings == 1)
            // A movement too small to be seen in a ring, and a part of a percent.
            let cpu = m.fleet!.macs[0].host!.cpuPercent; m.fleet!.macs[0].host!.cpuPercent = cpu.rounded() + 0.2; strip.draw(m.menuBar, now: t, room: 900); let same = face.given
            m.fleet!.macs[0].host!.cpuPercent = cpu.rounded() - 0.2; strip.draw(m.menuBar, now: t, room: 900); #expect(face.given == same)
            m.fleet!.macs[0].host!.cpuPercent = cpu > 50 ? 11 : 77; strip.draw(m.menuBar, now: t, room: 900)
            #expect(face.given == same + 1 && item.length == wide && item.button?.image?.isTemplate == true && item.button?.toolTip?.contains(cpu > 50 ? "11%" : "77%") == true)
        }
    }
    /// A number or a ring stands where the face stands. The same one is handed to the menu bar once, however often there is a reading.
    @Test func theSameFigureIsHandedOverOnce() throws {
        for icon in [CataloguePanel.Icon.number, .usage] {
            let m = model([.init(.face)]); m.panel.strip = nil; m.panel.icon = icon; let t = Date()
            try hung(m) { item, face, strip in
                strip.draw(m.menuBar, now: t, room: 900); let first = face.given, there = item.button?.image; #expect(first > 0 && there != nil)
                for _ in 0..<40 { m.fleet = m.fleet; strip.draw(m.menuBar, now: t, room: 900) }; #expect(face.given == first && item.button?.image === there, "\(icon)")
                // The face comes, and the figure comes back.
                m.panel.icon = .activity; strip.draw(m.menuBar, now: t, room: 900); #expect(face.given > first && item.button?.image !== there); let face2 = face.given
                m.panel.icon = icon; strip.draw(m.menuBar, now: t, room: 900); #expect(face.given == face2 + 1 && item.button?.image === there)
            }
        }
    }
    @Test func theFaceAloneIsAsItAlwaysWas() throws {
        let m = model([.init(.face)]); m.panel.strip = nil
        try hung(m) { item, _, strip in
            strip.draw(m.menuBar, room: 900); #expect(item.length == MenuBarIcons.width && item.button?.image?.size.width == 18 && item.button?.toolTip == m.menuBar.words)
            m.panel.strip = MenuStrip([.init(.cpu)]); strip.draw(m.menuBar, room: 900); #expect(item.length != MenuBarIcons.width)
            m.panel.strip = nil; strip.draw(m.menuBar, room: 900); #expect(item.length == MenuBarIcons.width && item.button?.image?.size.width == 18 && item.button?.toolTip == m.menuBar.words)
        }
    }
    @Test func withoutTheFaceItDoesNotMove() throws {
        let m = model([.init(.cpu)])
        try hung(m) { _, face, strip in strip.draw(m.menuBar, room: 900); let n = face.given; face.blink(); face.gladden(); face.lookDown(true); #expect(!face.isMoving && face.given == n) }
    }
    @Test func aNarrowBarHidesTheLastOnes() throws {
        let m = model([.init(.face), .init(.cpu), .init(.gpu), .init(.memory), .init(.battery)])
        try hung(m) { item, _, strip in
            strip.draw(m.menuBar, room: 900); let whole = item.length; #expect(m.stripLeftOut == 0)
            strip.draw(m.menuBar, room: 120); #expect(item.length <= 120 && m.stripLeftOut > 0 && item.length > MenuBarIcons.width)
            #expect(item.button?.toolTip?.contains(StripWords.kind(.battery)) == true, "what has no room is still said")
            strip.draw(m.menuBar, room: 5); #expect(m.stripLeftOut == 4 && item.length == MenuBarIcons.width)
            strip.draw(m.menuBar, room: 900); #expect(item.length == whole && m.stripLeftOut == 0)
        }
    }
    @Test func voiceOverHasOneSentence() throws {
        let m = model([.init(.face), .init(.used, of: "claude"), .init(.memory)]); m.fleet!.macs[0].host!.memoryUsedPercent = 71
        try hung(m) { item, _, strip in
            strip.draw(m.menuBar, room: 900); let said = try #require(item.button?.accessibilityLabel())
            #expect(said.hasPrefix(m.menuBar.words) && said.contains("Claude") && said.contains(StripWords.kind(.memory) + ": 71%") && !said.contains("\n"), "\(said)")
        }
    }
    @Test func onlyAQuickReadingLooksOftener() {
        var p = CataloguePanel(); #expect(StatusStrip.every(p) == 65); p.strip = MenuStrip([.init(.face), .init(.tokens), .init(.used), .init(.battery)]); #expect(StatusStrip.every(p) == 65)
        p.strip = MenuStrip([.init(.cpu)]); #expect(StatusStrip.every(p) == 15)
    }
    @Test func aMarkIsMadeOfAnIconAndNeverOfABlot() throws {
        func icon(_ draw: (CGContext) -> Void) throws -> CGImage { let c = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)); draw(c); return try #require(c.makeImage()) }
        let star = try icon { c in c.setFillColor(.init(red: 0.85, green: 0.45, blue: 0.3, alpha: 1)); c.fill(.init(x: 0, y: 0, width: 40, height: 40)); c.setFillColor(.white); c.fillEllipse(in: .init(x: 10, y: 10, width: 20, height: 20)) }
        let m = try #require(StripMark.made(star)); #expect(m.isTemplate && abs(m.size.width - 42) < 4)
        #expect(StripMark.made(try icon { c in c.setFillColor(.black); c.fill(.init(x: 0, y: 0, width: 40, height: 40)) }) == nil)
    }
}

@Suite @MainActor struct FindTests {
    private let all = AppFind.entries()
    /// From the enums, so a page somebody adds is in it without a word here.
    @Test func everyPageIsFoundByItsName() {
        for p in DashPart.allCases where (DashPage.main + DashPage.extras).contains(p.page) {
            let title = p.page.home == p ? p.page.title : p.title; #expect(FindIndex.search(title, in: all).contains { $0.link == p.settings?.rawValue ?? AppFind.inWindow + p.rawValue }, "\(p)")
        }
        for t in SettingsTab.window { #expect(FindIndex.search(t.title, in: all).contains { $0.link == t.rawValue }, "\(t)") }
        for t in SettingsTab.allCases where t.home.map({ (DashPage.main + DashPage.extras).contains($0.page) }) ?? true { #expect(all.contains { $0.link == t.rawValue }, "\(t)") }
    }
    @Test(arguments: ["en-GB", "zh-Hans", "ja"]) func theUsualWordsLeadThere(_ code: String) {
        let l = Language(code, in: .module, locale: Locale(identifier: code)), all = AppFind.entries(l)
        let asked: [(String, String)] = code == "en-GB" ? [("icloud", "icloud"), ("sync", "icloud"), ("backup", "storage"), ("tailscale", "tailscale"), ("notifications", "general"), ("notch", "menubar"), ("colors", "colours"), ("full disk access", "permissions"), ("caffeine", "awake")]
            : code == "ja" ? [("iCloud", "icloud"), ("同期", "icloud"), ("バックアップ", "storage"), ("通知", "general"), ("スリープ", "awake")] : [("iCloud", "icloud"), ("同步", "icloud"), ("备份", "storage"), ("通知", "general"), ("睡眠", "awake")]
        for (word, link) in asked { let found = FindIndex.search(word, in: all); #expect(found.prefix(4).contains { $0.link == link }, "\(word): \(found.map(\.id))") }
        #expect(FindIndex.search("iCloud", in: all).first?.link == AppFind.iCloud)
    }
    @Test func everySettingHasItsPage() {
        for f in SetupFields.all where f.inUse && f.group != "setup" { #expect(AppFind.tab(ofField: f.id) != nil, "\(f.id)") }
        #expect(Set(all.map(\.id)).count == all.count, "\(Dictionary(grouping: all, by: \.id).filter { $1.count > 1 }.keys)")
    }
    @Test func aLinkToICloudGoesToItsPart() {
        #expect(SettingsTab.named("icloud") == .connections && SettingsTab.named("tailscale") == .connections)
        let s = DashStore(model: PanelPreview.byAccount.store.model); AppFind.open("icloud", in: s); #expect(s.part == .connections && s.extras.part == "icloud")
        AppFind.open("window/findings", in: s); #expect(s.part == .findings)
    }
    @Test func elsewhereNamesWhatSettingsHasNot() { for t in SettingsTab.allCases where t.home == nil { #expect(!ElsewhereCard.isShown(t)) }; #expect(ElsewhereCard.isShown(.connections) && ElsewhereCard.isShown(.history)) }
}
