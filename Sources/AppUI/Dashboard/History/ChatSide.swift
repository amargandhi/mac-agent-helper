import SwiftUI
import HelperCore

/// Beside the table: the chat that is chosen, or all of them together.
struct ChatSide: View {
    let store: DashStore, chats: ChatStore
    /// It has the whole page, so it has a way back to the list and lines that are not too long to read.
    var isPage = false
    @State private var place = ScrollPosition(edge: .top)
    /// Whose place that is: while the next chat comes, it is still that of the last one.
    @State private var shown = Shown()
    private final class Shown { var id: String? }
    /// The next chat takes the place of the last one: what is the same for every chat stays and only its words change, and what remembers something of one chat is made anew by its id.
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if isPage { Button(DashWords.back, systemImage: Symbols.back) { chats.leave(isPage: true) }.buttonStyle(.link).keyboardShortcut(.cancelAction) }
                if let g = chats.group { GroupSide(store: store, chats: chats, group: g) } else if let d = chats.detail { OneSide(store: store, chats: chats, detail: d) }
            }
            .padding(20).frame(maxWidth: isPage && !chats.isWide ? 560 : DashLook.widest, alignment: .leading).frame(maxWidth: .infinity)
        }
        .environment(\.isChatPage, isPage).defaultAppStorage(chats.choices)
        .scrollBounceBehavior(.basedOnSize).scrollPosition($place)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { if let id = chats.detail?.id, shown.id == id { chats.seat.at[id] = $1 } }
        .onAppear { sit(chats.detail?.id) }.onChange(of: chats.detail?.id) { sit($1) }
        .onChange(of: chats.seat.wish) { if let w = $1 { place.scrollTo(y: w.y) } }.background(Look.ground)
        .task(id: "\(chats.detail?.id ?? "") \(store.model.readAt?.timeIntervalSince1970 ?? 0)") { async let card: Void = chats.readCard(); async let branch: Void = chats.readBranch(); await chats.readStory(); await card; await branch }
    }
    private func sit(_ id: String?) { if let y = id.flatMap({ chats.seat.at[$0] }), y > 0 { place.scrollTo(y: y) } else { place.scrollTo(edge: .top) }; shown.id = id }
}
private extension EnvironmentValues { @Entry var isChatPage = false }
private struct CloseSide: View { let store: DashStore
    @Environment(\.isChatPage) private var isPage
    var body: some View { if !isPage { IconButton(DashWords.close, symbol: Symbols.close) { store.closeChat() }.padding(-6) } } }
