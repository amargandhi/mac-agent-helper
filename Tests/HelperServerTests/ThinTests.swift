import Foundation
import Testing
import HelperCore
@testable import HelperServer

@Suite struct ThinTests {
    /// The plain way to say it: in each slot the highest value, or the sum, and the last gap.
    static func plain(_ p: [SeriesPoint], _ limit: Int, _ sum: Bool) -> [SeriesPoint] {
        guard p.count > limit, let a = p.first?.at, let b = p.last?.at, b > a else { return p }
        let step = b.timeIntervalSince(a) / Double(limit / 2), slots = Dictionary(grouping: p) { Int($0.at.timeIntervalSince(a) / step) }
        return slots.keys.sorted().flatMap { k -> [SeriesPoint] in
            let real = slots[k]!.filter { $0.value != nil }, top = real.max { $0.value! < $1.value! }.flatMap { m in real.first { $0.value == m.value } }, all = real.compactMap(\.value).reduce(0, +)
            let best = sum ? real.first.map { SeriesPoint(at: $0.at, value: all) } : top
            return [best, slots[k]!.last { $0.value == nil }].compactMap { $0 }.sorted { $0.at < $1.at }
        }
    }
    @Test func spikesSumsAndGapsSurvive() {
        var g = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            var at = 1_800_000_000.0
            let p = (0..<Int.random(in: 0...80, using: &g)).map { _ -> SeriesPoint in at += Double.random(in: 0.1...90, using: &g); return SeriesPoint(at: Date(timeIntervalSince1970: at), value: Int.random(in: 0..<4, using: &g) == 0 ? nil : Double(Int.random(in: -3...3, using: &g))) }
            for sum in [false, true] { #expect(Router.thin(p, to: 10, sum: sum) == Self.plain(p, 10, sum)) }
        }
        let long = (0..<20_000).map { SeriesPoint(at: Date(timeIntervalSince1970: Double($0) * 60), value: $0 == 12_345 ? 99 : $0 == 700 ? nil : 1) }, t = Router.thin(long)
        #expect(t.count <= 610 && t.contains { $0.value == 99 } && t.contains { $0.value == nil } && zip(t, t.dropFirst()).allSatisfy { $0.at < $1.at })
    }
}
