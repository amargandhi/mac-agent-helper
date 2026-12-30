import SwiftUI
import HelperCore

/// A limit of an account that began a new period, as a reading has shown. Only the helper says so, from two readings of one account. It is never worked out here from the time of a reset.
struct ResetSeen: Equatable {
    /// One for each period, the same after a restart and from whichever Mac it was read.
    var id: String, account: String, window: String
    var at: Date, before: Double      // when it was read, and the share used by the last reading of the old period
}
extension ResetSeen {
    /// Every reset the helper tells of in the fleet answer the panel reads anyway.
    static func all(_ f: FleetSnapshot) -> [ResetSeen] { f.accounts.filter { $0.limits.state == .live }.flatMap { a in (a.paces ?? []).compactMap(\.reset).filter { $0.account == a.id }.map { .init(id: $0.id, account: $0.account, window: $0.window, at: $0.observedAt, before: $0.usedBefore) } } }
}
/// One reset on show. `used` is what a live reading says now, so the meter always ends at the true figure.
struct ResetPlay: Equatable {
    var fact: ResetSeen, name: String, isWeek: Bool, before: Double, used: Double, said: String, hue: Hue, isLeft: Bool
    var words: String { isWeek ? PanelWords.weekStarted(name) : PanelWords.hoursStarted(name) }
    /// The one to show, or nil. A week goes before five hours, and the newest before the others. One seen long ago is no news: a tenth of its period, so half an hour for five hours.
    static func pick(_ facts: [ResetSeen], in p: PanelPicture, isLeft: Bool, now: Date = Date(), told: (ResetSeen, Date?) -> Bool) -> ResetPlay? {
        facts.compactMap { f -> ResetPlay? in
            guard let length = length(f.window), f.at <= now.addingTimeInterval(60), now.timeIntervalSince(f.at) < length / 10, let a = p.accounts.all.first(where: { $0.id == f.account }), a.warning == nil,
                  let m = a.meters.first(where: { $0.id == f.window }), let used = m.current, used < f.before, !told(f, m.to) else { return nil }
            return .init(fact: f, name: a.name, isWeek: length > 86400, before: min(100, max(0, f.before)), used: min(100, max(0, used)), said: m.said, hue: m.hue, isLeft: isLeft)
        }.max { ($0.isWeek ? 1 : 0, $0.fact.at) < ($1.isWeek ? 1 : 0, $1.fact.at) }
    }
    /// Made up, for the preview in Settings and for pictures. It touches no reading and no setting.
    static func sample(isLeft: Bool, run: Int = 0) -> ResetPlay {
        let f = PanelWords.percent(isLeft ? 98 : 2)
        return .init(fact: .init(id: "sample/\(run)", account: "", window: "week", at: .distantPast, before: 100), name: Provider.claude.title, isWeek: true, before: 100, used: 2, said: isLeft ? PanelWords.left(f) : PanelWords.used(f), hue: Hue.of(.claude), isLeft: isLeft)
    }
    static func length(_ window: String) -> Double? { switch window { case "5h": 18_000; case "week": 604_800; default: nil } }
}

