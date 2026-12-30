import Foundation
import HelperCore

/// The picture that everybody who watches one Mac reads from. Each thing in it has the number of its last change, so a reader gets what it has not got, however long it was away,
/// and what changed twice in between is sent once. The mark a reader brings back says how far it has read.
struct WatchBook {
    private(set) var now: WatchPart
    private let id: String
    private var last = 0, rows: [String: Int] = [:], bars: [String: [Double: Int]] = [:], burn: [Double: Int] = [:], events: [String: Int] = [:], gone: [(id: String, n: Int)] = [], forgot = 0
    private var counts = 0, needs = 0, unread = 0
    static let mostGone = 256
    init(at: Double) { id = String(UUID().uuidString.prefix(8)).lowercased(); now = WatchPart(mark: "", at: at) }

    /// The whole as it is now. What is the same as before is no news.
    mutating func put(_ next: WatchPart) {
        func new() -> Int { last += 1; return last }
        if next.counts != now.counts { counts = new() }
        if next.needs != now.needs { needs = new() }
        if next.unread != now.unread { unread = new() }
        for e in next.events ?? [] where events[e.id] == nil { events[e.id] = new() }
        let there = Set((next.events ?? []).map(\.id)); events = events.filter { there.contains($0.key) }
        mark(&burn, now.burn?.bars ?? [], next.burn?.bars ?? [], next.at, new)
        let old = Dictionary(now.agents.map { ($0.id, $0) }) { a, _ in a }, ids = Set(next.agents.map(\.id))
        for a in now.agents where !ids.contains(a.id) { rows[a.id] = nil; bars[a.id] = nil; gone.append((a.id, new())) }
        if gone.count > Self.mostGone { forgot = gone[gone.count - Self.mostGone - 1].n; gone.removeFirst(gone.count - Self.mostGone) }
        for a in next.agents where old[a.id] != a { let n = new(); rows[a.id] = n; mark(&bars[a.id, default: [:]], old[a.id]?.bars ?? [], a.bars ?? [], next.at) { n } }
        now = next; now.agents.sort { ($0.began ?? .infinity, $0.id) < ($1.began ?? .infinity, $1.id) }
    }
    private func mark(_ m: inout [Double: Int], _ old: [WatchBar], _ next: [WatchBar], _ at: Double, _ new: () -> Int) {
        guard old != next else { return }
        let was = Dictionary(old.map { ($0.at, $0) }) { a, _ in a }, there = Set(next.map(\.at)), edge = at - WatchPart.seconds - WatchPart.step
        for b in next where was[b.at] != b { m[b.at] = new() }
        // One that is corrected away keeps a number, and is said once more as nothing. One that only got too old is let go by whoever has it.
        for b in old where b.at >= edge && !there.contains(b.at) { m[b.at] = new() }
        m = m.filter { there.contains($0.key) || $0.key >= edge }
    }
    /// The bars that changed after `n`, and as nothing those that are there no more.
    private func changed(_ bars: [WatchBar], _ m: [Double: Int], after n: Int) -> [WatchBar] {
        let there = Set(bars.map(\.at)); return bars.filter { m[$0.at] ?? 0 > n } + m.filter { $0.value > n && !there.contains($0.key) }.map { WatchBar(at: $0.key, tokens: 0, output: 0) }.sorted { $0.at < $1.at }
    }
    /// Where a reader is. nil: it has nothing of this book, or something it still has went too long ago. `rows` is how far it came with the agents, `rest` with everything else.
    /// `sure`: up to there it has every agent as it was. While it is between two pages this is where it began, because an agent that changed since may not have reached it at all.
    private func place(_ mark: String?) -> (rows: Int, rest: Int, sure: Int)? {
        guard let p = mark?.split(separator: "."), p.count == 3 || p.count == 4, p[0] == id, let a = Int(p[1]), let b = Int(p[2]), b >= forgot, a <= last, b <= last, let c = p.count == 4 ? Int(p[3]) : a, c >= 0, c <= a else { return nil }; return (a, b, c)
    }
    func hasNews(_ mark: String?) -> Bool { guard let p = place(mark) else { return true }; return p.rest < last || rows.values.contains { $0 > p.rows } }
    /// What comes after `mark`, in about `room` bytes, and when it was last looked at. Rows that do not fit are said in `more`, and come with the next question.
    func part(after mark: String?, room: Int, titles: Bool) -> WatchPart {
        let p = place(mark), a = p?.rows ?? 0, b = p?.rest ?? 0, sure = p?.sure ?? 0
        var out = WatchPart(mark: "", at: now.at), left = room - 200
        if p == nil { out.whole = true } else { let g = gone.filter { $0.n > b }.map(\.id).filter { rows[$0] == nil }; if !g.isEmpty { out.gone = g; left -= g.count * 14 } }
        if p == nil || counts > b { out.counts = now.counts }
        if p == nil || needs > b { out.needs = now.needs; left -= (now.needs ?? []).reduce(0) { $0 + 100 + $1.text.utf8.count * 2 } }
        out.unread = now.unread
        if let w = now.burn { let x = p == nil ? w.bars : changed(w.bars, burn, after: b); if p == nil || !x.isEmpty { out.burn = WatchBurn(at: w.at, bars: x) }; left -= x.count * Self.barBytes }
        let e = p == nil ? now.events ?? [] : (now.events ?? []).filter { events[$0.id] ?? 0 > b }; if !e.isEmpty || p == nil && now.events != nil { out.events = e; left -= e.count * 170 }
        let new = now.agents.filter { rows[$0.id] ?? 0 > a }.sorted { rows[$0.id]! < rows[$1.id]! }; var upTo = last
        for (i, row) in new.enumerated() {
            var row = row; if p != nil { let new = changed(row.bars ?? [], bars[row.id] ?? [:], after: sure); row.bars = new.isEmpty ? nil : new }; if !titles { row.title = nil }
            let size = Self.bytes(row)
            // One always goes, or a reader would ask for ever.
            if i > 0, size > left { out.more = new.count - i; upTo = rows[new[i - 1].id]!; break }
            left -= size; out.agents.append(row)
        }
        out.mark = "\(id).\(upTo).\(last)" + (out.more == nil ? "" : ".\(sure)"); return out
    }
    private static let barBytes = 72
    /// Never less than it takes.
    static func bytes(_ a: WatchAgent) -> Int {
        [a.id, a.run, a.parent, a.parentRun, a.tool, a.product, a.app, a.project, a.title, a.model, a.account, a.program].reduce(520) { $0 + ($1?.utf8.count ?? 0) } + (a.title.map { $0.utf8.count } ?? 0) + (a.bars?.count ?? 0) * barBytes
    }
}
