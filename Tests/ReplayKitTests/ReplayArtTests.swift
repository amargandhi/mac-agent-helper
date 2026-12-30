import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import ReplayKit

/// The pictures of a replay, all from made-up numbers.
struct ReplayArtTests {
    typealias Sample = ReplayCard.Sample
    typealias Branch = ReplayCard.Branch

    /// A picture as rows of 0xRRGGBB, from the top.
    struct Pixels: Equatable {
        let width: Int, height: Int, data: [UInt32]
        init(_ i: CGImage) throws {
            var d = [UInt32](repeating: 0, count: i.width * i.height)
            let c = try #require(CGContext(data: &d, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height)); width = i.width; height = i.height; data = d.map { $0 & 0xFFFFFF }
        }
        func part(_ x: Range<Int>, _ y: Range<Int>) -> [UInt32] { y.flatMap { r in x.map { data[r * width + $0] } } }
    }
    private func pixels(_ c: ReplayCard, _ p: Double) throws -> Pixels { try Pixels(ReplayArt.frame(c, progress: p, width: 960, height: 540)) }

    private static let grows: [Sample] = (0...20).map { (i: Int) -> Sample in let subs = max(0, i - 8) * 400_000; return Sample(seconds: Double(i) * 60, tokens: i * 1_000_000, subagents: subs, usd: Double(i) * 1.5) }
    private static let burn: [Sample] = (0...20).map { (i: Int) -> Sample in Sample(seconds: Double(i) * 60, used: i <= 10 ? Double(i) * 10 : Double(i - 11) * 3, reset: i == 11) }
    private static let family = [Branch(parent: nil, start: 0, end: 1200, tokens: 9_000_000), Branch(parent: 0, start: 100, end: 700, tokens: 2_000_000), Branch(parent: 1, start: 110, end: 600, tokens: nil), Branch(parent: 0, start: 400, end: 400, tokens: 500), Branch(parent: nil, start: 500, end: 900, tokens: 10)]
    private static func card(_ m: ReplayMetric, partial: Bool = false) throws -> ReplayCard {
        try ReplayCard(metric: m, samples: m == .usage ? burn : grows, branches: family, totalTokens: m == .usage ? nil : 24_800_000, estimatedUSD: m == .usage ? nil : 30.99, partial: partial, duration: 1200)
    }

