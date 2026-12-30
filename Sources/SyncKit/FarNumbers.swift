import HelperCore

/// Figures another Mac sent. One far beyond anything real would end this helper in the middle of a sum, and again at each start, because a reading is kept.
/// So every figure is cut to one that can be added up here, before anybody reads it.
extension Answer {
    static let mostFar = 999_999_999_999_999.0
    var bounded: Answer {
        var a = self
        for i in a.facts.indices { a.facts[i].ageSeconds = a.facts[i].ageSeconds.map { min(max($0, 0), Int(Self.mostFar)) }; a.facts[i].values = a.facts[i].values.mapValues { Self.fits($0) ? $0 : Self.cut($0) } }
        if let d = a.data, !Self.fits(d) { a.data = Self.cut(d) }; return a
    }
    private static func fits(_ v: JSONValue) -> Bool {
        switch v { case .number(let n): abs(n) <= mostFar; case .array(let l): l.allSatisfy(fits); case .object(let o): o.values.allSatisfy(fits); default: true }
    }
    private static func cut(_ v: JSONValue) -> JSONValue {
        switch v { case .number(let n): .number(min(max(n, -mostFar), mostFar)); case .array(let l): .array(l.map(cut)); case .object(let o): .object(o.mapValues(cut)); default: v }
    }
}
