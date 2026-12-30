import Foundation

/// One recorded piece of a set-up film: which things are in it, their drawing steps, and every number of them over time. Made by tools/setup-film/record.js from the agreed films.
final class FilmPiece: Sendable {
    /// The drawing steps of a thing. Two pictures of it with the same steps differ only in their numbers.
    struct Steps: Equatable, Sendable { let id: Int, ops: [Int32], first: [Double] }
    fileprivate struct Line: Sendable { let at: [Int32], value: [Float]
        func callAsFunction(_ t: Double) -> Double {
            guard at.count > 1, t > Double(at[0]) else { return Double(value.first ?? 0) }
            guard t < Double(at[at.count - 1]) else { return Double(value[value.count - 1]) }
            var lo = 0, hi = at.count - 1; while hi - lo > 1 { let m = (lo + hi) / 2; if Double(at[m]) <= t { lo = m } else { hi = m } }
            let a = Double(at[lo]), b = Double(at[hi]), p = (t - a) / (b - a); return Double(value[lo]) + (Double(value[hi]) - Double(value[lo])) * p
        }
    }
    fileprivate struct Span: Sendable { let thing: Int, steps: Int, from: Int, count: Int, still: [Double], moving: [(Int, Line)] }
    let name: String, length: Double, colours: [UInt32], marks: [String: Double]
    private let things: [String], steps: [Steps], camera: [Line], spans: [Span], orders: [(Int, [Int])], tick: Double, count: Int
    private static let finest = [0.02, 0.01, 0.0002, 0.002]

    static let folder: URL? = (Language.home == .main ? Bundle.main : .module).url(forResource: "Films", withExtension: nil)
    @MainActor private static var kept: [String: FilmPiece] = [:]
    /// Read once while the set-up window is open. A piece that is not there is an empty one, so a damaged app still shows its pages.
    @MainActor static func named(_ n: String) -> FilmPiece {
        if let p = kept[n] { return p }
        let p = folder.flatMap { try? Data(contentsOf: $0.appending(path: n + ".mahfilm")) }.flatMap { FilmPiece(n, $0) } ?? FilmPiece(n); kept[n] = p; return p
    }
    /// Watch uses the row too. A picture still on screen holds its own pieces.
    @MainActor static func forget() { kept = kept.filter { $0.key == "row" } }

    private init(_ n: String) { name = n; length = 0; colours = []; marks = [:]; things = []; steps = []; camera = []; spans = []; orders = []; tick = 4; count = 0 }
    init?(_ n: String, _ packed: Data) {
        guard let raw = try? (packed as NSData).decompressed(using: .zlib) as Data else { return nil }
        var r = Bytes([UInt8](raw)); name = n; guard r.u() == 1 else { return nil }
        tick = Double(r.u()); count = r.u(); guard count > 0 else { return nil }; length = Double(count - 1) * tick
        colours = r.list { UInt32($0.u()) }; things = r.list { $0.word() }
        var kinds: [[Int]] = [], first: [[Int]] = [], all: [Steps] = []
        for i in 0..<r.u() {
            let ops = r.list { Int32($0.u()) }, k = r.list { ($0.u(), $0.i()) }
            guard k.allSatisfy({ $0.0 < 4 }) else { return nil }
            kinds.append(k.map(\.0)); first.append(k.map(\.1)); all.append(Steps(id: i, ops: ops, first: k.map { Double($0.1) * Self.finest[$0.0] }))
        }
        steps = all
        func line(_ r: inout Bytes, _ kind: Int) -> Line { var a = 0, b = 0; let l: [(Int32, Float)] = r.list { a += $0.u(); b += $0.i(); return (Int32(clamping: a), Float(Double(b) * Self.finest[kind])) }; return Line(at: l.map(\.0), value: l.map(\.1)) }
        camera = [2, 0, 0].map { line(&r, $0) }
        var read: [Span] = []
        for _ in 0..<r.u() {
            let thing = r.u(), s = r.u(), from = r.u(), n = r.u(); guard s < all.count, thing < things.count else { return nil }
            var still = all[s].first, at = 0, moving: [(Int, Line)] = []
            for _ in 0..<r.u() { at += r.u(); let d = r.i(); guard at < still.count else { return nil }; still[at] = Double(first[s][at] + d) * Self.finest[kinds[s][at]] }
            at = 0; for _ in 0..<r.u() { at += r.u(); guard at < still.count else { return nil }; moving.append((at, line(&r, kinds[s][at]))) }
            read.append(Span(thing: thing, steps: s, from: from, count: n, still: still, moving: moving))
        }
        spans = read; orders = r.list { ($0.u(), $0.list { $0.u() }) }
        marks = Dictionary(r.list { ($0.word(), Double($0.u())) }) { a, _ in a }
        guard r.isWhole else { return nil }
    }