    @Test(arguments: ReplayMetric.allCases) func theFirstAndTheLastPictureAreTheSameSummary(_ m: ReplayMetric) throws {
        let card = try Self.card(m), first = try pixels(card, 0), last = try pixels(card, 1), middle = try pixels(card, 0.4)
        #expect(first == last); #expect(first != middle)
        // The figures over the graph never change while it plays.
        for p in [0.06, 0.15, 0.4, 0.7, 0.85, 0.95] { #expect(try pixels(card, p).part(40..<780, 30..<172) == first.part(40..<780, 30..<172)) }
        // And the loop comes to rest without a jump.
        let near = try pixels(card, 0.9999), moved = zip(near.data, last.data).filter { $0 != $1 }.count
        #expect(moved < 900, "\(moved) pixels jump at the end")
    }

    /// Where the app's name stands: under the axis, at the right.
    private func foot(_ p: Pixels) -> [UInt32] { p.part(700..<910, 512..<538) }
    private func letters(_ p: Pixels) -> Int { foot(p).filter { $0 >> 16 & 255 > 0x60 }.count }

    @Test(arguments: ReplayMetric.allCases) func withoutTheCharacterOnlyHeIsMissing(_ m: ReplayMetric) throws {
        let with = try Self.card(m); var without = with; without.showsMascot = false; #expect(with.showsMascot && with != without)
        let name = foot(try pixels(with, 1))
        for p in [0, 0.1, 0.4, 0.8, 1] {
            let a = try pixels(with, p), b = try pixels(without, p)
            #expect(a.part(790..<960, 0..<150).contains { $0 != 0x1C1C1E }); #expect(b.part(790..<960, 0..<150).allSatisfy { $0 == 0x1C1C1E })
            #expect(a.part(0..<790, 0..<540) == b.part(0..<790, 0..<540) && a.part(790..<960, 180..<540) == b.part(790..<960, 180..<540), "the figures, the graph and the name are the same")
            #expect(foot(a) == name)
        }
    }

    @Test(arguments: [true, false]) func everyFileSaysWhichAppMadeIt(_ showsMascot: Bool) throws {
        #expect(ReplayArt.signature == "Mac Agent Helper")
        let folder = FileManager.default.temporaryDirectory.appending(path: "replay-name-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: folder) }
        var card = try Self.card(.tokens); card.showsMascot = showsMascot; let truth = letters(try pixels(card, 1)); #expect(truth > 200)
        for format in ReplayFormat.allCases {
            let url = folder.appending(path: "a.\(format.rawValue)"); try ReplayFile.write(card, to: url, format: format)
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil)), n = CGImageSourceGetCount(source); #expect((n > 1) == (format == .gif))
            for i in Set([0, n / 2, n - 1]) {
                let shown = try Pixels(try #require(CGImageSourceCreateImageAtIndex(source, i, nil))); try #require(shown.width == 960 && shown.height == 540)
                #expect(abs(letters(shown) - truth) < truth / 5, "\(format) \(i)")
            }
        }
    }

    @Test func anySizeIsTheWholePicture() throws {
        let card = try Self.card(.tokens)
        for (w, h) in [(960, 540), (640, 360), (390, 219), (1920, 1080), (600, 600)] { let i = try ReplayArt.frame(card, progress: 1, width: w, height: h); #expect(i.width == w && i.height == h) }
        for (w, h, p) in [(0, 540, 1.0), (960, -1, 1), (100_000, 540, 1), (960, 540, .nan)] { #expect(throws: ReplayError.renderFailed) { try ReplayArt.frame(card, progress: p, width: w, height: h) } }
    }

    @Test func aHoleStaysEmpty() throws {
        let card = try ReplayCard(metric: .tokens, samples: (0...20).map { Sample(seconds: Double($0) * 60, tokens: (8...12).contains($0) ? nil : $0 * 1000) }, totalTokens: 20_000, duration: 1200)
        let plot = try ArtPlot(card); #expect(plot.series[0].runs.map(\.from) == [0, 780]); #expect(plot.series[0].runs.map(\.to) == [420, 1200])
        // Nothing but grey between the two parts: neither the line nor what is under it.
        let middle = try pixels(card, 1).part(500..<520, 200..<480), beside = try pixels(card, 1).part(700..<720, 200..<480)
        func isBlue(_ p: UInt32) -> Bool { Int(p & 255) - Int(p >> 16 & 255) > 12 }; #expect(!middle.contains(where: isBlue)); #expect(beside.contains(where: isBlue))
    }

    @Test func aResetIsANewLine() throws {
        let plot = try ArtPlot(Self.card(.usage)); #expect(plot.resets == [660]); #expect(plot.top == 100)
        #expect(plot.series[0].runs.map(\.to) == [600, 1200]); #expect(plot.series[0].runs[1].from == 660)
        #expect(ArtFacts(try Self.card(.usage)).figures == [.init(caption: "Limit used", value: "27%"), .init(caption: "Peak", value: "100%")])
    }

    @Test func aCurveNeverPassesItsReadings() {
        let c = ArtCurve([(0, 0), (1, 0), (1.1, 50), (9, 50), (9, 60), (10, 100)]); var last = -1.0
        for i in 0...1000 { let v = c(Double(i) / 100); #expect(v >= last - 1e-9 && v <= 100); last = v }
    }

    @Test func whatIsPartlyKnownIsNotToldAsAWhole() throws {
        let whole = ArtFacts(try Self.card(.spend)).figures, part = ArtFacts(try Self.card(.spend, partial: true)).figures
        #expect(whole == [.init(caption: "API price estimate", value: "$31"), .init(caption: "Tokens", value: "25M")])
        #expect(part == [.init(caption: "Minimum API price estimate", value: "$30"), .init(caption: "Tokens · Partial", value: "25M")])
        // A model without a price leaves the tokens whole.
        for m in [ReplayMetric.spend, .tokens, .branches] {
            let c = try ReplayCard(metric: m, samples: Self.grows, branches: Self.family, totalTokens: 24_800_000, estimatedUSD: 30.99, partial: true, tokensPartial: false, duration: 1200), f = ArtFacts(c).figures
            #expect(c.partial && f.contains(.init(caption: "Minimum API price estimate", value: "$30")) && f.contains(.init(caption: "Tokens", value: "25M")), "\(f)")
        }
        #expect(try ReplayCard(metric: .tokens, samples: Self.grows, tokensPartial: true, duration: 1200).partial)
        // No price at all: no figure for it, and never $0.
        #expect(ArtFacts(try ReplayCard(metric: .tokens, samples: Self.grows.map { Sample(seconds: $0.seconds, tokens: $0.tokens) }, duration: 1200)).figures == [.init(caption: "Tokens", value: "20M")])
    }

    /// A total without prices over time is a figure beside the tokens, never a line made from them.
    @Test func moneyWithoutTimesHasNoLine() throws {
        let plot = try ArtPlot(ReplayCard(metric: .spend, samples: Self.grows.map { Sample(seconds: $0.seconds, tokens: $0.tokens, subagents: $0.subagents) }, estimatedUSD: 12, duration: 1200))
        #expect(plot.series.map(\.name) == ["Main agent", "Sub-agents"]); #expect(plot.ticks.last?.1 == "30M")
        let priced = try ArtPlot(Self.card(.spend)); #expect(priced.series.count == 1); #expect(priced.ticks.map(\.1) == ["$0", "$15", "$30"])
    }

    @Test func subAgentsAloneAreDrawn() throws {
        let card = try ReplayCard(metric: .tokens, samples: Self.grows.map { Sample(seconds: $0.seconds, subagents: $0.subagents) }, duration: 1200)
        #expect(try ArtPlot(card).series.last?.runs.count == 1); _ = try pixels(card, 0.5)
    }

    @Test func everyAgentHasItsOwnLane() throws {
        let tree = ArtTree(try Self.card(.branches)); #expect(tree.lanes.map(\.node).sorted() == Array(0..<5)); #expect(tree.left == 0); #expect(tree.lanes[tree.trunk].node == 0)
        let colours = tree.lanes.filter { $0.node != 2 }.map(\.colour); #expect(Set(colours).count == colours.count)
        #expect(tree.lanes.first { $0.node == 2 }?.colour == tree.lanes.first { $0.node == 1 }?.colour)     // of one family
    }

    @Test func aLargeSubAgentStaysOnItsSide() throws {
        let card = try ReplayCard(metric: .branches, samples: [], branches: [Branch(parent: nil, start: 0, end: 1000, tokens: 1_000_000), Branch(parent: 0, start: 400, end: 900, tokens: 9_000_000)], duration: 1000)
        let tree = ArtTree(card), isOver = tree.trunk == 1, p = try pixels(card, 1); func isGreen(_ c: UInt32) -> Bool { Int(c >> 8 & 255) - Int(c & 255) > 20 }
        let rows = (190..<465).filter { y in p.part(60..<880, y..<y + 1).contains(where: isGreen) }, trunk = (190..<465).filter { y in p.part(100..<101, y..<y + 1)[0] == 0x3E8BFF }
        #expect(!rows.isEmpty && !trunk.isEmpty); #expect(isOver ? rows.last! <= trunk.last! + 1 : rows.first! >= trunk.first! - 1)
    }

    @Test func aCrowdIsDrawnInTimeAndSaysHowManyAreMissing() throws {
        let many = [Branch(parent: nil, start: 0, end: 9000, tokens: 5_000_000)] + (1..<512).map { Branch(parent: $0 % 4 == 0 ? $0 - 1 : 0, start: Double($0) * 15, end: Double($0) * 15 + 900, tokens: $0 * 1000) }
        let card = try ReplayCard(metric: .branches, samples: [], branches: many, totalTokens: 900_000_000, estimatedUSD: 1390, partial: true, duration: 9000), tree = ArtTree(card)
        #expect(tree.lanes.count + tree.left == 512); #expect(tree.lanes.count <= ArtTree.most + 6); let shown = Set(tree.lanes.map(\.node))
        #expect(shown.contains(511)); #expect(tree.lanes.allSatisfy { many[$0.node].parent.map(shown.contains) ?? true })
        // A chain of all of them, each started by the one before.
        let chain = (0..<512).map { Branch(parent: $0 == 0 ? nil : $0 - 1, start: Double($0), end: 1000, tokens: 1) }; let from = ContinuousClock.now
        _ = try pixels(card, 0.5); _ = try pixels(ReplayCard(metric: .branches, samples: [], branches: chain, duration: 1000), 0.5); #expect(ContinuousClock.now - from < .seconds(20))
    }

    @Test func figuresAreShortAndTrue() {
        #expect([0, 950, 12_345, 999_600, 4_200_000, 1_300_000_000].map(ArtWords.tokens) == ["0", "950", "12K", "1M", "4.2M", "1.3B"])
        #expect([0, 0.004, 2.309, 9.996, 1284.7].map { ArtWords.dollars($0) } == ["$0", "<$0.01", "$2.31", "$10", "$1,285"])
        #expect([0.004, 2.309, 9.996, 1284.7].map { ArtWords.dollars($0, isFloor: true) } == ["$0", "$2.30", "$9.99", "$1,284"])
        #expect([0, 0.4, 64.4, 99.7, 100].map(ArtWords.percent) == ["0%", "<1%", "64%", "99%", "100%"])
        #expect([12, 60, 4140, 7200, 90000, 604_800].map(ArtWords.span) == ["<1 min", "1 min", "1 hr 9 min", "2 hr", "1 day 1 hr", "7 days"])
        #expect([0, 41, 56, 1240].map { ArtPlot.round($0, isMoney: false) } == [10, 50, 60, 1600])
    }

    @Test func everyColourCanBeSeen() {
        func light(_ c: CGColor) -> Double { let v = c.components!.prefix(3).map { $0 <= 0.04045 ? Double($0) / 12.92 : pow((Double($0) + 0.055) / 1.055, 2.4) }; return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2] }
        func contrast(_ c: CGColor) -> Double { (light(c) + 0.05) / (light(ArtInk.ground) + 0.05) }
        for c in ArtInk.agents + [ArtInk.main, ArtInk.helpers] { #expect(contrast(c) >= 3) }; for c in [ArtInk.ink, ArtInk.quiet] { #expect(contrast(c) >= 7) }
    }

    /// He is drawn twice, here and in the app. The two may not drift apart.
    @Test func mahIsTheOneOfTheApp() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")
        func lid(_ f: String) throws -> Substring { let s = try String(contentsOf: sources.appending(path: f), encoding: .utf8), a = try #require(s.range(of: "let lid: CGPath = {")), b = try #require(s[a.upperBound...].range(of: "}()")); return s[a.upperBound..<b.lowerBound] }
        #expect(try lid("ReplayKit/ReplayArtMah.swift") == lid("AppUI/Shared/MahMark.swift"))
    }
}
