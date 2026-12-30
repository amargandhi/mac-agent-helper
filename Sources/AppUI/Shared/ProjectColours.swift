import SwiftUI
import HelperCore

/// A project's colour is the one somebody chose, or one made from its name, so it is the same in every list and on every Mac.
extension ProjectInk {
    /// What a person can choose here, in the order of the menu. The words are the helper's own.
    static let choices = ["green", "teal", "blue", "indigo", "purple", "pink", "brown", "yellow"]
    /// The ones given without asking: the five every chart has, which are far apart from each other, and the other two only when all five are taken. Indigo is too near to blue.
    private static let ring = ["green", "pink", "yellow", "blue", "purple", "teal", "brown"], first = 5
    private static let named: [String: Color] = [
        // The five of every chart first; the others are for a person's own choice and for long lists.
        "green": colour(0), "mint": colour(0), "pink": colour(1), "yellow": colour(2), "blue": colour(3), "purple": colour(4),
        "teal": Look.dynamic(0x187B8B, 0x97EFF3), "cyan": Look.dynamic(0x187B8B, 0x97EFF3), "brown": Look.dynamic(0x705113, 0xA4784A), "indigo": Look.dynamic(0x4C4AA6, 0xA9A5EE),
        "red": Look.dynamic(0x9E3F3F, 0xDD8B86), "orange": Look.dynamic(0x9C5A22, 0xDFA06B), "grey": others, "gray": others]
    @MainActor private static var made: [String: Color] = [:]
    @MainActor static func chosen(_ word: String) -> Color? {
        if let c = named[word.lowercased()] { return c }
        guard word.hasPrefix("#"), word.count == 7, let n = UInt32(word.dropFirst(), radix: 16) else { return nil }
        if let c = made[word] { return c }
        let a = Lab(n).readable(dark: false).ns, b = Lab(n).readable(dark: true).ns
        let c = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? b : a }); made[word] = c; return c
    }
    /// The ring once. After that a project has the quiet grey dot until somebody picks a colour for it: paler ones could be told neither from each other nor from the ground.
    static func place(_ n: Int) -> Color { n < ring.count ? named[ring[n]]! : others }
    /// A place in the ring for each name without a chosen colour: the one it had, else the next that is free, by name and never by size, so a busy day and a new project change no colour. Only a colour somebody chose takes its place from another. Where there are more names than places, the first of the list have them.
    static func places(_ all: [(name: String, colour: String?)], had: [String: Int] = [:]) -> [String: Int] {
        var out: [String: Int] = [:], taken = Set(all.compactMap { p in p.colour.flatMap { w in let w = w.lowercased(); return ring.firstIndex(of: w == "mint" ? "green" : w == "cyan" ? "teal" : w) } })
        let listed = all.filter { $0.colour == nil }.map(\.name), free = listed.sorted()
        for n in free { if let i = had[n], i < ring.count, taken.insert(i).inserted { out[n] = i } }
        let new = Set(listed.filter { out[$0] == nil && had[$0] ?? 0 < ring.count }.prefix(ring.count - taken.count)); var next = ring.count
        for n in free where out[n] == nil {
            guard new.contains(n) else { out[n] = next; next += 1; continue }
            // The first five while one of them is free, then the other two.
            let some = (0..<first).allSatisfy(taken.contains) ? first..<ring.count : 0..<first, k = Int(n.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 } % UInt32(some.count))
            let i = some.indices.map { some.lowerBound + (k + $0 - some.lowerBound) % some.count }.first { !taken.contains($0) } ?? some.lowerBound; taken.insert(i); out[n] = i
        }
        return out
    }
    /// One colour for each name.
    @MainActor static func colours(_ all: [(name: String, colour: String?)], had: [String: Int] = [:]) -> [String: Color] {
        let p = places(all.map { ($0.name, $0.colour.flatMap { chosen($0) == nil ? nil : $0 }) }, had: had)
        return Dictionary(all.compactMap { x in (x.colour.flatMap(chosen) ?? p[x.name].map(place)).map { (x.name, $0) } }) { a, _ in a }
    }
}
/// The one map of project colours, for History, Tokens, the panel and every other place that shows a project. A name has the same colour in all of them, and the one somebody chose counts everywhere at once.
@MainActor @Observable final class ProjectTones {
    private(set) var all: [String: Color] = [:]
    /// Moves on with every change, for the pictures that hold colours.
    private(set) var turn = 0
    /// Every project that was heard of, with the colour chosen for it.
    @ObservationIgnored private var known: [String: String?] = [:]
    /// In the order they were first heard of. Lists begin with what is used the most, so those have the colours where there are not enough.
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var had: [String: Int] = [:]
    @ObservationIgnored private var askedAt: Date?
    @ObservationIgnored private var isAsking = false
    subscript(name: String) -> Color { all[name] ?? ProjectInk.others }
    /// The list with what was chosen. What it does not name keeps what is known of it.
    func learn(_ list: [(name: String, colour: String?)]) { var k = known; for p in list where !p.name.isEmpty { if k[p.name] == nil { order.append(p.name) }; k[p.name] = .some(p.colour) }; put(k) }
    /// Names from a report, which knows nothing of what was chosen.
    func hear(_ names: some Sequence<String>) { var k = known; for n in names where !n.isEmpty && k[n] == nil { order.append(n); k[n] = .some(nil) }; put(k) }
    /// Another name is still the same project.
    func rename(_ a: String, to b: String) { guard a != b, !b.isEmpty, let w = known[a] else { return }; var k = known; k[a] = nil; k[b] = .some(w); had[b] = had[a]; had[a] = nil; order.removeAll { $0 == b }; if let i = order.firstIndex(of: a) { order[i] = b }; put(k) }
    /// The rows of a report have an id of their own. The colour goes by the name, as it is in History.
    func colours(of rows: [UsageRow]) -> [String: Color] {
        let named = rows.filter { !$0.id.isEmpty }.map { ($0.id, Text.safe($0.title, max: 60)) }; hear(named.map(\.1)); return Dictionary(named.compactMap { id, n in all[n].map { (id, $0) } }) { a, _ in a }
    }
    private func put(_ k: [String: String?]) {
        guard k != known else { return }; known = k
        let list = order.compactMap { n in k[n].map { (name: n, colour: $0.flatMap { ProjectInk.chosen($0) == nil ? nil : $0 }) } }, places = ProjectInk.places(list, had: had); had.merge(places) { $1 }
        let next = ProjectInk.colours(list, had: had); if next != all { all = next; turn += 1 }
    }
    /// The projects of the last 90 days with their chosen colours, for the pages that show no list of them. Asked for again after ten minutes. History brings its own.
    func read(_ m: AppModel) async {
        guard !isAsking, !m.isPreview, m.connection == .live, askedAt.map({ Date().timeIntervalSince($0) > 600 }) ?? true else { return }
        isAsking = true; defer { isAsking = false }; var q = ChatQuery(); q.span = .quarter; let r = q.range(Date())
        guard let d = try? await m.ask("projects", ["what": "list", "from": Wire.value(r.lowerBound), "to": Wire.value(r.upperBound), "zone": .string(TimeZone.current.identifier)]).data, let l = try? await AppModel.offMain({ try Wire.decode(ProjectList.self, from: d) }) else { return }
        askedAt = Date(); learn(l)
    }
    func learn(_ l: ProjectList) {
        // The most used first, whether somebody made it or it is only a folder.
        let all = (l.projects + l.folders).enumerated().sorted { ($1.element.figures.tokens.total, $0.offset) < ($0.element.figures.tokens.total, $1.offset) }.map(\.element)
        learn(all.map { (Text.safe($0.name, max: 60), $0.colour) })
    }
}