    /// The picture at a time in ms. Between two recorded pictures it goes straight from one to the other.
    func picture(at ms: Double) -> FilmPicture {
        guard count > 0 else { return FilmPicture(camera: .init(size: 1, x: 0, y: 0), things: []) }
        let t = min(max(ms, 0), length) / tick, i = Int(t)
        var here: [Int: FilmPicture.Thing] = [:]
        for s in spans where i >= s.from && i < s.from + s.count {
            var v = s.still; let q = t - Double(s.from); for (k, l) in s.moving { v[k] = l(q) }
            here[s.thing] = .init(name: things[s.thing], piece: self, steps: steps[s.steps], values: v)
        }
        let order = orders.last { $0.0 <= i }?.1 ?? []
        return FilmPicture(camera: .init(size: camera[0](t), x: camera[1](t), y: camera[2](t)), things: order.compactMap { here[$0] })
    }
}

/// What is to be drawn at one moment: things from back to front, seen by a camera (picture = world * size + x, y).
struct FilmPicture {
    struct Camera: Equatable { var size: Double, x: Double, y: Double
        static func + (a: Camera, b: Camera) -> Camera { .init(size: a.size + b.size, x: a.x + b.x, y: a.y + b.y) }
        static func - (a: Camera, b: Camera) -> Camera { .init(size: a.size - b.size, x: a.x - b.x, y: a.y - b.y) }
        static func * (a: Camera, p: Double) -> Camera { .init(size: a.size * p, x: a.x * p, y: a.y * p) }
        /// On the floor: which place of the world is in the middle, and how large it is.
        static func over(_ middle: Double, _ size: Double) -> Camera { .init(size: size, x: 480 - middle * size, y: FilmPicture.ground * (1 - size)) }
    }
    struct Thing {
        var name: String, piece: FilmPiece, steps: FilmPiece.Steps, values: [Double]
        /// Moved as one, on top of its own numbers. And how much of it is there.
        var moved = CGAffineTransform.identity, alpha = 1.0
        /// For a Mac and what is on it: its light, on top of what the film says, and which Mac it is.
        var light = 1.0, shape = SetupFilmFacts.Shape.macBook
        /// mac.2, copy.2.flat: which Mac it belongs to.
        var mac: Int? { let w = name.split(separator: "."); return w.count > 1 && (w[0] == "mac" || w[0] == "copy") ? Int(w[1]) : nil }
        /// A Mac's place, whatever else is drawn with it.
        var stands: Double? {
            guard name.hasPrefix("mac.") else { return nil }; var i = 0, k = 0
            while i < steps.ops.count { switch steps.ops[i] { case 1: i += 1; case 2, 4: i += 1; k += 2; case 3, 5: i += 1; k += 1; case 15: return k < values.count ? values[k] : nil; default: return nil } }; return nil
        }
        /// The drive with nothing in it: its three small copies stand above its window, where they are cut off. Their places are the same numbers from the end in every piece.
        mutating func empties() { guard name == "drive" || name == "window", values.count > 400 else { return }; for i in [297, 240, 183] { values[values.count - i] -= 54 } }
        func isLike(_ o: Thing) -> Bool { name == o.name && values.count == o.values.count && (piece === o.piece && steps.id == o.steps.id || steps.ops == o.steps.ops && piece.colours == o.piece.colours) }
    }
    static let ground = 404.0
    var camera: Camera, things: [Thing]
    subscript(_ name: String) -> Thing? { get { things.first { $0.name == name } } set { if let i = things.firstIndex(where: { $0.name == name }) { if let newValue { things[i] = newValue } else { things.remove(at: i) } } else if let newValue { things.append(newValue) } } }
    var mah: MahPose? { get { self["mah"].map { MahPose($0.values) } } set { if let newValue, var t = self["mah"] { t.values = newValue.values; self["mah"] = t } } }
}
/// His numbers: where his line stands, and what his head and eyes do.
struct MahPose { var values: [Double]
    enum Part: Int { case x, y, gap, dx, turn, lineTurn, wide, high, lineWide, lineHigh, lookX, lookY, open, size }
    init(_ v: [Double]) { values = v }
    subscript(_ p: Part) -> Double { get { values.indices.contains(p.rawValue) ? values[p.rawValue] : 0 } set { if values.indices.contains(p.rawValue) { values[p.rawValue] = newValue } } }
    static let atRest: [Double] = [480, FilmPicture.ground, 0, 0, 0, 0, 1, 1, 1, 1, 0, 0, 1, 1]
}

private struct Bytes {
    let b: [UInt8]; var at = 0, isBad = false
    init(_ b: [UInt8]) { self.b = b }
    var isWhole: Bool { !isBad && at == b.count }
    mutating func u() -> Int { var v = 0, m = 0; while at < b.count, m < 56 { let c = Int(b[at]); at += 1; v |= (c & 127) << m; if c < 128 { return v }; m += 7 }; isBad = true; return 0 }
    mutating func i() -> Int { let v = u(); return v & 1 == 1 ? -(v + 1) / 2 : v / 2 }
    mutating func word() -> String { let n = u(); guard n <= b.count - at else { isBad = true; return "" }; defer { at += n }; return String(decoding: b[at..<at + n], as: UTF8.self) }
    mutating func list<T>(_ f: (inout Bytes) -> T) -> [T] { let n = u(); guard n <= b.count else { isBad = true; return [] }; var l: [T] = []; l.reserveCapacity(n); for _ in 0..<n where !isBad { l.append(f(&self)) }; return l }
}
