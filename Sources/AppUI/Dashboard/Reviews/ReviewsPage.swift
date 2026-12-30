import SwiftUI
import HelperCore

/// What an agent found when it looked back, the chats that show it, and what the person thought of it.
struct ReviewsPage: View {
    let store: DashStore
    @State private var width: CGFloat = 900
    var body: some View {
        let s = store.reviews, p = s.picture
        VStack(spacing: 0) {
            if let d = s.deleted { ReviewDeleted(store: store, title: d.title); Divider() }
            if let r = p.shown {
                HStack(spacing: 0) {
                    if p.reviews.count > 1 { ReviewList(store: store, reviews: p.reviews, shown: r.id).frame(width: width < 800 ? 212 : 264); Divider() }
                    ScrollView { ReviewBody(store: store, review: r, isWide: width - (p.reviews.count > 1 ? 264 : 0) >= 940).padding(DashLook.edge).frame(maxWidth: .infinity, alignment: .leading) }.scrollBounceBehavior(.basedOnSize).id(r.id)
                }
            }
            else if p.isReading { if let e = p.problem { PageNote(title: ChatWords.reviewsFailed, detail: e, button: DashWords.retry) { store.retry() } } else { VStack(spacing: 0) { ForEach(0..<5, id: \.self) { _ in RowShape() } }.padding(DashLook.edge).frame(maxHeight: .infinity, alignment: .top) } }
            else { ReviewsFirst(store: store) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}
private struct ReviewDeleted: View {
    let store: DashStore, title: String
    var body: some View {
        HStack(spacing: 10) { Text(ChatWords.reviewDeleted(title)).lineLimit(1); Button(PanelWords.undo) { store.reviews.restore() }.buttonStyle(.link).keyboardShortcut("z", modifiers: .command).disabled(store.actions.busy.contains("review")); Spacer(minLength: 0) }.font(ChartType.small).padding(.horizontal, DashLook.edge).frame(height: 34)
    }
}
private struct ReviewList: View {
    let store: DashStore, reviews: [ReviewsPicture.Review], shown: String
    var body: some View {
        ScrollView {
            ChosenRows(chosen: shown) {
                ForEach(reviews) { r in
                    ListRow(isChosen: r.id == shown, spoken: PanelWords.join([r.title, r.under, ChatWords.open(r.open)])) { store.pick(finding: r.id) } icon: {
                        if let p = r.by { ProviderIcon(provider: p, size: 20) } else { Image(systemName: "person.crop.circle").font(.system(size: 18)).foregroundStyle(PanelLook.quiet) }
                    } name: { Text(r.title).font(.system(size: 13, weight: .medium)).lineLimit(2).allowsHitTesting(false) } under: { Text(r.when).lineLimit(1) } end: {
                        if r.open > 0 { Text(Figures.number(r.open)).font(ChartType.axis.weight(.semibold)).monospacedDigit().padding(.horizontal, 7).frame(height: 18).background(.primary.opacity(0.08), in: .capsule).help(ChatWords.open(r.open)) }
                    }
                }
            }
            .padding(12)
        }
    }
}
/// One review: its name, a few lines of what it says, and its findings. Those with an answer stand below, closed.
private struct ReviewBody: View {
    let store: DashStore, review: ReviewsPicture.Review; var isExample = false, isWide = false
    @State private var moment = ReviewMoment()
    var body: some View {
        let r = review, open = r.findings.filter { $0.answer == nil }, done = r.findings.filter { $0.answer != nil }
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 10) {
                    Text(r.title).font(ChartType.answer).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    ReviewFace(moment: moment)
                    if !isExample { Menu { Button(ChatWords.deleteReview, role: .destructive) { store.reviews.delete(r) } } label: { Image(systemName: Symbols.more).frame(width: 28, height: 28).contentShape(.rect).accessibilityLabel(ChatWords.moreActions) }.menuStyle(.button).buttonStyle(.plain).foregroundStyle(PanelLook.quiet).menuIndicator(.hidden).fixedSize().disabled(store.actions.busy.contains("review")) }
                }
                Text(PanelWords.join([r.period, r.under])).font(ChartType.small).foregroundStyle(PanelLook.quiet)
                if let s = r.summary { Summary(text: s).frame(maxWidth: 640, alignment: .leading).padding(.top, 4) }
                if let e = store.actions.problem["review"], !isExample { SideNote(e) }
            }
            .padding(.bottom, 4)
            if isWide, open.count > 1 {
                TileRow(least: 380, gap: 12) { ForEach(open) { f in FindingCard(store: store, review: r, finding: f, isExample: isExample).comes(f.id, moment) } }.environment(\.cardFills, true)
            } else { ForEach(open) { f in FindingCard(store: store, review: r, finding: f, isExample: isExample).comes(f.id, moment) } }
            if !done.isEmpty {
                SideTitle(say("Chats.review.answered")).padding(.top, open.isEmpty ? 0 : 8)
                ForEach(done) { f in AnsweredRow(store: store, review: r, finding: f, isExample: isExample) }
            }
        }
        .moves(Motion.move, value: open.map(\.id)).looksBack(moment, store, r, isExample: isExample, lines: isWide ? 6 : 4)
    }
}
/// Three lines that end at a whole word, and the rest when somebody wants it. A short one has no more.
private struct Summary: View {
    let text: String
    @State private var isWhole = false
    @State private var width: CGFloat = 0
    var body: some View {
        let cut = FitLines.cut(text, lines: 3, width: width, spacing: 3)
        VStack(alignment: .leading, spacing: 4) {
            Text(isWhole ? text : cut).lineSpacing(3).lineLimit(isWhole ? nil : 3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            if cut != text { MoreButton(isWhole: $isWhole) }
        }
    }
}
/// The finding, what it rests on, what to try with its one button, and up to three of the chats that show it. All of them are one click further.
private struct FindingCard: View {
    let store: DashStore, review: ReviewsPicture.Review, finding: ReviewsPicture.Finding, isExample: Bool
    var body: some View { Card { FindingBody(store: store, review: review, finding: finding, isExample: isExample) }.allowsHitTesting(!isExample) }
}
private struct FindingBody: View {
    let store: DashStore, review: ReviewsPicture.Review, finding: ReviewsPicture.Finding, isExample: Bool
    private static let most = 3
    var body: some View {
        let f = finding, row = "answer/\(review.id)/\(f.id)", lines = f.lines.prefix(Self.most), rest = f.chats.count - lines.count
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(f.claim).font(ChartType.quiet).lineSpacing(2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                // What it rests on: how many chats, and whose they were.
                Flow(gap: 14) {
                    if !f.chats.isEmpty { Text(ChatWords.chats(f.chats.count)).font(ChartType.small).monospacedDigit().foregroundStyle(PanelLook.quiet).frame(height: 28) }
                    ForEach(f.limits) { l in EvidenceLink(title: l.title, help: ChatWords.showLimit) { store.show(account: l.id, meter: l.meter) } icon: { if let p = l.provider { ProviderIcon(provider: p, size: 14) } } }
                    ForEach(f.macs) { m in EvidenceLink(title: m.title, help: ChatWords.showTheMac) { store.open(mac: m.id) } icon: { Image(part: .macs).resizable().scaledToFit().frame(width: 14, height: 14) } }
                }
                // The days of a few stand in their rows. Of many, the line shows when they were.
                if f.dots.count > Self.most { DotLine(dots: f.dots, from: review.from, to: review.to) { store.showChat($0) } }
            }
            .frame(maxWidth: 640, alignment: .leading)
            if let s = f.suggestion {
                HStack(alignment: .firstTextBaseline, spacing: 8) { Text(ChatWords.suggestion).foregroundStyle(PanelLook.quiet).fixedSize(); Text(s).lineSpacing(2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }.accessibilityElement(children: .combine).frame(maxWidth: 640, alignment: .leading)
            }
            answers(f, row)
            if let e = store.actions.problem[row] { SideNote(e) }
            if !f.lines.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Divider().padding(.bottom, 6)
                    ForEach(Array(lines)) { l in EvidenceRow(line: l) { store.showChat(l.id) } }
                    if rest > 0 { Button { store.showChats(f.chats, called: ChatWords.chatsFrom(review.title), review.from, review.to) } label: { Text(say("Chats.more", rest)).frame(height: 28).contentShape(.rect) }.buttonStyle(.link).accessibilityLabel(PanelWords.join([say("Chats.more", rest), f.claim])) }
                }
            }
        }
    }
    /// One button for the step, and the other two answers in the menu beside it. What was answered has a tick, and a second press takes it back.
    private func answers(_ f: ReviewsPicture.Finding, _ row: String) -> some View {
        let given = ChatWords.answers.first { $0.value == f.answer }, first = given ?? ChatWords.answers[0]
        return HStack(spacing: 8) {
            if given != nil { AnswerButton(title: first.state, about: f.claim) { store.reviews.answer(review.id, f.id, nil) } }
            else { Button(first.title) { store.reviews.answer(review.id, f.id, first.value) }.buttonStyle(.borderedProminent).accessibilityLabel(PanelWords.join([first.title, f.claim])) }
            Menu { ForEach(ChatWords.answers.filter { $0.value != first.value }, id: \.value) { a in Button(a.title) { store.reviews.answer(review.id, f.id, a.value) } } } label: { Image(systemName: Symbols.more).frame(width: 28, height: 28).contentShape(.rect) }
                .menuStyle(.button).buttonStyle(.plain).foregroundStyle(PanelLook.quiet).menuIndicator(.hidden).fixedSize().help(ChatWords.yourAnswer).accessibilityLabel(PanelWords.join([ChatWords.yourAnswer, f.claim]))
        }
        .frame(maxWidth: .infinity, alignment: .leading).disabled(store.actions.busy.contains(row)).accessibilityElement(children: .contain)
    }
}
/// The answer that was given, with a tick.
private struct AnswerButton: View {
    let title: String, about: String, press: () -> Void
    @State private var isUnder = false
    var body: some View {
        Button(action: press) { HStack(spacing: 5) { Image(systemName: Symbols.chosen).font(.system(size: 10, weight: .semibold)); Text(title).fontWeight(.medium) }.foregroundStyle(isUnder ? PanelLook.quiet : Color.primary).frame(height: 28).contentShape(.rect) }
            .buttonStyle(.plain).fixedSize().onHover { isUnder = $0 }.accessibilityLabel(PanelWords.join([title, about])).accessibilityAddTraits(.isSelected)
    }
}
/// The chats a finding rests on, one dot each on the time it was at work, over the time the review is about. A click opens it.
private struct DotLine: View {
    let dots: [ReviewsPicture.Dot], from: Date, to: Date, open: (String) -> Void
    @State private var under: String?
    private func place(_ d: Date) -> Double { min(1, max(0, d.timeIntervalSince(from) / max(1, to.timeIntervalSince(from)))) }
    private func day(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: Figures.locale).day().month(.abbreviated)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { g in
                Rectangle().fill(ChartInk.rest).frame(height: 1).position(x: g.size.width / 2, y: 9)
                ForEach(dots) { d in
                    Button { open(d.id) } label: { Circle().fill(ChartInk.aim).stroke(Look.ground, lineWidth: 1.5).frame(width: under == d.id ? 12 : 9, height: under == d.id ? 12 : 9).frame(width: 18, height: 18).contentShape(.circle) }.buttonStyle(.plain)
                        .onHover { h in if h { under = d.id } else if under == d.id { under = nil } }.help(PanelWords.join([d.title, day(d.at)])).position(x: min(g.size.width - 5, max(5, place(d.at) * g.size.width)), y: 9)
                }
            }
            .frame(height: 18)
            HStack { Text(day(from)); Spacer(minLength: 8); Text(day(to.addingTimeInterval(-1))) }.font(ChartType.axis).foregroundStyle(PanelLook.quiet).monospacedDigit()
        }
        .moves(Motion.quick, value: under).accessibilityElement(children: .ignore).accessibilityLabel(ChatWords.chats(dots.count)).accessibilityValue(dots.map { PanelWords.join([$0.title, day($0.at)]) }.joined(separator: ", "))
    }
}
/// A chat that a finding or an error rests on: what it is called, how it ended and when. A click opens it in History.
struct EvidenceRow: View {
    let line: ChatLine, open: () -> Void
    var body: some View {
        let l = line
        TileButton(action: open) {
            HStack(spacing: 10) {
                ChatIcon(brands: l.brands, size: 18)
                Text(l.title).lineLimit(1).foregroundStyle(l.isUntitled ? PanelLook.quiet : .primary)
                Spacer(minLength: 12)
                Text(l.result).foregroundStyle(PanelLook.quiet).lineLimit(1)
                Text(l.when).monospacedDigit().foregroundStyle(PanelLook.quiet).lineLimit(1).fixedSize()
            }
            .frame(height: 30)
        }
        .accessibilityElement(children: .combine)
    }
}
/// An account or a Mac the finding is about: quiet, and still a way there.
private struct EvidenceLink<Icon: View>: View {
    let title: String, help: String, open: () -> Void
    @ViewBuilder let icon: Icon
    @State private var isUnder = false
    var body: some View { Button(action: open) { HStack(spacing: 5) { icon; Text(title).lineLimit(1).underline(isUnder) }.font(ChartType.small).foregroundStyle(isUnder ? .primary : PanelLook.quiet).frame(height: 28).contentShape(.rect) }.buttonStyle(.plain).onHover { isUnder = $0 }.help(help) }
}
/// One line until somebody wants to read it again.
private struct AnsweredRow: View {
    let store: DashStore, review: ReviewsPicture.Review, finding: ReviewsPicture.Finding, isExample: Bool
    @State private var isOpen = false
    var body: some View {
        let f = finding, answer = ChatWords.answers.first { $0.value == f.answer }?.state ?? ""
        VStack(alignment: .leading, spacing: 10) {
            TileButton { Motion.run(Motion.move) { isOpen.toggle() } } label: {
                HStack(spacing: 10) {
                    Image(systemName: f.answer == "not_useful" ? Symbols.remove : Symbols.confirmed).foregroundStyle(PanelLook.quiet).drawn(f.id, isTick: f.answer != "not_useful").accessibilityHidden(true)
                    Text(f.claim).lineLimit(1); Spacer(minLength: 12); Text(answer).foregroundStyle(PanelLook.quiet).fixedSize()
                    Image(systemName: Symbols.disclosure).imageScale(.small).foregroundStyle(PanelLook.quiet).rotationEffect(.degrees(isOpen ? 90 : 0)).accessibilityHidden(true)
                }
                .frame(height: 32)
            }
            .accessibilityElement(children: .combine).accessibilityValue(isOpen ? DashWords.shownNow : DashWords.hiddenNow)
            if isOpen { Card { FindingBody(store: store, review: review, finding: f, isExample: false) }.environment(\.cardFills, false) }
        }
        .padding(.horizontal, DashLook.row).allowsHitTesting(!isExample)
    }
}
/// No reviews yet: one line, one button, and a still picture of one.
private struct ReviewsFirst: View {
    let store: DashStore
    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 8) {
                    Text(ChatWords.noReviews).font(ChartType.answer)
                    Text(say("Chats.review.none")).foregroundStyle(PanelLook.quiet).multilineTextAlignment(.center).frame(maxWidth: 460)
                    AskMenu(store: store).controlSize(.large).padding(.top, 8)
                }
                ReviewBody(store: store, review: Self.example, isExample: true).padding(24).frame(maxWidth: 560, alignment: .leading)
                    .background(Look.side, in: .rect(cornerRadius: 16, style: .continuous)).overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(DashLook.line) }
                    .scaleEffect(0.92, anchor: .top).mask { LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
                    .opacity(0.8).allowsHitTesting(false).accessibilityHidden(true)
            }
            .padding(.top, 44).padding(.horizontal, DashLook.edge).frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
    /// 14 December, as its own words say.
    private static let began = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 14)) ?? .distantPast
    static let example = ReviewsPicture.Review(id: "example", title: say("ReviewsPage.whereTheWeekWent"), under: say("ReviewsPage.byClaude"), when: "", by: .claude, period: say("ReviewsPage.14DecTo20"), summary: nil, findings: [
        .init(id: "f1", claim: say("ReviewsPage.threeLongChatsStopped"), suggestion: say("ReviewsPage.startLongJobsOn"), chats: ["1", "2", "3"], dots: [0.2, 0.45, 0.8].map { .init(id: "\($0)", title: "", at: began.addingTimeInterval($0 * 7 * 86400)) }, limits: [.init(id: "x", title: say("ReviewsPage.work"), provider: .claude)], macs: [], answer: nil),
        .init(id: "f2", claim: say("ReviewsPage.smallTextChangesUsed"), suggestion: say("ReviewsPage.tryASmallerModel"), chats: ["1", "2"], limits: [], macs: [], answer: nil)], open: 2, at: .distantPast, from: began, to: began.addingTimeInterval(7 * 86400))
}
