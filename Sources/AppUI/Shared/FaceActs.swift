import SwiftUI

/// What the Mac with two eyes does, and the fact that gives it. One act for each moment, played once. Only a sleeper goes on: it breathes, for a while.
public enum FaceAct: Hashable, Sendable {
    /// The helper does not answer. The pointer or the keys are on Start. It was pressed. It answers again. It did not start.
    case asleep, peeks, starts, wakes(working: Bool), fails
    /// Places with nothing in them yet, or nothing that fits.
    case noAccounts, noChats, notFound, noMacs
    /// The first set-up: hello, another page, a Mac that joined (the row it has, from the top), all is ready.
    case greets, page(Int), joins(Int), ready
    /// Something long was finished, an update went in, a limit was used to the last bit, the first chat was saved.
    case wellDone
    /// He goes down the findings of a review with the person: how many can be seen. The night this Mac stayed up is over.
    case reads(Int), nightShift
    /// Copies on their way to a drive: the tenths that are done. All of it is there and read back.
    case carries(Int), landed
    /// The spent meter under him has wound itself into a spring, and it throws him up once.
    case secondWind
    /// A person is asked for. A Mac that is not reached.
    case waits, away

    /// The level in his lid is a share, in the colour of the symbol whose place he takes.
    var isFilled: Bool { switch self { case .carries, .landed: true; default: false } }
    var isAsleep: Bool { switch self { case .asleep, .peeks, .fails: true; default: false } }
}
/// Him at one moment: the numbers of the films, with nought where his spot is, and what only the acts need: one eye alone (`peek`, the left one under nought) and how much of his lid is filled.
struct MahFace: Equatable {
    var body = MahPose.still, peek = 0.0, full = 0.0
    subscript(_ p: MahPose.Part) -> Double { get { body[p] } set { body[p] = newValue } }
    /// How far his bar is over the floor.
    var up: Double { -body[.y] }
    /// The highest point of his lid over the floor, with its tilt and its stretch.
    var top: Double { let a = abs(body[.turn]) * .pi / 180; return up + 36 + body[.gap] + 120 * body[.high] * cos(a) + 60 * body[.wide] * sin(a) }
}
/// What he does in one act, in the films' own words. Each of his numbers has a value to start from and moves: from a moment on (ms) it goes to a value on a spring that takes so long (s), and under 1 the spring swings.
/// The moves lie one on top of the other, so nothing stops before the next thing begins. It is a rule of time alone and draws nothing.
struct FaceTrack {
    typealias Move = (at: Double, to: Double, takes: Double, damp: Double)
    enum Part: Int, CaseIterable { case gap, high, turn, bar, lean, lookX, lookY, open, barWide, barHigh, peek, full }
    private(set) var from: [Double] = [0, 1, 0, 0, 0, 0, 0, 1, 1, 1, 0, 0], moves = [[Move]](repeating: [], count: Part.allCases.count)
    private var blinks: [Double] = [], shut: [(Double, Double)] = [], leaps: [(at: Double, takes: Double, high: Double)] = []

