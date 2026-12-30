import SwiftUI
import HelperCore

/// "Was this done before?": the words, the question to every Mac, and what came back. Nothing is asked before there are words, and nothing while nobody looks.
@MainActor @Observable final class LookSearch {
    enum Phase: Equatable { case empty, reading, ready, failed(String) }
    var words = ""
    private(set) var phase = Phase.empty
    private(set) var answer: PastAnswer?
    /// The words the answer on screen belongs to.
    private(set) var asked = ""
    /// How long the typing rests before it is asked, and how many signs there must be.
    static let pause = Duration.milliseconds(650), least = 3, limit = 8
    @ObservationIgnored private let ask: (String) async throws -> PastAnswer
    @ObservationIgnored private var running: Task<Void, Never>?
    init(ask: @escaping (String) async throws -> PastAnswer) { self.ask = ask }
    /// What is shown in a picture. It never asks anybody.
    init(shown a: PastAnswer?, words w: String) { ask = { _ in throw CancellationError() }; answer = a; words = w; asked = w; phase = a == nil ? .empty : .ready }

    static func tidy(_ s: String) -> String { HelperCore.Text.safe(s, max: 200) }
    /// `now`: Return was pressed. Otherwise it waits until the typing rests. The same words are not asked twice, unless Return asks for it.
    func look(now: Bool = false) {
        let q = Self.tidy(words); if q == asked, phase == .ready, !now { return }
        running?.cancel(); running = nil
        guard q.count >= Self.least else { if q.isEmpty { phase = .empty; answer = nil; asked = "" }; return }
        running = Task { [weak self, ask] in
            if !now { try? await Task.sleep(for: Self.pause) }
            guard !Task.isCancelled else { return }; self?.phase = .reading
            do { let a = try await ask(q); guard !Task.isCancelled else { return }; self?.answer = a; self?.asked = q; self?.phase = .ready }
            // Called off is not failed: what was there stays.
            catch is CancellationError { guard !Task.isCancelled, let self else { return }; phase = answer == nil ? .empty : .ready }
            catch { guard !Task.isCancelled else { return }; self?.answer = nil; self?.asked = q; self?.phase = .failed(AppModel.words(error)) }
        }
    }
    /// The page was left. An answer that is there stays for the way back.
    func rest() { running?.cancel(); running = nil; if phase == .reading { phase = answer == nil ? .empty : .ready } }
    /// For the tests: until what is running has come to its end.
    func done() async { await running?.value }

    // MARK: One for each window, so that the way back from a chat leads to the same answer. In memory only
    @ObservationIgnored private weak var owner: DashStore?
    private static var last: LookSearch?
    static func of(_ store: DashStore) -> LookSearch {
        if store.model.isPreview { return .init(shown: LookSamples.before, words: LookSamples.beforeWords) }
        if let l = last, l.owner === store { return l }
        let m = store.model, s = LookSearch { q in
            guard let d = try await m.ask("before", ["q": .string(q), "limit": .number(Double(limit))]).data else { throw Failure(.failed, DashWords.noReadingsSent) }
            return try await AppModel.offMain { try Wire.decode(PastAnswer.self, from: d) }
        }
        s.owner = store; last = s; return s
    }
}
/// The answer in words. What was not looked through is always beside it: a chat that is not found may be on a Mac that did not answer.
struct LookBeforeFacts: Equatable {
    struct Row: Equatable, Identifiable { var id: String, title: String, snippet: String, project: String?, provider: Provider?, when: String?, result: String?, matched: String?, mac: String?, isGone: Bool, hasCopy: Bool, copied: String? = nil
        var spoken: String { PanelWords.join([title, project, when, result, copied, isGone ? say(hasCopy ? "Look.before.goneCopy" : "Look.before.gone") : nil, snippet]) } }
    var rows: [Row], gaps: [String]
    var title: String { rows.isEmpty ? say(gaps.isEmpty ? "Look.before.none" : "Look.before.noneSoFar") : DashWords.chats(rows.count) }