/// "Second wind": he stands on the spent meter. It runs in under him and folds itself into a spring while he gathers himself and presses it down; it throws him up, and he comes down wide on the meter as it is now.
/// Worked out from the time alone, so each frame can be looked at and tested. In points, but for the leap, which is in his own units.
struct SecondWind: Equatable {
    /// Where the meter's stroke begins and ends, how tall it stands as a spring, how high his floor is over the meter without his leap, and how far the meter gives under his landing.
    var from = 0.0, to = 0.0, tall = 0.0, carries = 0.0, gives = 0.0
    static let seconds = 1.6, side = 36.0, middle = 18.0, half = 11.5, pen = 4.0, folds = 3
    /// When it lets go, how high it throws him, and when he is down again: a leap as all of his are.
    static let thrown = 0.6, high = 92.0, lands = thrown + 0.05 * high.squareRoot()
    /// `width`: of the whole meter. `was` and `now`: how long the meter is, 0 to 1, before and after.
    static func at(_ t: Double, width: Double, was: Double, now: Double) -> SecondWind {
        func end(_ share: Double) -> Double { share <= 0.002 ? 0 : max(pen + 1, share * width) }
        guard t < seconds else { return .init(from: 0, to: end(now)) }
        func go(_ at: Double, _ takes: Double, _ damp: Double = 1) -> Double { FaceTrack.spring((t - at) * 1000, takes, damp) }
        let wind = go(0.1, 0.34), out = go(lands - 0.2, 0.3, 0.9)
        // The spring grows while the rest of the meter runs into it, goes down under his weight, and then all the way out. In the air he is above it.
        let pressed = 7.5, held = 12 * go(0.2, 0.26) - (12 - pressed) * go(0.42, 0.16), p = min(max((t - thrown) / (lands - thrown), 0), 1), carries = t < thrown ? held : pressed * (1 - p), under = carries + 4 * high * p * (1 - p) * side / MahMark.wide
        let tall = t < thrown ? held : min(under, max(0, pressed + 15 * go(thrown, 0.1) - (pressed + 15) * go(thrown + 0.13, 0.2, 0.62))) * (1 - go(lands - 0.2, 0.12))
        let u = t - lands, gives = u > 0 ? 1.6 * exp(-9 * u) * sin(2 * .pi * u / 0.3) : 0
        return .init(from: (middle - half) * wind * (1 - min(1, out)), to: max(0, end(was) + (middle + half - end(was)) * wind + (end(now) - middle - half) * out), tall: max(0, tall), carries: max(0, carries), gives: gives)
    }
    /// The stroke, on a base line `y`, with the thickness of the meter all the way. Not folded it is a straight line.
    func path(y: Double) -> Path {
        guard to > from + 0.5 else { return Path() }; let r = min(Self.pen / 2, (to - from) / 2), a = from + r, b = max(to - r, a + 0.01)
        return Path { q in q.move(to: .init(x: a, y: y)); q.addLine(to: .init(x: b, y: y)); guard tall > 0.3 else { return }
            for i in 1...Self.folds { q.addLine(to: .init(x: i % 2 == 1 ? a : b, y: y - tall * Double(i) / Double(Self.folds))) } }
    }
    /// He at this time of the scene. After the end he is awake and at rest.
    static func pose(_ t: Double) -> MahFace {
        guard t < seconds else { return FaceActor(stillAt: .secondWind).pose }
        var a = FaceAct.secondWind.enters; a.play(.secondWind); _ = a.step(max(0, t)); return a.pose
    }
}
/// The scene in one line of the panel or of Settings: he on his meter, the words, and the figure.
struct SecondWindScene: View {
    let play: ResetPlay; var plays = true
    /// For pictures: this moment of it, and nothing moves.
    var frozen: Double?
    @Environment(\.accessibilityReduceMotion) private var isStill
    @Environment(\.isStillPicture) private var isPicture
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var density
    @State private var began: Date?
    @State private var isDone = false
    /// Free room for the leap over the line, and for the meter that gives under it. The line itself stays as high as it is.
    private static let over: CGFloat = 16, under: CGFloat = 4
    private var moves: Bool { plays && !isStill && !isPicture && frozen == nil && !isDone }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TimelineView(.animation(paused: !moves)) { c in
                let t = frozen ?? (moves ? began.map { max(0, c.date.timeIntervalSince($0)) } ?? 0 : SecondWind.seconds)
                stage(t)
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(PanelWords.join([play.words, play.said]))
        .task { guard moves else { return }; began = Date(); try? await Task.sleep(for: .seconds(SecondWind.seconds), tolerance: .milliseconds(50)); if !Task.isCancelled { isDone = true } }
    }
    private func share(_ used: Double) -> Double { (play.isLeft ? 100 - used : used) / 100 }
    private func stage(_ t: Double) -> some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height, s = SecondWind.at(t, width: w, was: share(play.before), now: share(play.used))
            ZStack(alignment: .topLeading) {
                Canvas { c, _ in
                    let y = Self.over + h - 2 + s.gives, pen = SecondWind.pen
                    c.fill(Path(roundedRect: .init(x: 0, y: y - pen / 2, width: w, height: pen), cornerRadius: pen / 2), with: .color(.primary.opacity(0.1)))
                    c.stroke(s.path(y: y), with: .color(play.hue.solid), style: .init(lineWidth: pen, lineCap: .round, lineJoin: .round))
                    // By the same clock as the spring, so it is the spring that throws him.
                    let him = SecondWind.pose(t), k = SecondWind.side / MahMark.wide
                    c.withCGContext { cg in
                        cg.translateBy(x: SecondWind.middle, y: y - pen / 2 - s.carries); cg.scaleBy(x: k, y: k)
                        MahMark.draw(him.body, cg, ink: MahMark.ink(dark: scheme == .dark), grid: t < SecondWind.seconds ? nil : k * density)
                    }
                }
                .frame(width: w, height: h + Self.over + Self.under).offset(y: -Self.over).allowsHitTesting(false)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(play.words).font(PanelLook.innerName).lineLimit(2).fixedSize(horizontal: false, vertical: true); Spacer(minLength: 0)
                    // The new figure is only said once the meter shows it.
                    Text(play.said).font(PanelLook.second).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize().opacity(t > SecondWind.lands + 0.1 ? 1 : 0)
                }
                .padding(.leading, SecondWind.side + 12).frame(height: h - 9, alignment: .bottomLeading)
            }
        }
        .frame(height: 54)
    }
}
/// The line at the top of the panel, in the place of other good news.
struct PanelResetLine: View {
    let play: ResetPlay, plays: Bool; var frozen: Double?
    var body: some View { SecondWindScene(play: play, plays: plays, frozen: frozen).id(play.fact.id).padding(.horizontal, PanelLook.pad).padding(.bottom, 6) }
}