    static func spring(_ ms: Double, _ takes: Double, _ damp: Double = 1) -> Double {
        let u = ms / 1000, w = 2 * Double.pi / takes; guard u > 0 else { return 0 }; guard damp < 1 else { return 1 - exp(-w * u) * (1 + w * u) }
        let d = w * (1 - damp * damp).squareRoot(); return 1 - exp(-damp * w * u) * (cos(d * u) + damp * w / d * sin(d * u))
    }
    // MARK: Making one
    func starts(_ p: Part, _ v: Double) -> FaceTrack { var t = self; t.from[p.rawValue] = v; return t }
    /// Written as in tools/setup-film: at, to, takes, damp.
    func go(_ p: Part, _ all: Move...) -> FaceTrack { go(p, all) }
    func go(_ p: Part, _ all: [Move]) -> FaceTrack { var t = self; t.moves[p.rawValue] = (t.moves[p.rawValue] + all).sorted { $0.at < $1.at }; return t }
    /// Where he looks: at, across (-17 to 17), down (-14 to 14). Eyes are quicker than all else.
    func looks(_ all: (Double, Double, Double)...) -> FaceTrack { go(.lookX, all.map { ($0.0, $0.1, 0.15, 1) }).go(.lookY, all.map { ($0.0, $0.2, 0.15, 1) }) }
    func blinks(_ at: Double...) -> FaceTrack { var t = self; t.blinks += at; return t }
    /// Both eyes shut from one moment to another.
    func shut(_ a: Double, _ b: Double) -> FaceTrack { var t = self; t.shut.append((a, b)); return t }
    /// The nod of the films: up, down, up. For "yes".
    func nods(_ at: Double, _ k: Double = 1) -> FaceTrack {
        go(.gap, (at, 8 * k, 0.18, 1), (at + 110, -13 * k, 0.14, 1), (at + 250, 8 * k, 0.2, 1), (at + 430, 0, 0.3, 1)).go(.high, (at, 1 + 0.05 * k, 0.18, 1), (at + 110, 1 - 0.11 * k, 0.13, 1), (at + 250, 1 + 0.05 * k, 0.2, 1), (at + 430, 1, 0.3, 1))
    }
    /// A leap on the spot, with the numbers of the one that wakes a Mac: he gathers himself, his lid goes first and pulls the bar after it, over the top the two lean against each other, the bar lands first and the lid comes down on it, wide. All leaps have one gravity.
    /// `at`: when he leaves the floor. `high`: how far. `side`: which way he tilts, and how much. `ready`: how long he gathers himself, 0 for one who is thrown. `falls`: how hard he lands.
    func leaps(_ at: Double, _ high: Double, side d: Double = 1, ready: Double = 240, force c: Double = 1.2, falls l: Double = 1.2) -> FaceTrack {
        var t = self; let takes = 50 * high.squareRoot(), e = at + takes; t.leaps.append((at, takes, high)); let r = 0.37
        if ready > 0 { t = t.go(.gap, (at - ready, -13 * c, 0.26, 1)).go(.high, (at - ready - 12, 1 - 0.12 * c, 0.28, 1)).go(.turn, (at - ready + 20, -4 * d * c, 0.28, 1)).go(.lean, (at - ready, -5 * d * c, 0.28, 1)) }
        return t.go(.gap, (at - 35, 16 * c, 0.2, 1), (at + takes * 0.5, 2, 0.34, 1), (at + takes * 0.8, 9 * c, 0.24, 1), (e + 8, -15 * l, 0.14, 1), (e + 100 + l * 35, 0, r, 0.68))
            .go(.high, (at - 28, 1 + 0.09 * c, 0.18, 1), (at + takes * 0.45, 1, 0.32, 1), (e + 12, 1 - 0.12 * l, 0.13, 1), (e + 105 + l * 45, 1, r + 0.02, 0.64))
            .go(.turn, (at - 30, 9 * d * c, 0.25, 1), (at + takes * 0.55, -3 * d * c, 0.34, 1), (e + 18, 4.5 * d * l, 0.17, 1), (e + 150 + l * 30, 0, r + 0.04, 0.7))
            .go(.bar, (at + 15, -7 * d * c, 0.23, 1), (at + takes * 0.5, 6 * d * c, 0.27, 1), (e - 55, 0, 0.13, 1))
            .go(.lean, (at - 20, 8 * d * c, 0.23, 1), (at + takes * 0.5, 0, 0.34, 1), (e + 5, 6.4 * d * l, 0.17, 1), (e + 140, 0, r + 0.05, 0.72))
            .go(.barWide, (at + 5, 1 - 0.1 * c, 0.18, 1), (at + takes * 0.6, 0.98, 0.26, 1), (e, 1 + 0.08 * l, 0.08, 1), (e + 130, 1, 0.34, 0.6))
            .go(.barHigh, (at + 5, 1 + 0.06 * c, 0.18, 1), (at + takes * 0.6, 1, 0.26, 1), (e, 1 - 0.1 * l, 0.08, 1), (e + 120, 1, 0.32, 0.6))
    }
    /// Joy, when something is done: a high leap with shut eyes, a second small one the other way, and only then he looks at the person.
    func joy(_ at: Double, room: Double, side d: Double = 1) -> FaceTrack {
        let high = Self.leap(104, room), e = at + 50 * high.squareRoot(), low = high * 0.34, second = e + 230, f = second + 50 * low.squareRoot(), k = 0.7 + 0.8 * min(1, high / 104)
        return leaps(at, high, side: d, force: k, falls: k - 0.1).leaps(second, low, side: -d, ready: 100, force: 0.55 * k, falls: 0.55 * k).looks((at - 120, 0, 0)).shut(at - 60, f + 70)
    }