    init(_ a: PastAnswer, fleet: FleetSnapshot?, now: Date) {
        let me = fleet?.me
        rows = a.chats.map { c in
            .init(id: c.id, title: HelperCore.Text.safe(c.title, max: 80), snippet: HelperCore.Text.safe(c.snippet, max: 200), project: c.project.flatMap { $0.isEmpty ? nil : HelperCore.Text.safe($0, max: 40) }, provider: Provider(rawValue: c.tool), when: (c.ended ?? c.at).map { PanelWords.when($0, now: now) },
                  result: Self.result(c), matched: c.asked > 1 && c.matched < c.asked ? say("Look.before.matched", c.matched, c.asked) : nil, mac: c.mac == me ? nil : HelperCore.Text.safe(c.macTitle ?? c.mac, max: 24), isGone: c.gone == true, hasCopy: c.saved != nil, copied: c.sharedAt.map { say("Look.before.copy", PanelWords.when($0, now: now)) })
        }
        gaps = Self.gaps(a, fleet, now: now)
    }
    static func gaps(_ a: PastAnswer, _ fleet: FleetSnapshot?, now: Date = Date()) -> [String] {
        let title = { (id: String) in HelperCore.Text.safe(a.chats.first { $0.mac == id }?.macTitle ?? fleet?.macs.first { $0.id == id }?.title ?? id, max: 24) }
        let copies = a.copies ?? [], missed = a.notSearched.filter { m in !copies.contains { $0.id == m.id } }
        return (missed.isEmpty ? [] : [say("Look.before.notSearched", PanelWords.list(missed.map { HelperCore.Text.safe($0.title, max: 24) }))])
            + (copies.isEmpty ? [] : [say("Look.before.copies", PanelWords.list(copies.map { "\(HelperCore.Text.safe($0.title, max: 24)) (\(PanelWords.when($0.at, now: now)))" }))]) + copies.filter { !$0.isComplete }.map { ChatWords.macPartly(HelperCore.Text.safe($0.title, max: 24)) } + (a.stillReading ?? []).map { ChatWords.macPartly(title($0)) }
    }
    /// Prefer the agent’s report, then how it ended. Leave unknown outcomes blank.
    static func result(_ c: PastChat) -> String? {
        { switch c.claim { case "done": ChatWords.reportedDone; case "failed": ChatWords.reportedFailed; case "needs-owner": ChatWords.askedForYou; default: nil } }() ?? c.stop.flatMap { $0 == .unknown ? nil : ChatWords.stop($0) }
    }
}

/// One field, and the closest past chats of every Mac under it.
struct LookBeforeView: View {
    let store: DashStore
    @State private var search: LookSearch
    @FocusState private var isTyping: Bool
    init(store: DashStore) { self.store = store; _search = State(initialValue: LookSearch.of(store)) }
    init(store: DashStore, search: LookSearch) { self.store = store; _search = State(initialValue: search) }

