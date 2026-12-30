import CoreGraphics
import Foundation

/// Draws one picture of a replay card, straight into a bitmap. No view, no window and nothing kept between two pictures, so it can run off the main thread.
///
/// The replay is a loop round its own summary. 0 and 1 are the same finished picture, which is what X shows before anybody presses play. In between the line goes
/// back to its start, a grey trace of it stays, and it is drawn again in its own time. All figures stay as they are, so no picture of the loop shows half a total.
public enum ReplayArt {
    /// The size everything is drawn for. Any other size is the same picture, scaled to fit and centred.
    public static let width = 960, height = 540

    public static func frame(_ card: ReplayCard, progress: Double, width: Int = Self.width, height: Int = Self.height) throws -> CGImage {
        guard progress.isFinite, (64...7680).contains(width), (36...4320).contains(height) else { throw ReplayError.renderFailed }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ReplayError.renderFailed }
        let scale = min(Double(width) / Double(Self.width), Double(height) / Double(Self.height))
        c.setFillColor(ArtInk.ground); c.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // y goes down, as in the films.
        c.translateBy(x: (Double(width) - Double(Self.width) * scale) / 2, y: Double(height) - (Double(height) - Double(Self.height) * scale) / 2); c.scaleBy(x: scale, y: -scale)
        let pen = ArtPen(c: c), beat = ArtBeat(progress), facts = ArtFacts(card)
        let head: Double
        if card.metric == .branches { head = ArtTree(card).draw(pen, beat) } else { head = try ArtPlot(card).draw(pen, beat) }
        header(facts, pen, to: card.showsMascot ? mascotLeft - 24 : ArtPage.right); sign(pen)
        if card.showsMascot { mascot(pen, beat, head: head) }
        guard let image = c.makeImage() else { throw ReplayError.renderFailed }
        return image
    }

    /// The app's name, small, at the foot of every picture. It does not belong to the character, and no choice takes it away.
    static let signature = "Mac Agent Helper"
    private static func sign(_ pen: ArtPen) { let t = ArtText(signature, 18, .medium, ArtInk.quiet); t.draw(pen, x: ArtPage.right - t.width, y: ArtPage.sign) }

    /// The character and his name, at the top right. Another one is put in here and nowhere else: `mascotLeft` is where his room begins, and `head` is where the line is just now.
    private static let mascotLeft = ArtMah.left
    private static func mascot(_ pen: ArtPen, _ beat: ArtBeat, head: Double) {
        ArtMah(beat, head: head).draw(pen.c); let name = ArtText("MAH", 20, .semibold, ArtInk.quiet); name.draw(pen, x: ArtMah.middle - name.width / 2, y: ArtMah.floor + 28)
    }

    /// Captions on one line and figures on one line, the first of them large. `to`: where their room ends.
    private static func header(_ f: ArtFacts, _ pen: ArtPen, to end: Double) {
        // A little smaller and closer where the words are long, so that no figure is left out for want of room.
        var set: [(value: ArtText, caption: ArtText)] = [], gap = 0.0; let room = end - ArtPage.left
        func wide() -> Double { set.map { max($0.value.width, $0.caption.width) + gap }.reduce(-gap, +) }
        for (first, others, words, air) in [(100.0, 50.0, 26.0, 52.0), (92, 46, 24, 36), (84, 42, 22, 26)] {
            set = f.figures.enumerated().map { i, x in (ArtText(x.value, i == 0 ? first : others, .semibold, ArtInk.ink), ArtText(x.caption, words, .medium, ArtInk.quiet)) }; gap = air; if wide() <= room { break }
        }
        while set.count > 1, wide() > room { set.removeLast() }
        var x = ArtPage.left; for (i, s) in set.enumerated() { s.caption.draw(pen, x: x + 2, y: 71); s.value.draw(pen, x: i == 0 ? x - 4 : x, y: 168); x += max(s.value.width, s.caption.width) + gap }
    }
}

enum ArtPage {
    static let left = 56.0, right = 904.0, top = 220.0, floor = 456.0, axis = 498.0, sign = 528.0
}