private struct GroupSide: View {
    let store: DashStore, chats: ChatStore, group: ChatGroup
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) { VStack(alignment: .leading, spacing: 2) { Text(group.tokens).font(ChartType.figure).monospacedDigit(); Text(group.title).font(ChartType.small).foregroundStyle(PanelLook.quiet) }; Spacer(minLength: 8); CloseSide(store: store) }
            ProjectPick(chats: chats, ids: Set(group.ids), project: group.projects.count == 1 ? group.projects.first ?? nil : nil, isMixed: group.projects.count > 1, of: group.title)
        }
        // Where the tokens of the chosen chats went, largest first.
        VStack(alignment: .leading, spacing: 9) { ForEach(group.largest) { x in GroupLine(line: x, most: group.largest.first?.count ?? 1) { chats.choose([x.id]) } } }
        FactGrid(facts: group.facts)
        if group.facts.contains(where: { $0.id == DashWords.estimate }) { SideNote(PanelWords.costNote) }
        CopyText(title: ChatWords.askAbout(group.ids.count), help: ChatWords.askHelp, text: chats.request(Set(group.ids)).text, isSmall: false)
    }
}
private struct GroupLine: View {
    let line: ChatLine, most: Int, open: () -> Void
    var body: some View {
        TileButton(action: open) {
            HStack(spacing: 10) {
                ChatIcon(brands: line.brands, size: 18)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) { Text(line.part ?? line.title).lineLimit(1).help(line.title); Spacer(minLength: 8); Text(line.count < 0 ? ChatWords.dash : line.tokens).foregroundStyle(PanelLook.quiet).monospacedDigit() }
                    GeometryReader { g in ZStack(alignment: .leading) { Capsule().fill(ChartInk.rest); Capsule().fill(ProviderInk.color(line.provider)).frame(width: max(0, CGFloat(line.count) / CGFloat(max(1, most)) * g.size.width)) } }.frame(height: 4)
                }
            }.padding(.vertical, 5)
        }
    }
}
/// What it is called. A double-click writes it anew, and so does the pencil, which is quiet until the pointer comes.
private struct ChatName: View {
    let chats: ChatStore, detail: ChatDetail
    @State private var isUnder = false
    var body: some View {
        let d = detail, key = "chats.detail." + d.id, can = chats.canName(d.id), isOpen = Renaming.shared.open == key
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            NameLabel(name: d.isUntitled ? "" : d.title, key: key, given: d.title, font: .system(size: 16, weight: .semibold), lines: 3, keep: can ? { await chats.rename(chat: d.id, to: $0) } : nil).opacity(d.isUntitled && !isOpen ? 0 : 1)
                .overlay(alignment: .topLeading) { if d.isUntitled, !isOpen { Text(d.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(PanelLook.quiet).lineLimit(1).fixedSize().allowsHitTesting(false) } }
            if can, !isOpen { Button(say("Chats.rename"), systemImage: Symbols.rename) { Renaming.shared.open = key }.labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(PanelLook.quiet).frame(width: 28, height: 28).contentShape(.rect).padding(.horizontal, -3).padding(.vertical, -5).opacity(isUnder ? 1 : 0.45).help(say("Chats.rename")) }
        }
        .onHover { isUnder = $0 }
        .contextMenu { if can { Button(say("Chats.rename")) { Renaming.shared.open = key }; if chats.isNamed(d.id) { Button(say("Chats.firstTitle")) { Task { _ = await chats.rename(chat: d.id, to: "") } } } }; Button(DashWords.copy) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(d.title, forType: .string) } }
    }
}
/// The project of a chat, and the way to another one.
private struct ProjectPick: View {
    let chats: ChatStore, ids: Set<String>, project: String?; var isMixed = false
    /// The chat it belongs to, or how many are chosen: the list has a column with the same name.
    var of: String?
    @State private var isUnder = false
    var body: some View {
        if chats.canSort {
            Menu { ProjectChoices(chats: chats, ids: ids, now: project) } label: { label(true) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().onHover { isUnder = $0 }.accessibilityLabel(PanelWords.join([ChatWords.field(.project), of])).accessibilityValue(project ?? say("Chats.noProject"))
        } else if project != nil { label(false) }
    }
    private func label(_ isMenu: Bool) -> some View {
        HStack(spacing: 6) {
            if let project { Circle().fill(chats.colour(of: project)).frame(width: 9, height: 9) }
            Text(project ?? (isMixed ? say("Chats.moveTo") : say("Chats.noProject"))).fontWeight(.medium).lineLimit(1)
            if isMenu { Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(PanelLook.quiet) }
        }
        .padding(.horizontal, 10).frame(height: 28).background(.primary.opacity(isMenu ? isUnder ? 0.1 : 0.055 : 0), in: .capsule).contentShape(.capsule).padding(.leading, isMenu ? 0 : -10)
    }
}
private struct OneSide: View {
    let store: DashStore, chats: ChatStore, detail: ChatDetail
    @AppStorage("history.more") private var isMore = false
    @AppStorage("history.flow") private var isFlow = false
    @Environment(\.isChatPage) private var isPage
    var body: some View {
        let d = detail, hue = ProviderInk.color(d.provider), wide = chats.isWide
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                ChatIcon(brands: d.brands, size: 28)
                ChatName(chats: chats, detail: d).id(d.id).padding(.top, 4).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4); CloseSide(store: store)
            }
            // Whose it is, on one line under its name.
            let from = chats.cameFrom, isElsewhere = from != nil && from != d.starter, row = isElsewhere ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
            row {
                if d.parent == nil { ProjectPick(chats: chats, ids: [d.id], project: d.project, of: d.title) }
                else if isElsewhere {
                    // Opened from a chat further up: back to that one, and to the one that started it. A page has the way back at its top.
                    HStack(spacing: 14) { if !isPage { Button(DashWords.back, systemImage: Symbols.back) { chats.goBack() }.buttonStyle(.link).fixedSize() }; Button(ChatWords.showParent) { chats.choose(parentOf: d) }.buttonStyle(.link).fixedSize() }
                } else { Button(ChatWords.showParent, systemImage: Symbols.back) { chats.choose(parentOf: d) }.buttonStyle(.link).fixedSize() }
                Text(PanelWords.join([d.isAccountKnown ? d.account : nil, d.when])).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().lineLimit(1)
            }
        }
        if !wide { said }
        course(hue)
        if !wide { rest }
    }
    /// What it was about, in its own words.
    @ViewBuilder private var said: some View {
        let d = detail
        if let h = store.hit.flatMap({ id in store.history.hits?.first { $0.id == id } }), h.chat == d.id, !h.text.isEmpty { FoundHere(hit: h, words: store.history.hitsFor).id(h.id) }
        if let w = chats.said { ChatWordsView(words: w).id(d.id) }
        if let c = chats.card { ChatCardView(card: c).id(d.id) }
    }
    /// What it used with all it started, and how that went: over its time, or from one agent to the next.
    @ViewBuilder private func course(_ hue: Color) -> some View {
        let d = detail, s = chats.spend, hasFlow = (s?.subs ?? 0) > 0, flows = hasFlow && (isFlow || chats.isWide)
        if let s {
            VStack(alignment: .leading, spacing: 8) {
                SpendFigure(spend: s, story: chats.story, cursor: chats.storyCursor, point: chats.storyPoint, of: d.title, hasReplay: !flows && chats.story != nil)
                if hasFlow { SpendList(spend: s) { chats.visit($0) } }
                if let m = s.own(chats.story?.more).last { Text(m).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().lineLimit(1).minimumScaleFactor(0.9) }
            }.id(d.id)
            let picks = ChatReplay.picks(d.id, chats, isFlow: flows), canChoose = hasFlow && !chats.isWide
            if canChoose || !picks.isEmpty {
                ChatReplayRow(picks: picks) {
                    if canChoose { Picker(DashWords.show, selection: $isFlow) { Text(say("Chats.flow.timeline")).tag(false); Text(say("Chats.flow.flow")).tag(true) }.pickerStyle(.segmented).labelsHidden().fixedSize() }
                } end: {
                    if canChoose, flows { IconButton(say("Chats.flow.larger"), symbol: "arrow.up.left.and.arrow.down.right") { chats.widen(true) } }
                }.id(d.id)
            }
        }
        if flows, let s { ChatFlowView(spend: s, state: Binding { chats.flows[d.id] ?? .init() } set: { chats.flows[d.id] = $0 }, move: { chats.seat.move(d.id, by: $0) }) { chats.visit($0) }.id(d.id) }
        else if let t = chats.story { ChatStoryView(story: t, hue: hue, title: d.id, cursor: chats.storyCursor, point: chats.storyPoint, open: { chats.visit($0) }).id(d.id) }
    }
    @ViewBuilder private var rest: some View {
        let d = detail
        Ways(store: store, chats: chats, detail: d).id(d.id)
        Rectangle().fill(DashLook.line).frame(height: 1)
        if !d.subs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SideTitle(ChatWords.subagents(d.subs.count))
                ForEach(d.subs.prefix(30)) { s in
                    TileButton { chats.visit(s.id) } label: {
                        HStack(spacing: 10) { ChatIcon(brands: s.brands, size: 16); VStack(alignment: .leading, spacing: 1) { Text(s.title).lineLimit(1); Text(s.under).font(ChartType.small).foregroundStyle(PanelLook.quiet).lineLimit(1) }; Spacer(minLength: 8); Text(s.tokens).foregroundStyle(PanelLook.quiet).monospacedDigit() }.padding(.vertical, 5)
                    }
                }
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) { Text(ChatWords.account).foregroundStyle(PanelLook.quiet); Spacer(minLength: 12); if let a = d.accountID, d.isAccountKnown { Button { store.show(account: a) } label: { Text(d.account).frame(minHeight: 28).contentShape(.rect) }.buttonStyle(.link).padding(.vertical, -6) } else { Text(d.account == ChatWords.notKnown ? ChatWords.dash : d.account).foregroundStyle(d.account == ChatWords.notKnown ? PanelLook.quiet : .primary).accessibilityLabel(d.account) } }
            ForEach(d.facts) { f in HStack(alignment: .firstTextBaseline) { Text(f.id).foregroundStyle(PanelLook.quiet); Spacer(minLength: 12); Text(f.value == ChatWords.notKnown ? ChatWords.dash : f.value).monospacedDigit().multilineTextAlignment(.trailing).textSelection(.enabled) }.accessibilityElement(children: .combine) }
        }
        VStack(alignment: .leading, spacing: 14) {
            Disclosure(title: ChatWords.more, isOpen: $isMore)
            if isMore { deeper }
        }
    }
    @ViewBuilder private var deeper: some View {
        let d = detail
        if let n = d.accountNote { SideNote(n) }
        ForEach(d.limits) { l in
            VStack(alignment: .leading, spacing: 5) {
                Text(l.words).fixedSize(horizontal: false, vertical: true)
                if let a = l.before, let b = l.after, !l.wasReset { LimitMove(before: a, after: b, ink: ProviderInk.color(d.provider)) }
            }
        }
        if !d.limits.isEmpty { ForEach(d.limitNotes, id: \.self) { SideNote($0) } }
        FactGrid(facts: d.work); if d.cost != nil { SideNote(PanelWords.costNote) }
        if !d.load.isEmpty { SideTitle(d.macTitle); FactGrid(facts: d.load) }
        SideNote(d.saved)
    }
}
/// The message a search found, in the chat it stands in, with the words that were looked for.
private struct FoundHere: View {
    let hit: HistoryPicture.Hit, words: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) { Text(say("Chats.said.found")); Spacer(minLength: 8); Text(hit.under).lineLimit(1) }.font(ChartType.small).foregroundStyle(PanelLook.quiet)
            Text(FoundText.marked(hit.text, words)).lineSpacing(2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.tint.opacity(0.1), in: .rect(cornerRadius: 8, style: .continuous)).accessibilityElement(children: .combine)
    }
}
/// The request and the last reply: two lines of each in its own words, and the rest when somebody wants it.
private struct ChatWordsView: View {
    let words: RunWords
    @State private var isWhole = false
    @State private var width: CGFloat = 0
    var body: some View {
        let parts = [(say("Chats.said.first"), words.first, false), (say("Chats.said.last"), words.last, true)].compactMap { n, t, q in t.map { (name: n, text: $0, isQuiet: q) } }, cut = parts.map { FitLines.cut($0.text, lines: 2, width: width) }, isCut = zip(parts, cut).contains { $0.text != $1 }
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(parts.enumerated()), id: \.offset) { i, p in
                VStack(alignment: .leading, spacing: 2) { Text(p.name).font(ChartType.small).foregroundStyle(PanelLook.quiet); Text(isWhole ? p.text : cut[i]).foregroundStyle(p.isQuiet ? PanelLook.quiet : Color.primary).lineSpacing(2).lineLimit(isWhole ? nil : 2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }.accessibilityElement(children: .combine)
            }
            if isCut { MoreButton(isWhole: $isWhole) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}
/// What can be done with it: carry on, look at its copy, or give it to an agent.
private struct Ways: View {
    let store: DashStore, chats: ChatStore, detail: ChatDetail
    var body: some View {
        let d = detail, w = d.way
        VStack(alignment: .leading, spacing: 8) {
            Flow(gap: 8) {
                if w.pid != nil || w.bundle != nil, let a = w.app { Button(ChatWords.openIn(a)) { chats.open(w) }.help(ChatWords.openHelp) }
                if let r = w.resume, w.bundle == nil { CopyText(title: ChatWords.copyResume, help: ChatWords.copyResumeHelp, text: r, isSmall: false) }
                if d.isSaved, d.isHere { Button(ChatWords.showCopy) { chats.showCopy(of: d) } }
                CopyText(title: ChatWords.ask, help: ChatWords.askHelp, text: chats.request([d.id]).text, isSmall: false)
            }
            if let n = chats.note { SideNote(n) }
        }
    }
}
/// How far the limit moved: what was there before is pale, and what came during the chat is full.
private struct LimitMove: View {
    let before: Double, after: Double, ink: Color
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, a = min(100, max(0, before)) / 100 * w, b = min(100, max(0, after)) / 100 * w
            ZStack(alignment: .leading) { Rectangle().fill(DashLook.track); Rectangle().fill(DashLook.reference.opacity(0.45)).frame(width: a); Rectangle().fill(ink).frame(width: max(0, b - a)).offset(x: a) }.clipShape(.capsule)
        }
        .frame(height: 6).accessibilityHidden(true)
    }
}
struct SideTitle: View { let s: String; init(_ s: String) { self.s = s }
    var body: some View { Text(s).font(PanelLook.note.weight(.semibold)).foregroundStyle(PanelLook.quiet).accessibilityAddTraits(.isHeader) } }
struct SideNote: View { let s: String; init(_ s: String) { self.s = s }
    var body: some View { Text(s).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) } }
/// Names on the left and values on the right, so a long value has the room it needs.
struct FactGrid: View {
    let facts: [ChatDetail.Fact]
    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
            ForEach(facts) { f in GridRow { Text(f.id).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true); Text(f.value).foregroundStyle(f.value == ChatWords.notKnown ? PanelLook.quiet : .primary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }.accessibilityElement(children: .combine) }
        }
    }
}