    /// How high a leap may be with so much room over him: his stretch, the air under his lid and his tilt need up to 50 of it, less in a small one. And how much of a stretch on the spot fits.
    static func leap(_ high: Double, _ room: Double) -> Double { max(8, min(high, room - min(50, 16 + 0.3 * room))) }
    static func stretch(_ room: Double) -> Double { min(1, max(0.2, room / 74)) }

    // MARK: Reading one
    /// When all of it is over and he stands at its end: what a spring still has to go then is less than a tenth of a point.
    var length: Double {
        var end = 0.0; for m in moves.joined() { end = max(end, m.at + 1150 * m.takes) }
        for b in blinks { end = max(end, b + 230) }; for s in shut { end = max(end, s.1 + 110) }; for l in leaps { end = max(end, l.at + l.takes) }; return end
    }
    func value(_ p: Part, _ t: Double) -> Double {
        var v = from[p.rawValue], to = v; for m in moves[p.rawValue] { if t > m.at { v += (m.to - to) * Self.spring(t - m.at, m.takes, m.damp) }; to = m.to }; return v
    }
    func ends(_ p: Part) -> Double { moves[p.rawValue].last?.to ?? from[p.rawValue] }
    /// A blink as in the films: 80 ms down, 35 shut, 115 up.
    func lids(_ t: Double) -> Double {
        func seg(_ a: Double, _ b: Double) -> Double { let p = min(max((t - a) / (b - a), 0), 1); return p * p * (3 - 2 * p) }
        var v = 1.0; for b in blinks { v *= 1 - seg(b, b + 80) + seg(b + 115, b + 230) }; for s in shut { v *= 1 - seg(s.0, s.0 + 85) + seg(s.1, s.1 + 110) }; return v
    }
    func up(_ t: Double) -> Double { var h = 0.0; for l in leaps { let p = min(max((t - l.at) / l.takes, 0), 1); h += 4 * l.high * p * (1 - p) }; return h }
}
extension FaceAct {
    /// What stands there when the act comes in with its place. The tired one is tired from the first picture, and a level that is already so high does not rise.
    var enters: FaceActor { switch self { case .greets: FaceActor(stillAt: .away); case .nightShift: FaceActor(begins: self); case .carries: FaceActor(stillAt: self); default: FaceActor(stillAt: .wellDone) } }
    /// `toward`: where the thing that helps lies, seen from the face. -1 to 1 across and, from up to down, the same. `room`: how much of nothing is over his lid where he stands, in his own units.
    func track(toward t: CGVector = .zero, room: Double = 200) -> FaceTrack {
        let x = min(max(t.dx, -1), 1), y = min(max(t.dy, -1), 1), still = FaceTrack(), side = x < 0 ? -1.0 : 1, tall = FaceTrack.stretch(room); func leap(_ h: Double) -> Double { FaceTrack.leap(h, room) }; func soft(_ h: Double) -> Double { 0.6 + 0.4 * leap(h) / h }
        /// He turns to something beside him, as in the pieces left and right, and stays with it.
        func turns(_ f: FaceTrack, _ at: Double, _ x: Double, _ y: Double) -> FaceTrack { f.looks((at, 15 * x, 11 * y)).go(.turn, (at + 70, 5 * x, 0.3, 1)).go(.lean, (at + 80, 7 * x, 0.3, 1)).go(.gap, (at + 80, y < 0 ? 5 : 1, 0.3, 1)) }
        return switch self {
        // Asleep as in the piece where nobody is there: shut eyes, low and wide, the lid hanging over at one side.
        case .asleep: Self.sleeps(still)
        // Nodded off where he stands. The next thing wakes him at once.
        case .away: still.starts(.open, 0).starts(.turn, 6.5).starts(.lean, 4.5).starts(.gap, -2).starts(.high, 0.92)
        // His head comes up a little and one eye, the nearer one, looks at the button.
        case .peeks: Self.sleeps(still).go(.high, (0, 0.96, 0.3, 1)).go(.turn, (0, 12 * side, 0.34, 1)).go(.lean, (0, 6 * side, 0.34, 1)).go(.gap, (0, 4, 0.3, 1)).go(.peek, (60, 0.78 * side, 0.16, 1)).looks((60, 11 * x, 6 * y))
        // Pressed: up into the longest stretch there is, with the eyes shut, then two heavy lids. It has not answered yet, so he is not awake yet.
        case .starts: Self.sleeps(still).go(.high, (0, 0.8, 0.16, 1), (110, 1 + 0.2 * tall, 0.24, 1), (470, 0.95, 0.26, 1), (620, 1, 0.34, 0.7)).go(.turn, (0, 9, 0.16, 1), (120, -6, 0.26, 1), (470, 3, 0.34, 1)).go(.lean, (0, 6, 0.16, 1), (120, -3, 0.26, 1), (470, 0, 0.34, 1)).go(.gap, (0, -8, 0.16, 1), (110, 30 * tall, 0.24, 1), (470, -6, 0.24, 1), (620, 0, 0.34, 0.7)).go(.bar, (110, -2, 0.24, 1), (470, 0, 0.24, 1)).go(.open, (560, 0.42, 0.2, 1))
        // Wide awake with a hop, as he is woken in the films; one blink; over the list while its figures come back; at the person.
        case .wakes: still.starts(.open, 0.42).go(.open, (0, 1.3, 0.14, 1), (420, 1, 0.3, 1)).leaps(130, leap(46), side: -side, ready: 130, force: 1.2 * soft(46), falls: 0.9).blinks(640).looks((0, 0, 0), (690, -13, 9), (1080, 0, 0))
        // Nobody answered: his eyes get heavy, his head goes down in two nods and hangs over again.
        case .fails: still.starts(.open, 0.42).go(.open, (0, 0.8, 0.2, 1), (200, 0.34, 0.3, 1), (560, 0, 0.2, 1)).go(.high, (60, 0.95, 0.3, 1), (420, 0.99, 0.3, 1), (640, Self.lowHigh, 0.34, 1)).go(.gap, (60, -5, 0.3, 1), (420, 1, 0.3, 1), (640, 0, 0.3, 1)).go(.turn, (200, 6.5, 0.4, 1), (420, 4, 0.3, 1), (640, Self.lowTurn, 0.42, 0.8)).go(.lean, (200, 4.5, 0.4, 1), (640, Self.lowLean, 0.42, 0.8)).go(.bar, (700, 2, 0.4, 1)).looks((200, 2, 8))
        // Left, right, nobody; then to the button, where he stays.
        case .noAccounts: turns(turns(turns(still, 300, -1, 0.2), 1000, 1, 0.2), 1680, 0.8 * x, 0.9 * y).go(.high, (330, 0.97, 0.26, 1), (520, 1, 0.3, 1), (1030, 0.97, 0.26, 1), (1220, 1, 0.3, 1)).blinks(960, 1640)
        // Down to the empty page, along it, and up again.
        case .noChats: still.looks((260, -11, 12), (820, 11, 12), (1420, 0, 0)).go(.gap, (240, -11, 0.22, 1), (800, -8, 0.2, 1), (1400, 6, 0.24, 1), (1580, 0, 0.32, 0.7)).go(.high, (230, 0.91, 0.24, 1), (800, 0.93, 0.2, 1), (1400, 1.04, 0.24, 1), (1580, 1, 0.32, 0.7)).go(.turn, (280, -5, 0.3, 1), (840, 5, 0.3, 1), (1420, 0, 0.34, 1)).go(.lean, (280, -7, 0.3, 1), (840, 7, 0.3, 1), (1420, 0, 0.34, 1)).blinks(780, 1540)
        // Along the lines, one under the other, as somebody reads; a blink; at the person.
        case .notFound: still.starts(.lookX, -8).starts(.lookY, -6).looks((60, -14, -8), (380, 14, -7), (760, -14, 2), (1080, 14, 3), (1420, -12, 11), (1760, 0, 0)).go(.turn, (120, -3, 0.3, 1), (420, 4, 0.3, 1), (800, -3, 0.3, 1), (1120, 4, 0.3, 1), (1460, -4, 0.3, 1), (1780, 0, 0.34, 1)).go(.lean, (120, -5, 0.3, 1), (420, 6, 0.3, 1), (800, -5, 0.3, 1), (1120, 6, 0.3, 1), (1460, -5, 0.3, 1), (1780, 0, 0.34, 1)).go(.gap, (60, 5, 0.3, 1), (760, 0, 0.3, 1), (1420, -7, 0.24, 1), (1760, 0, 0.32, 0.7)).go(.high, (60, 1.03, 0.3, 1), (760, 1, 0.3, 1), (1420, 0.94, 0.24, 1), (1760, 1, 0.32, 0.7)).blinks(1720)
        // Is there another one beside me? He makes himself tall and looks over the edge at each side.
        case .noMacs: turns(still.looks((280, 15, -3), (1000, -15, -3)).go(.gap, (240, -9, 0.18, 1), (340, 24 * tall, 0.26, 1), (960, 12 * tall, 0.18, 1), (1080, 24 * tall, 0.26, 1), (1640, -6, 0.2, 1), (1800, 1, 0.34, 0.68)).go(.high, (240, 0.92, 0.18, 1), (340, 1 + 0.08 * tall, 0.26, 1), (1640, 0.94, 0.2, 1), (1800, 1, 0.34, 0.66)).go(.turn, (330, 11, 0.3, 1), (1060, -11, 0.3, 1)).go(.lean, (330, 10, 0.3, 1), (1060, -10, 0.3, 1)).go(.bar, (360, 3, 0.26, 1), (1090, -3, 0.26, 1), (1640, 0, 0.2, 1)).blinks(960), 1620, 0.8 * x, 0.9 * y)
        // He wakes, sees who is there, and leaps for joy.
        case .greets: still.starts(.open, 0).starts(.turn, 6.5).starts(.lean, 4.5).starts(.gap, -2).starts(.high, 0.92).go(.open, (60, 1.25, 0.14, 1), (420, 1, 0.3, 1)).go(.turn, (40, 0, 0.26, 1)).go(.lean, (40, 0, 0.26, 1)).go(.gap, (40, 14, 0.2, 1), (220, 0, 0.3, 1)).go(.high, (40, 1.06, 0.2, 1), (220, 1, 0.3, 1)).leaps(760, leap(74), side: 1, force: 1.2 * soft(74), falls: 1.2).shut(700, 1330).blinks(330)
        // The next page comes in from the right.
        case .page: still.looks((0, 15, 2), (420, 2, 10), (980, 0, 0)).go(.turn, (70, 6, 0.3, 1), (460, 0, 0.34, 1)).go(.lean, (80, 8, 0.3, 1), (460, 0, 0.34, 1)).go(.gap, (80, 5, 0.3, 1), (420, -7, 0.22, 1), (960, 4, 0.24, 1), (1120, 0, 0.32, 0.7)).go(.high, (80, 1.02, 0.3, 1), (420, 0.94, 0.24, 1), (960, 1.03, 0.24, 1), (1120, 1, 0.32, 0.7)).blinks(940)
        // One has come: at its row, and he leaps for it.
        case .joins(let row): still.looks((0, 11 * (x == 0 ? 0.6 : x), min(13, 6 + 2.5 * Double(row))), (980, 0, 0)).leaps(420, leap(74), side: side, force: 1.2 * soft(74), falls: 1.35).shut(360, 960).blinks(1240)
        // It is done.
        case .ready, .wellDone: still.go(.gap, (0, 8, 0.18, 1)).go(.high, (0, 1.05, 0.18, 1)).joy(300, room: room)
        // Left and down, one finding after the other in the time their cards take to come. Up to the person with a blink on the way. Glad.
        case .reads(let n): Self.reads(still, min(max(n, 1), 6)).leaps(950, leap(56), side: 1, ready: 200, force: 1.2 * soft(56), falls: 1.0).shut(895, 1390)
        // Heavy lids and a look at the floor; shut, and the longest stretch there is; down with a squash, wide awake; at the person, and yes.
        case .nightShift: Self.tired(still).looks((120, 0, 12), (330, 0, 0)).go(.open, (700, 1.2, 0.14, 1), (900, 1, 0.3, 1)).shut(250, 720).go(.gap, (240, -13, 0.2, 1), (400, 34 * tall, 0.24, 1), (700, -15, 0.14, 1), (830, 0, 0.36, 0.68)).go(.high, (230, 0.84, 0.22, 1), (400, 1 + 0.22 * tall, 0.24, 1), (700, 0.86, 0.13, 1), (840, 1, 0.38, 0.64)).go(.turn, (240, 0, 0.2, 1), (420, -7, 0.26, 1), (700, 3, 0.2, 1), (850, 0, 0.36, 0.7)).go(.lean, (240, 0, 0.24, 1)).leaps(1040, leap(36), side: 1, ready: 170, force: soft(36), falls: 0.9).shut(985, 1390)
        // The level, and nothing else. At the start and at the half he looks where it all goes.
        case .carries(let n): { let f = still.starts(.full, Double(min(max(n, 0), 10)) / 10); return n == 0 || n == 5 ? f.looks((100, 14 * x, 10 * y), (820, 0, 0)).go(.turn, (170, 5 * x, 0.3, 1), (880, 0, 0.34, 1)).go(.lean, (180, 7 * x, 0.3, 1), (880, 0, 0.34, 1)).blinks(780) : f }()
        // Full to the top, and he leaps; while he is up there the level goes: it is over there now.
        case .landed: still.starts(.full, 1).go(.full, (560, 0, 0.42, 1)).joy(280, room: room)
        // Everything he does on the spent meter: SecondWind.
        case .secondWind: still.looks((60, 14, 9), (330, 0, 12), (1120, 0, 0)).go(.gap, (150, -10, 0.3, 1), (470, -17, 0.14, 1)).go(.high, (140, 0.9, 0.3, 1), (460, 0.76, 0.16, 1)).go(.turn, (90, 4, 0.3, 1), (330, -4, 0.28, 1)).go(.lean, (90, 5, 0.3, 1), (330, -4, 0.28, 1)).leaps(SecondWind.thrown * 1000, SecondWind.high, side: 1.35, ready: 0, force: 1.35, falls: 1.3).shut(SecondWind.thrown * 1000 - 70, 1180)
        // Somebody is asked for: he makes himself tall, with wide eyes, and stays a little turned to where the person is.
        case .waits: still.starts(.open, 1).go(.open, (0, 1.22, 0.16, 1), (900, 1.12, 0.3, 1)).looks((0, 0, -9), (900, 0, -5)).go(.gap, (0, -9, 0.17, 1), (120, 16 * tall, 0.24, 1), (900, 4, 0.3, 1)).go(.high, (0, 0.92, 0.17, 1), (120, 1 + 0.06 * tall, 0.24, 1), (900, 1, 0.3, 1)).go(.turn, (110, -8, 0.3, 1), (900, -4, 0.3, 1)).go(.lean, (110, -5, 0.3, 1), (900, -3, 0.3, 1)).blinks(860)
        }
    }
    /// How he hangs when he sleeps.
    private static let lowTurn = 21.0, lowLean = -6.0, lowHigh = 0.88
    private static func sleeps(_ t: FaceTrack) -> FaceTrack { t.starts(.open, 0).starts(.turn, lowTurn).starts(.lean, lowLean).starts(.high, lowHigh).starts(.bar, 2).starts(.lookX, 2).starts(.lookY, 8) }
    private static func tired(_ t: FaceTrack) -> FaceTrack { t.starts(.open, 0.42).starts(.gap, -6).starts(.high, 0.93).starts(.turn, 5).starts(.lean, 4).starts(.lookY, 7) }
    private static func reads(_ t: FaceTrack, _ n: Int) -> FaceTrack {
        var f = t; for i in 0..<n { let down = -3 + 3 * Double(i); f = f.looks((i == 0 ? 0 : 100 * Double(i), -14 + Double(i), down)) }
        return f.looks((620, 0, 0)).go(.turn, (60, -6, 0.3, 1), (640, 0, 0.34, 1)).go(.lean, (70, -8, 0.3, 1), (640, 0, 0.34, 1)).go(.gap, (60, -2 - 1.5 * Double(n), 0.3, 1), (620, 5, 0.22, 1)).go(.high, (60, 1 - 0.012 * Double(n), 0.3, 1), (620, 1.03, 0.22, 1)).blinks(600)
    }
}
/// The face on its way through an act. Whatever comes in between, he goes on from where he is and with the speed he has, and he ends standing still. It knows nothing of screens, so every frame can be tested.
struct FaceActor {
    private(set) var act: FaceAct, t = 0.0
    /// How deep a sleeper has breathed in, 0 to 1: it lifts his lid a little.
    var breath = 0.0
    private var tracks: [(track: FaceTrack, at: Double)]
    /// What was there when the last act began and was not in it: how far each number was off, and how fast it was going. It goes away on a spring.
    private var off = [Double](repeating: 0, count: 13), speed = [Double](repeating: 0, count: 13), since = -1e9
    private static let goes = 0.34, eyes = 0.18

