import AppKit
import SwiftUI
import HelperCore

/// The set-up films from made-up facts, for the drawing mode (`AGENTHELPER_FILM=SHEETS.json … --render DIR`) and the timing run (`--measure film`). Never used by the running app.
@MainActor public enum FilmPreview {
    /// One sheet of pictures, side by side. Either one piece as it was recorded, or a story: facts that change at given times.
    struct Sheet: Decodable {
        struct Step: Decodable { var at: Double, scene: String, macs: String?, place: String?, level: Int?, finished: Bool?, keeps: Bool?, missing: String?, back: Bool?, installing: Bool? }
        var name: String, piece: String?, steps: [Step]?, shots: [Double], columns: Int?, width: Double?, box: [Double]?, dark: Bool?, still: Bool?, window: [Double]?
    }
    /// `macs`: "macBook+ mini+ iMac-", this one first; + it answers.
    static func facts(_ s: Sheet.Step) -> SetupFilmFacts {
        var f = SetupFilmFacts(.init(rawValue: s.scene) ?? .hello); if let m = s.macs { f.macs = m.split(separator: " ").enumerated().map { i, w in .init(id: w.contains("=") ? String(w.split(separator: "=")[1]) : "\(i)", shape: .init(rawValue: String(w.split(separator: "=")[0].dropLast())) ?? .macBook, answers: w.split(separator: "=")[0].hasSuffix("+")) } }
        if let p = s.place { f.place = .init(rawValue: p) ?? .together }; f.level = s.level ?? 1; f.isFinished = s.finished ?? false; f.keeps = s.keeps ?? true; f.isBack = s.back ?? false; f.isInstalling = s.installing ?? false
        if let m = s.missing.flatMap(SetupFilmFacts.Shape.init(rawValue:)) { f.missing = .mac(m) }; return f
    }
    /// The pictures of a story, stepped as a display would.
    static func story(_ steps: [Sheet.Step], shots: [Double], isStill: Bool = false, each: (Double, FilmActor) -> Void) {
        guard let first = steps.first else { return }; var a = FilmActor(facts(first), at: 0, isStill: isStill), t = 0.0, i = 1, k = 0; let want = shots.sorted()
        while k < want.count {
            while i < steps.count, steps[i].at <= t { a.show(facts(steps[i]), at: t, isStill: isStill); i += 1 }; a.advance(t)
            while k < want.count, want[k] <= t + 0.001 { each(want[k], a); k += 1 }; t = min(t + 1000 / 60, k < want.count ? max(want[k], t + 0.01) : t + 1)
        }
    }
    public static func write(_ file: URL, into folder: URL) async throws {
        await ProviderIcons.shared.prepare(); for b in ["claude", "openai", "gemini"].compactMap({ Brand[$0] }) { for d in [false, true] { _ = ProviderIcons.shared.look(b, dark: d, size: 64) } }; try await Task.sleep(for: .milliseconds(900))
        for s in try JSONDecoder().decode([Sheet].self, from: Data(contentsOf: file)) { if let png = sheet(s) { try png.write(to: folder.appending(path: s.name + ".png")) }; print(s.name, s.shots.count) }
    }
    static func sheet(_ s: Sheet) -> Data? {
        let box = s.box ?? [0, 48, 960, 380], w = s.width ?? 320, h = (w * box[3] / box[2]).rounded(), cols = s.columns ?? 6, rows = (s.shots.count + cols - 1) / cols, gap = 4.0, dark = s.dark ?? false
        let look = { var l = FilmLook(); l.isDark = dark; l.ground = FilmLook.ground(dark, NSAppearance(named: dark ? .darkAqua : .aqua)!); return l }()
        let W = Int(Double(cols) * (w + gap)), H = Int(Double(rows) * (h + gap)); guard let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.setFillColor(.white); c.fill(.init(x: 0, y: 0, width: W, height: H)); c.translateBy(x: 0, y: Double(H)); c.scaleBy(x: 1, y: -1); var i = 0
        func put(_ p: FilmPicture, _ place: CGAffineTransform? = nil) {
            c.saveGState(); c.translateBy(x: Double(i % cols) * (w + gap), y: Double(i / cols) * (h + gap)); c.clip(to: CGRect(x: 0, y: 0, width: w, height: h)); c.setFillColor(look.ground); c.fill(.init(x: 0, y: 0, width: w, height: h))
            if p["desk"] != nil { c.setFillColor(look.colour(0xd3d3d9)); c.fill(.init(x: 0, y: 0, width: w, height: h)) }
            let k = w / box[2]; c.concatenate(place ?? CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: -box[0] * k, ty: -box[1] * k)); p.draw(c, look); c.restoreGState(); i += 1
        }
        if let n = s.piece {
            let f = FilmPiece.named(n); for t in s.shots { var p = f.picture(at: t); p.things = p.things.compactMap { t in var t = t; if let m = t.mac { t.shape = m == 1 ? .mini : .macBook; if t.name.hasPrefix("copy"), t.name.hasSuffix(".flat") != (m == 1) { return nil } }; return t }; put(p) }
        } else if let steps = s.steps { story(steps, shots: s.shots, isStill: s.still ?? false) { t, a in
            if let q = s.window { let u = w / 960; put(a.picture(t), FilmPlace(a, t, width: w, window: CGRect(x: 0, y: -q[1], width: q[0], height: q[2])).film.concatenating({ if case .done = a.part { .identity } else { CGAffineTransform(translationX: 0, y: q[1] - 90 * u) } }())) } else { put(a.picture(t)) } } }
        return c.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }

    // MARK: What it costs
    @MainActor @Observable final class Stage { var facts: SetupFilmFacts; var rested: [String] = []; init(_ f: SetupFilmFacts) { facts = f } }
    private struct Shown: View { let stage: Stage; var body: some View { SetupFilm(stage.facts, says: "MAH", rested: { stage.rested.append($0.rawValue) }).frame(width: 640).scaleEffect(0.9, anchor: .top).offset(y: 44).zIndex(1).frame(width: 680, height: 600, alignment: .top) } }
    private static let stage = Stage(.init(.hello))
    public static var size: CGSize { .init(width: 680, height: 600) }
    public static var view: AnyView { AnyView(Shown(stage: stage)) }
    /// The whole way through, as (name, seconds it plays, what happens). The last one is at rest.
    public static var acts: [(name: String, seconds: Double, act: @MainActor () -> Void)] {
        func at(_ s: SetupFilmFacts.Scene, _ change: @escaping (inout SetupFilmFacts) -> Void = { _ in }) -> @MainActor () -> Void { { var f = stage.facts; f.scene = s; change(&f); stage.facts = f } }
        let three = [SetupFilmFacts.Mac(id: "a", shape: .macBook, answers: true), .init(id: "b", shape: .mini, answers: true), .init(id: "c", shape: .macBook, answers: true)]
        return [("Hello", 15, {}), ("Macs", 9, at(.macs) { $0.macs = three }), ("Copies", 6, at(.copies)), ("Each its own", 3.6, at(.copies) { $0.place = .each }), ("Agents", 4, at(.agents) { $0.place = .together }), ("Another level", 1.4, at(.agents) { $0.level = 2 }), ("Done", 9, at(.done) { $0.isFinished = true })]
    }
    public static var rested: [String] { stage.rested }
}