/// The figures over the graph. The words are the app's own, and Peak and Limit used are the lead's.
struct ArtFacts {
    struct Figure: Equatable { var caption: String, value: String }
    var figures: [Figure] = []

    init(_ card: ReplayCard) {
        let part = card.partial ? " · Partial" : "", last = card.samples.last { $0.tokens != nil || $0.subagents != nil }
        let tokens = (card.totalTokens ?? last.map { ($0.tokens ?? 0) + ($0.subagents ?? 0) }).map { Figure(caption: card.tokensPartial ? "Tokens · Partial" : "Tokens", value: ArtWords.tokens($0)) }
        let usd = card.estimatedUSD ?? (card.metric == .spend ? card.samples.last { $0.usd != nil }?.usd : nil)
        let price = usd.map { Figure(caption: card.partial ? "Minimum API price estimate" : "API price estimate", value: ArtWords.dollars($0, isFloor: card.partial)) }
        switch card.metric {
        case .tokens: figures = [tokens, price].compactMap { $0 }
        case .spend: figures = [price, tokens].compactMap { $0 }
        case .branches:
            let n = card.branches.count - 1
            figures = [n > 0 ? Figure(caption: n == 1 ? "Sub-agent" : "Sub-agents", value: ArtWords.whole(n)) : nil, tokens, price].compactMap { $0 }
        case .usage:
            let read = card.samples.compactMap(\.used)
            if let now = read.last { figures.append(.init(caption: "Limit used" + part, value: ArtWords.percent(now))) }
            if card.samples.contains(where: \.reset), let most = read.max(), let now = read.last, most > now { figures.append(.init(caption: "Peak", value: ArtWords.percent(most))) }
            if let t = card.totalTokens { figures.append(.init(caption: "Tokens", value: ArtWords.tokens(t))) }
            if let price { figures.append(price) }
        }
    }
}

/// When things happen, for a loop of about four seconds.
struct ArtBeat {
    static let length = 4000.0, back = (from: 100.0, to: 560.0), play = (from: 700.0, to: 3000.0)
    /// Milliseconds into the loop. nil: at rest, the finished picture.
    let time: Double?
    init(_ progress: Double) { time = progress <= 0 || progress >= 1 ? nil : progress * Self.length }
    /// How much of the time of the card has been drawn.
    var reveal: Double {
        guard let t = time else { return 1 }
        if t < Self.play.from { return 1 - Self.smooth((t - Self.back.from) / (Self.back.to - Self.back.from)) }
        let p = min(1, (t - Self.play.from) / (Self.play.to - Self.play.from)); return 0.45 * p + 0.55 * Self.smooth(p)
    }
    var isBack: Bool { (time ?? Self.length) < Self.play.from }
    /// Milliseconds since the line passed this share of the time, for things that come up where it goes by. Large when it is long ago or all is at rest.
    func since(_ share: Double) -> Double {
        guard let t = time, !isBack else { return share <= reveal ? 1e6 : -1 }
        guard share <= reveal else { return -1 }
        var lo = Self.play.from, hi = t
        for _ in 0..<24 { let m = (lo + hi) / 2, p = min(1, (m - Self.play.from) / (Self.play.to - Self.play.from)); if 0.45 * p + 0.55 * Self.smooth(p) < share { lo = m } else { hi = m } }
        return t - hi
    }
    /// Since the last of it was drawn.
    var done: Double? { time.flatMap { $0 > Self.play.to ? $0 - Self.play.to : nil } }
    static func smooth(_ p: Double) -> Double { let p = min(1, max(0, p)); return p * p * (3 - 2 * p) }
    /// The spring of the films.
    static func spring(_ ms: Double, _ takes: Double, _ damp: Double = 1) -> Double {
        let u = ms / 1000, w = 2 * Double.pi / takes; guard u > 0 else { return 0 }; guard damp < 1 else { return 1 - exp(-w * u) * (1 + w * u) }
        let d = w * (1 - damp * damp).squareRoot(); return 1 - exp(-damp * w * u) * (cos(d * u) + damp * w / d * sin(d * u))
    }
}
