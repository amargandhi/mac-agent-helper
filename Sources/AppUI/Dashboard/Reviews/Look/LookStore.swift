import AppKit
import Observation
import HelperCore

/// The questions of Look back, in the order of the page. `before` asks for itself.
enum LookTopic: String, CaseIterable, Identifiable { case done, tokens, model, again, circles, before
    var id: String { rawValue }
    /// Done, tokens and circles are answered by one walk through the chats. Only the order of the projects, of which twelve are sent, is another one for tokens.
    var question: LookQuestion? { self == .circles ? .done : asked }
    /// The same question as agents have it.
    var asked: LookQuestion? { LookQuestion(rawValue: rawValue) }
}
/// What Look back shows. It lives in `DashPlace`, so Back brings the question, the period, the project and the two models back.
struct LookPlace: Hashable {
    var topic = LookTopic.done, days = 7, project: String?, old: String?, new: String?
    static let periods = [7, 30, 90]
    /// The same time in History.
    var span: ChatSpan { days > 30 ? .quarter : days > 7 ? .month : .week }
}

/// The answers of `look`. Read while the window is seen, kept in memory only, and the last one stays while the next is on its way.
@MainActor @Observable final class LookStore {
    struct Key: Hashable { var question: LookQuestion, days: Int, project: String?, old: String?, new: String? }
    private(set) var answer: LookAnswer?
    /// Tokens by model over 90 days, for the question about a new model.
    private(set) var usage: UsageReport?
    private(set) var isReading = false
    /// What is shown answers the question before this one.
    private(set) var isOld = false
    private(set) var problem: String?
    /// The helper on this Mac is older than the question.
    private(set) var isOlder = false
    private(set) var lines: [String: LookLine] = [:]

    @ObservationIgnored private weak var owner: DashStore?
    var dash: DashStore { owner ?? .gone }
    @ObservationIgnored private var kept: [Key: (answer: LookAnswer, at: Date, turn: Int)] = [:]
    /// Goes up with each answer, so the page is drawn again only for another one.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var shown: Int?
    @ObservationIgnored private var order: [Key] = []
    @ObservationIgnored private var asking: Key?
    @ObservationIgnored private var failed: (key: Key, words: String, isOlder: Bool)?
    @ObservationIgnored private var facts: [String: RunFact] = [:]
    @ObservationIgnored private var titles: [String: String] = [:]
    @ObservationIgnored private var asked: Set<String> = []
    init(_ d: DashStore) { owner = d }

    var place: LookPlace { dash.place.look }
    static func key(_ p: LookPlace) -> Key? { p.topic.question.map { q in q == .model ? .init(question: q, days: 90, project: p.project, old: p.old, new: p.new) : .init(question: q, days: p.days, project: p.project, old: nil, new: nil) } }
    /// The other order of the same walk. It has every figure of it, so it is shown at once.
    static func sister(_ k: Key) -> Key { var k = k; if k.question == .done { k.question = .tokens } else if k.question == .tokens { k.question = .done }; return k }
    static func arguments(_ k: Key, zone: String) -> [String: JSONValue] {
        var a: [String: JSONValue] = ["question": .string(k.question.rawValue), "range": .string("\(k.days)d"), "zone": .string(zone), "timeout_s": 44]
        if let p = k.project { a["project"] = .string(p) }; if let o = k.old { a["old"] = .string(o) }; if let n = k.new { a["new"] = .string(n) }; return a
    }
    static func usageQuery(_ p: LookPlace) -> UsageQuery { var q = UsageQuery(.days90, by: .model, project: p.project, zone: TimeZone.current.identifier); q.lines = true; return q }

    // MARK: Reading

    /// Called while the page is on screen, by the one loop of the window. An answer of the last minutes is not asked for again.
    func read() async {
        guard !dash.model.isPreview, dash.isSeen, let k = Self.key(place) else { return }
        if kept[k].map({ dash.clock().timeIntervalSince($0.at) > ($0.answer.isSettled ? 300 : 20) }) ?? true {
            asking = k; draw()
            do {
                let r = try await dash.model.ask("look", Self.arguments(k, zone: TimeZone.current.identifier), timeout: 45); guard let d = r.data else { throw Failure(.failed, DashWords.noReadingsSent) }
                let a = try await AppModel.offMain { try Wire.decode(LookAnswer.self, from: d) }; keep(a, for: k)
            } catch { if !Task.isCancelled { failed = (k, AppModel.words(error), Self.isOlder(error)) } }
            if asking == k { asking = nil }
            draw(); guard !Task.isCancelled else { return }
        }
        if k.question == .model { await dash.reads.loadUsage(Self.usageQuery(place)); guard !Task.isCancelled else { return }; draw() }
        await dash.chats.readNames()      // the projects for the toolbar, and their colours
    }
    /// A helper that has no such command says so, and nothing is wrong with the chats.
    static func isOlder(_ e: Error) -> Bool { (e as? Failure).map { $0.code == .usage && $0.message.contains("no command called") } ?? false }
    /// Asked for again at the next reading, and still shown until then.
    func stale() { for k in kept.keys { kept[k]!.at = .distantPast } }
    /// The person sorted or cleared chats. The lines are told at once, and the answer is asked for again.
    func changed(of ids: Set<String> = []) {
        stale(); asked.subtract(ids.isEmpty ? Array(facts.keys) : Array(ids))
        name()
    }
    func keep(_ a: LookAnswer, for k: Key) { turn += 1; kept[k] = (a, dash.clock(), turn); if failed?.key == k { failed = nil }; order.removeAll { $0 == k }; order.append(k); if order.count > 12 { kept[order.removeFirst()] = nil } }
    /// For pictures.
    func keep(_ a: LookAnswer, isAsking: Bool = false) { if let k = Self.key(place) { keep(a, for: k) }; draw() }
    func showPreview(reading: Bool = false, problem: String? = nil, isOlder: Bool = false) { if let k = Self.key(place) { if reading { asking = k }; if let problem { failed = (k, problem, isOlder) } }; draw() }

