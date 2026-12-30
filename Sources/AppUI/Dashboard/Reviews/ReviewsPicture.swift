import Foundation
import HelperCore

/// A saved review as the page shows it. The words are the reviewer's own, and the answers are the person's.
struct ReviewsPicture: Equatable {
    struct Link: Equatable, Identifiable { var id: String, title: String; var meter: String?, provider: Provider? }
    /// One chat a finding rests on, on the time it was last at work.
    struct Dot: Equatable, Identifiable { var id: String, title: String, at: Date }
    struct Finding: Equatable, Identifiable { var id: String, claim: String, suggestion: String?, chats: [String], lines: [ChatLine] = [], dots: [Dot] = [], limits: [Link], macs: [Link], answer: String? }
    struct Review: Equatable, Identifiable { var id: String, title: String, under: String, when: String, by: Provider?, period: String, summary: String?, findings: [Finding], open: Int, at: Date = .distantPast, from: Date, to: Date }
    var isReading = true, problem: String?, reviews: [Review] = [], chosen: String?
    var shown: Review? { reviews.first { $0.id == chosen } ?? reviews.first }

    init() {}
    init(_ all: [SavedReview]?, problem: String?, chosen: String?, fleet: FleetSnapshot?, now: Date) {
        isReading = all == nil; self.problem = problem; self.chosen = chosen
        reviews = (all ?? []).map { Self.review($0, fleet: fleet, now: now) }
    }
    /// "claude-opus-5-5" in a sentence is called what it is called everywhere else in the app.
    static func plain(_ s: String) -> String { s.replacing(#/claude-[a-z]+-\d+(?:-\d+)*/#) { ChatLine.short(String($0.output)) } }
    static func review(_ r: SavedReview, fleet: FleetSnapshot?, now: Date) -> Review {
        func day(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: Figures.locale).day().month(.abbreviated)) }
        let by = r.by == "owner" ? "you" : DashFacts.tool(r.by), f = r.findings.map { finding($0, fleet: fleet) }
        return Review(id: r.id, title: plain(Text.safe(r.title, max: 100)), under: ChatWords.reviewBy(by, PanelWords.when(r.at, now: now)), when: PanelWords.when(r.at, now: now), by: Provider(rawValue: r.by), period: PanelWords.join([ChatWords.period(day(r.from), day(r.to.addingTimeInterval(-1))), r.project.map { Text.safe($0, max: 60) }]), summary: r.summary.map { plain(Text.safe($0, max: 2000)) }, findings: f, open: f.count { $0.answer == nil }, at: r.at, from: r.from, to: r.to)
    }
    /// "run:MAC/ID", "limit:ACCOUNT/WINDOW/TIME" and "mac:ID". Anything else is left out: there is nowhere to go with it.
    static func finding(_ f: SavedReview.Finding, fleet: FleetSnapshot?) -> Finding {
        func rest(_ p: String) -> [String] { f.evidence.filter { $0.hasPrefix(p) }.map { String($0.dropFirst(p.count)) } }
        var limits: [Link] = []
        for id in rest("limit:") {
            // An account's own id has a "/" in it, so the ends are taken off.
            var p = id.split(separator: "/").map(String.init); if p.count > 2 { p.removeLast() }; let window = p.count > 1 ? p.removeLast() : nil, account = p.joined(separator: "/")
            if !limits.contains(where: { $0.id == account }), let a = fleet?.accounts.first(where: { $0.id == account }) { limits.append(.init(id: account, title: Text.safe(a.displayName, max: 40), meter: window, provider: a.provider)) }
        }
        let macs = rest("mac:").compactMap { id in fleet?.macs.first { $0.id == id }.map { Link(id: id, title: Text.safe($0.title, max: 30)) } }
        return Finding(id: f.id, claim: plain(Text.safe(f.claim, max: 600)), suggestion: f.suggestion.map { plain(Text.safe($0, max: 600)) }, chats: rest("run:"), limits: limits, macs: macs, answer: f.answer)
    }
}
/// Reviews that agents saved on this Mac. Read when the page is opened, and again every minute while it can be seen.
@MainActor @Observable final class ReviewsStore {
    private(set) var picture = ReviewsPicture()
    private(set) var deleted: ReviewsPicture.Review?
    @ObservationIgnored private weak var owner: DashStore?
    /// The window's store. A view can be drawn once more after its window has gone: then this is an empty one that asks nobody anything.
    var dash: DashStore { owner ?? .gone }
    @ObservationIgnored private var all: [SavedReview]?
    @ObservationIgnored private var problem: String?
    init(_ d: DashStore) { owner = d }