    var body: some View {
        let s = search
        VStack(alignment: .leading, spacing: 22) {
            field
            switch s.phase {
            case .empty: Text(say("Look.before.hint")).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 560, alignment: .leading).padding(.horizontal, 4)
            case .failed(let e): PageNote(title: DashWords.searchFailed, detail: e, button: DashWords.retry) { s.look(now: true) }
            case .reading, .ready:
                if let a = s.answer { found(LookBeforeFacts(a, fleet: store.model.fleet, now: store.clock())).opacity(s.phase == .reading ? 0.55 : 1) }
                else { VStack(spacing: 0) { ForEach(0..<4, id: \.self) { _ in RowShape() } } }
            }
        }
        .padding(.vertical, 6).frame(maxWidth: 860, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { if !store.model.isPreview { isTyping = true } }
        .onDisappear { s.rest() }
        .onChange(of: s.words) { s.look() }
    }
    private var field: some View {
        HStack(spacing: 12) {
            Image(systemName: Symbols.search).font(.system(size: 19, weight: .medium)).foregroundStyle(PanelLook.quiet).accessibilityHidden(true)
            TextField(say("Look.before.field"), text: $search.words, prompt: Text(say("Look.before.field")).fontWeight(.regular).foregroundStyle(PanelLook.quiet)).textFieldStyle(.plain).font(.system(size: 22, weight: .medium)).focused($isTyping).accessibilityLabel(say("Look.before.field")).onSubmit { search.look(now: true) }
            if search.phase == .reading { ProgressView().controlSize(.small) }
            if !search.words.isEmpty { IconButton(DashWords.clear, symbol: Symbols.close) { search.words = ""; isTyping = true } }
        }
        .padding(.horizontal, 16).frame(height: 54)
        .background { RoundedRectangle(cornerRadius: DashLook.corner, style: .continuous).fill(Color(nsColor: .textBackgroundColor)) }
        .overlay { RoundedRectangle(cornerRadius: DashLook.corner, style: .continuous).strokeBorder(isTyping ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.16)), lineWidth: isTyping ? 2 : 1) }
    }
    @ViewBuilder private func found(_ f: LookBeforeFacts) -> some View {
        if f.rows.isEmpty { PageNote(title: f.title, detail: (f.gaps.isEmpty ? [say("Look.before.otherWords")] : f.gaps).joined(separator: " "), face: .notFound).fixedSize(horizontal: false, vertical: true) }
        else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(f.rows.enumerated()), id: \.element.id) { i, r in
                    if i > 0 { Rectangle().fill(DashLook.line).frame(height: 1) }
                    PastRow(row: r, words: search.asked, ink: r.project.map { store.model.tones[$0] }) { store.showChat(r.id) }
                }
                if !f.gaps.isEmpty { VStack(alignment: .leading, spacing: 3) { ForEach(f.gaps, id: \.self) { Text($0) } }.font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true).padding(.top, 16) }
            }.task(id: f.rows.map(\.project)) { store.model.tones.hear(f.rows.compactMap(\.project)) }
        }
    }
}
private struct PastRow: View {
    let row: LookBeforeFacts.Row, words: String, ink: Color?, open: () -> Void
    var body: some View {
        let r = row
        if r.isGone { inside.padding(.horizontal, 0).accessibilityElement(children: .ignore).accessibilityLabel(r.spoken) }
        else { TileButton(action: open) { inside }.accessibilityElement(children: .ignore).accessibilityLabel(r.spoken).accessibilityAddTraits(.isButton).accessibilityAction { open() } }
    }
    private var inside: some View {
        let r = row
        return HStack(alignment: .top, spacing: 12) {
            Group { if let p = r.provider { ProviderIcon(provider: p, size: 22) } else { Color.clear } }.frame(width: 22, height: 22).padding(.top, 1).opacity(r.isGone ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: r.title).font(ChartType.quiet).lineLimit(1).foregroundStyle(r.isGone ? PanelLook.quiet : .primary); Spacer(minLength: 0)
                    if let w = r.when { Text(w).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize() }
                }
                Text(PastMarks.marked(r.snippet, words)).foregroundStyle(PanelLook.quiet).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    if let p = r.project { HStack(spacing: 5) { Circle().fill(ink ?? ProjectInk.others).frame(width: 7, height: 7); Text(verbatim: p) } }
                    if let x = r.result { Text(x) }
                    if let m = r.mac { Text(verbatim: m) }
                    if let c = r.copied { Text(c) }
                    if let m = r.matched { Text(m) }
                    if r.isGone { Text(say(r.hasCopy ? "Look.before.goneCopy" : "Look.before.gone")).foregroundStyle(.primary) }
                }.font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1).monospacedDigit()
            }
        }.padding(.vertical, 12)
    }
}
/// The words that were asked for stand out in the piece of text. It stays plain text: nothing in it is a link or a style.
enum PastMarks {
    static func marked(_ s: String, _ words: String) -> AttributedString {
        var a = AttributedString(s)
        for w in Set(words.split { !$0.isLetter && !$0.isNumber }.map(String.init)) where w.count >= 3 {
            var from = s.startIndex
            while from < s.endIndex, let r = s.range(of: w, options: [.caseInsensitive, .diacriticInsensitive], range: from..<s.endIndex) {
                if let x = Range(r, in: a) { a[x].foregroundColor = .primary; a[x].font = .body.weight(.semibold) }
                from = r.upperBound
            }
        }
        return a
    }
}