    func draw() {
        let k = Self.key(place), own = k.flatMap { kept[$0] ?? kept[Self.sister($0)] }
        // The last answer to the same question stays, until the one for this period or project is here.
        let last = own == nil && k != nil ? order.last { $0.question == k!.question || $0.question == Self.sister(k!).question }.flatMap { kept[$0] } : nil
        let next = own ?? last
        if next?.turn != shown { shown = next?.turn; answer = next?.answer; dash.model.tones.hear((answer?.projects ?? []).map(\.id)) }
        put(\.isOld, own == nil && last != nil); put(\.isReading, k != nil && asking == k)
        let f = failed.flatMap { $0.key == k ? $0 : nil }; put(\.problem, f?.words); put(\.isOlder, f?.isOlder ?? false)
        if place.topic == .model { let u = dash.reads.usage(Self.usageQuery(place)); if u != nil || !isOld, u?.from != usage?.from || u?.to != usage?.to || u?.total.tokens != usage?.total.tokens { usage = u } }
    }
    private func put<T: Equatable>(_ k: ReferenceWritableKeyPath<LookStore, T>, _ v: T) { if self[keyPath: k] != v { self[keyPath: k] = v } }
    /// The window was closed. What the person typed is not kept.
    func forget() { kept = [:]; order = []; failed = nil; asking = nil; answer = nil; shown = nil; usage = nil; facts = [:]; titles = [:]; asked = []; lines = [:] }

    // MARK: The chats behind an answer

    /// What these chats are called and what came of them. Each is asked for once, and their names on other Macs come after them.
    func want(_ ids: [String]) async {
        let want = ids.filter { facts[$0] == nil && !asked.contains($0) }; guard !want.isEmpty, !dash.model.isPreview, dash.isSeen else { return }
        asked.formUnion(want); guard let p = await dash.chats.reads.some(Array(want.prefix(200))) else { asked.subtract(want); return }
        keep(facts: p.runs, titles: p.titles ?? [:])
        if await dash.chats.reads.nameAway(p.runs, own: titles) { name() }
    }
    /// Asked for, and no longer there.
    func isMissing(_ id: String) -> Bool { lines[id] == nil && (asked.contains(id) || dash.model.isPreview) }
    func keep(facts f: [RunFact], titles t: [String: String]) { for x in f { facts[x.id] = x }; titles.merge(t) { $1 }; name() }
    private func name() {
        let n = dash.chats.names, t = dash.clock()
        put(\.lines, facts.mapValues { LookLine(chat: ChatLine($0, title: dash.chats.reads.title($0, titles), names: n, now: t), outcome: .of($0)) })
    }

    // MARK: Choosing

    func pick(_ t: LookTopic) { dash.pick { $0.topic = t } }
    func pick(days: Int) { dash.pick { $0.days = days } }
    /// Two models belong to the projects they worked in, so another project starts with the ones that fit it.
    func pick(project: String?) { dash.pick { $0.project = project; $0.old = nil; $0.new = nil } }
    func pick(old: String?, new: String?) { dash.pick { $0.old = old; $0.new = new } }
    /// Puts the request for an agent on the clipboard. The person pastes it where they choose; nothing is sent from here.
    func copyRequest() { guard let r = request else { return }; NSPasteboard.general.clearContents(); NSPasteboard.general.setString(r, forType: .string) }
    /// It is about the question that is asked now, and the answer that is shown to it. nil: there is none yet.
    var request: String? {
        guard var a = answer, !isOld, let q = place.topic.asked else { return nil }
        a.question = q; return LookPack.text(a, old: place.old, new: place.new, now: dash.clock())
    }
}

/// One chat behind an answer: the line History has for it, and what came of it by the rule of this page.
struct LookLine: Equatable, Identifiable { var chat: ChatLine, outcome: LookOutcome; var id: String { chat.id } }
extension LookOutcome {
    /// Use the same agent report and stop reason as the helper.
    static func of(_ f: RunFact) -> LookOutcome {
        if f.claim == "done" { return .done }
        if f.claim == "failed" || f.stop == .error { return .failed }
        if f.stop == .limit { return .limit }
        if f.claim == "needs-owner" { return .waiting }
        return f.stop == .finished ? .ended : .open
    }
}