    func read() async {
        guard !dash.model.isPreview else { return }
        do {
            let r = try await dash.model.ask("reviews", [:]); guard let d = r.data else { throw Failure(.failed, DashWords.noReadingsSent) }
            all = try await AppModel.offMain { try Wire.decode([SavedReview].self, from: d) }; problem = nil
        } catch { if !Task.isCancelled { problem = AppModel.words(error) } }
        draw(); await loadFacts()
        await dash.chats.reads.count(ChatStore.week, now: dash.clock())      // the projects a review can be about
    }
    /// The chats the shown review rests on, each asked for once.
    @ObservationIgnored private var facts: [String: RunFact] = [:]
    @ObservationIgnored private var titles: [String: String] = [:]
    @ObservationIgnored private var asked: Set<String> = []
    private func loadFacts() async {
        let want = Set(Set((picture.shown?.findings ?? []).flatMap { $0.chats.prefix(Self.mostDots) }).subtracting(asked).sorted().prefix(200)); guard !want.isEmpty, !dash.model.isPreview else { return }
        asked.formUnion(want); guard let p = await dash.chats.reads.some(want.sorted()) else { asked.subtract(want); return }
        keep(facts: p.runs, titles: p.titles ?? [:]); draw()
        if await dash.chats.reads.nameAway(p.runs, own: titles) { draw() }
    }
    func keep(facts f: [RunFact], titles t: [String: String]) { for x in f { facts[x.id] = x }; titles.merge(t) { $1 } }
    /// How many of a finding's chats stand under it. The rest are one click away.
    static let most = 4, mostDots = 60
    func draw() {
        var p = ReviewsPicture(all, problem: problem, chosen: dash.place.finding, fleet: dash.model.fleet, now: dash.clock())
        if !facts.isEmpty, let i = p.reviews.firstIndex(where: { $0.id == p.shown?.id }) {
            let n = dash.chats.names, t = dash.clock()
            for j in p.reviews[i].findings.indices {
                let l = p.reviews[i].findings[j].chats.prefix(Self.mostDots).compactMap { facts[$0] }.map { ChatLine($0, title: dash.chats.reads.title($0, titles), names: n, now: t) }
                p.reviews[i].findings[j].lines = Array(l.prefix(Self.most)); p.reviews[i].findings[j].dots = l.filter { $0.date != .distantPast }.map { .init(id: $0.id, title: $0.title, at: $0.date) }
            }
        }
        if !facts.isEmpty || !dash.model.isPreview, picture.shown?.id != p.shown?.id { let d = dash; Task { await loadFacts(); withExtendedLifetime(d) {} } }
        if p != picture { picture = p }
    }
    func keep(_ r: [SavedReview]) { all = r; draw() }
    /// The same answer again takes it back.
    func answer(_ review: String, _ finding: String, _ value: String?) {
        dash.actions.run("answer/\(review)/\(finding)", "review-answer", ["id": .string(review), "finding": .string(finding), "answer": .string(value?.replacing("_", with: "-") ?? "none")]) { [weak self] in
            guard let self, let i = all?.firstIndex(where: { $0.id == review }), let j = all?[i].findings.firstIndex(where: { $0.id == finding }) else { return }
            all?[i].findings[j].answer = value; all?[i].findings[j].answeredAt = value == nil ? nil : Date(); draw()
        }
    }
    func delete(_ r: ReviewsPicture.Review) { dash.actions.run("review", "review-delete", ["id": .string(r.id)]) { [weak self] in guard let self else { return }; deleted = r; all?.removeAll { $0.id == r.id }; draw() } }
    func restore() { guard let r = deleted else { return }; dash.actions.run("review", "review-restore", ["id": .string(r.id)]) { [weak self] in guard let self else { return }; deleted = nil; dash.pick(finding: r.id); Task { await self.read() } } }
}