    /// Standing still at the end of an act: the first frame, and all there is with Reduce Motion.
    init(stillAt a: FaceAct, toward: CGVector = .zero) { act = a; tracks = [(a.track(toward: toward), -1e9)] }
    /// Standing as in the first picture of an act.
    init(begins a: FaceAct) { act = a; var f = FaceTrack(); let t = a.track(); for p in FaceTrack.Part.allCases { f = f.starts(p, t.from[p.rawValue]) }; tracks = [(f, -1e9)] }
    /// A press answered at once still gets its whole stretch; the next act waits for it.
    static let stretch = 0.62
    mutating func play(_ a: FaceAct, toward: CGVector = .zero, room: Double = 200) {
        var late = 0.0; let next = a.track(toward: toward, room: room)
        if case .wakes = a, act == .starts || act.isAsleep {
            if act == .starts, let s = tracks.last, tracks.count == 1 { late = max(0, s.at + Self.stretch - t) } else {      // it came back by itself: the stretch belongs to it all the same
                begin(FaceAct.starts.track(toward: toward, room: room)); late = Self.stretch }
        }
        act = a; if late > 0 { tracks = [tracks[tracks.count - 1], (next, t + late)] } else { begin(next) }
    }
    /// A new act, from here and at this speed.
    private mutating func begin(_ next: FaceTrack) {
        let a = values(t), b = values(t - 1.0 / 240); tracks = [(next, t)]; since = -1e9; breath = 0; let c = values(t), d = values(t + 1.0 / 240)
        for i in off.indices { off[i] = a[i] - c[i]; speed[i] = (a[i] - b[i]) * 240 - (d[i] - c[i]) * 240 }; since = t
        off[7] = a[7] - c[7]; speed[7] = 0      // lids have no weight
    }
    /// The second of two begins where the first one is.
    private mutating func turn() { if tracks.count > 1, t >= tracks[1].at { let n = tracks[1]; tracks.removeLast(); let was = t; t = n.at; begin(n.track); t = was } }
    /// One frame. False when nothing moves any more, so the clock can stop.
    mutating func step(_ dt: Double) -> Bool { t += dt; turn(); return isMoving }
    var isMoving: Bool { tracks.count > 1 || (t - tracks[0].at) * 1000 < tracks[0].track.length || t - since < 0.6 }
    /// The numbers of the track and what is still left of before: those of `FaceTrack.Part`, and the height of a leap.
    private func values(_ t: Double) -> [Double] {
        let (f, at) = tracks[0], ms = (t - at) * 1000, isOver = ms >= f.length; var v = FaceTrack.Part.allCases.map { isOver ? f.ends($0) : f.value($0, ms) }; if !isOver { v[7] *= f.lids(ms) }; v.append(isOver ? 0 : f.up(ms)); v[1] += 0.045 * breath; v[2] += 0.8 * breath
        let u = t - since; guard u < 0.6 else { return v }
        for i in v.indices { let w = 2 * Double.pi / ((5...7).contains(i) || i == 10 ? Self.eyes : Self.goes); v[i] += (off[i] + (speed[i] + w * off[i]) * max(0, u)) * exp(-w * max(0, u)) * (1 - min(1, max(0, (u - 0.5) / 0.1))) }
        return v
    }
    /// The whole of him, made from these numbers as the films make it: what he loses in height he gets in width, a tilted lid never goes into its bar, a tilted bar never into the floor, and the lid goes with the bar.
    var pose: MahFace {
        let v = values(t); var f = MahFace(); let raw = v[0], high = max(0.4, v[1]), turn = v[2], bar = v[3], rad = Double.pi / 180, room = -14 + 84 * abs(sin((turn - bar) * rad))
        let gap = raw > room + 12 ? raw : room + 12 * exp((raw - room - 12) / 12)
        f[.gap] = abs(gap) < 0.0001 ? 0 : gap; f[.high] = high; f[.wide] = 1 / high.squareRoot(); f[.turn] = turn; f[.lineTurn] = bar; f[.dx] = v[4] + (27 + gap) * sin(bar * rad) * 0.85; f[.y] = -max(v[12], 96 * sin(abs(bar * rad)))
        f[.lookX] = v[5]; f[.lookY] = v[6]; f[.open] = max(0, v[7]); f[.lineWide] = v[8]; f[.lineHigh] = v[9]; f.peek = v[10]; f.full = min(max(v[11], 0), 1); return f
    }
    var filled: Double { pose.full }
}
/// A sleeper's breath, 0 to 1: in, held for a moment, slowly out, a rest. It ends by itself.
enum FaceBreath {
    static let seconds = 4.8, times = 12
    /// When its height changes: eight times in, ten times out, never while it is held.
    static let steps: [Double] = {
        let rise: [Double] = (1...8).map { 1.7 * Double($0) / 8 }, fall: [Double] = (1...10).map { 1.9 + 2.1 * Double($0) / 10 }
        return rise + fall
    }()
    static func lift(_ t: Double) -> Double {
        func ease(_ p: Double) -> Double { let p = min(max(p, 0), 1); return p * p * (3 - 2 * p) }
        let s = t.truncatingRemainder(dividingBy: seconds); return ease(s / 1.7) - ease((s - 1.9) / 2.1)
    }
}
