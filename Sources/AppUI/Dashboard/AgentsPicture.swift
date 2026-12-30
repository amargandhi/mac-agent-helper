import Foundation
import HelperCore

/// What stopped agents, in their own words.
struct AgentsPicture: Equatable {
    struct Stop: Equatable, Identifiable { var id: String, text: String, who: String, fix: String?, after: After?, count: Int, runs: Int, tools: [Provider] = []
        /// The chats it came up in, for whoever wants to read them, and when it came up.
        var chats: [String] = [], at: [Date] = [], first: Date, last: Date
        /// What is wrong, in a few plain words. nil: not known for certain, or two causes would have the same name. Then the agent's own words stand there.
        var name: String?
        var title: String { name ?? text } }
    /// What is known since the last fix was noted. Several runs stopped by one thing is not proof that a fix failed.
    enum After: Equatable { case again, notChecked }
    var phase = OverviewPicture.Phase.reading, days = RunDays.week
    var macs: [PanelPicture.Mac] = [], mac = "", isReading = true, problem: String?
    var stops: [Stop] = []
    /// How many chats an error ended in the same days, on the same Mac.
    var why: ReviewWhy?

    init() {}
    /// Quotes inside of quotes are single ones.
    static func said(_ s: String) -> String {
        var isOpen = false; return PanelWords.quote(String(s.map { c in switch c { case "“": "‘"; case "”": "’"; case "\"": { isOpen.toggle(); return isOpen ? "‘" : "’" }(); default: c } }))
    }
    @MainActor init(_ f: DashFacts?, days: RunDays, mac: String?, reads: DashReads, now: Date) {
        guard let f else { return }
        let p = f.panel; phase = .ready; self.days = days; self.mac = mac ?? p.fleet.me; macs = p.fleet.macs.map(p.mac)
        let t = reads.stops(on: mac, days); problem = t?.problem; isReading = t == nil
        // The words are an agent's own, so they are quoted and never followed.
        // What happens most is what is worth mending first.
        stops = (t?.value ?? []).sorted { ($0.count, $0.runs, $0.lastAt) > ($1.count, $1.runs, $1.lastAt) }.map { b in .init(id: b.id, text: Self.said(Text.safe(b.text, max: 400)), who: PanelWords.join([PanelWords.list(b.by.prefix(3).map(DashFacts.tool)), b.command.map { DashWords.whileRunning(PanelWords.quote(Text.safe($0, max: 40))) }, b.projects.first.map { Text.safe($0, max: 40) }, DashWords.lastReported(PanelWords.when(b.lastAt, now: now))]),
                                                      fix: b.fix.map { Text.safe($0, max: 400) }, after: b.fix == nil ? nil : b.fixAt.map { b.lastAt > $0 ? .again : .notChecked },
                                                      count: b.count, runs: b.runs, tools: b.by.compactMap(Provider.init(rawValue:)), chats: (b.chats ?? []).map { "\(b.mac)/\($0)" }, at: (b.at ?? []).sorted(), first: b.firstAt, last: b.lastAt, name: StopKind.of(b.text)?.name) }
        let shared = Dictionary(grouping: stops.compactMap(\.name)) { $0 }.filter { $1.count > 1 }; for i in stops.indices { if let n = stops[i].name, shared[n] != nil { stops[i].name = nil } }
    }
}

/// Everything known about the agent that is picked.
struct RunDetail: Equatable {
    struct Fact: Equatable, Identifiable { var id: String, value: String }
    var id: String, title: String, brands: ChatBrands?, under: String
    var outcome: String, symbol: String?, isStopped: Bool, about: String?, facts: [Fact], agent: DashAgent?

    init(_ a: DashAgent) {
        id = a.id; title = a.name; brands = a.brands; under = PanelWords.join([a.route, a.mac]); outcome = a.doing; symbol = a.state == .waiting ? Symbols.question : nil; isStopped = a.state == .waiting; agent = a
        facts = a.facts
        about = a.state == .quiet ? DashWords.quietLong : a.state == .idle ? DashWords.idleLong : nil
    }
}
