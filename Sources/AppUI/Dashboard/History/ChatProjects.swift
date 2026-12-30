import SwiftUI
import UniformTypeIdentifiers
import HelperCore

/// One project, or the name of a folder nobody has put in a project yet. Both take chats.
struct ChatProject: Equatable, Identifiable {
    var id: String, name: String, tone: String?, isFolder: Bool, tokens: Int, chats: Int
    var key: String { "chats.project." + id }
}
/// What was just moved, with its way back.
struct ChatMoved: Equatable { var count: Int, to: String?; var act: String?
    /// Said instead, for what was done to a project or to the name of a chat.
    var said: String?
    var words: String { said ?? to.map { say("Chats.moved", count, Text.safe($0, max: 40)) } ?? say("Chats.takenOut", count) } }

extension UTType { static let chats = UTType(exportedAs: "com.agenthelper.chats", conformingTo: .data) }

// MARK: Putting chats in a project

extension ChatStore {
    /// The chats under the pointer, or all that are chosen when it is one of them.
    func drag(_ id: String) -> NSItemProvider {
        dragging = chosenRows.contains(id) ? dash.place.runs : chats([id])
        let p = NSItemProvider(); p.registerDataRepresentation(forTypeIdentifier: UTType.chats.identifier, visibility: .ownProcess) { done in done(Data(), nil); return nil }; return p
    }
    func dropped(into p: ChatProject?) -> Bool { let ids = dragging; dragging = []; guard !ids.isEmpty else { return false }; put(ids, into: p); return true }

    /// Shown in its new place at once, everywhere on this page. The helper's own figures take over when it has answered, and put everything back when it said no.
    func put(_ ids: Set<String>, into p: ChatProject?) {
        let f = movable(ids).filter { $0.project != p?.name }; guard canSort, !f.isEmpty else { return }
        let count = f.count; reads.note(project: p?.name, of: Set(f.map(\.id))); moved = .init(count: count, to: p?.name); draw()
        organise(["action": "put", "chats": .array(Self.chatIDs(f)), "into": .string(p?.id ?? "")]) { [self] done in moved = .init(count: count, to: p?.name, act: done?.act) }
    }
    /// An empty chip with the field in it. The project is made when its name is kept, and Escape makes nothing.
    static let newKey = "chats.project.new"
    /// The first one of all is named in the row of projects as well, which is there for that long.
    var isNaming: Bool { canSort && Renaming.shared.open == Self.newKey }
    func startProject(_ ids: Set<String>) { guard canSort else { return }; newWith = ids; Renaming.shared.open = Self.newKey }
    func make(_ name: String) async -> Bool {
        guard !name.isEmpty else { return true }; let f = movable(newWith ?? [])
        if dash.model.pretends("organise", ["action": "make", "name": .string(name)]) { return true }
        guard let d = await organised(["action": "make", "name": .string(name), "chats": .array(Self.chatIDs(f))]) else { return false }
        if !f.isEmpty { moved = .init(count: f.count, to: name, act: d.act) }; later { [self] in await againEverywhere() }; return true
    }
    /// A folder's name becomes a project with everything that ran in that folder.
    func adopt(_ p: ChatProject) { organise(["action": "change", "project": .string(p.id), "name": .string(p.name)]) { _ in } }
    /// Everything of the first is shown in the second from now on.
    func join(_ p: ChatProject, into o: ChatProject) {
        organise(["action": "join", "projects": .array([.string(p.id)]), "into": .string(o.id)]) { [self] d in
            moved = .init(count: 0, to: nil, act: d?.act, said: say("Chats.joined", Text.safe(p.name, max: 40), Text.safe(o.name, max: 40))); if query.only[.project] == p.name { only(.project, o.name) }
        }
    }
    func archive(_ p: ChatProject, _ on: Bool = true) {
        organise(["action": "archive", "project": .string(p.id), "archived": .bool(on)]) { [self] d in
            moved = on ? .init(count: 0, to: nil, act: d?.act, said: say("Chats.archived", Text.safe(p.name, max: 40))) : nil; if on, query.only[.project] == p.name { only(.project, nil) }
        }
    }
    /// The one asked for, or what the app gave it when the name is empty.
    func rename(chat id: String, to name: String) async -> Bool {
        guard let f = known(id), f.parent == nil else { return true }
        if dash.model.pretends("organise", ["action": "name", "kind": "chat", "id": .string(id), "name": .string(name)]) { named(f.run, name.isEmpty ? nil : name); return true }
        guard let d = await organised(["action": "name", "kind": "chat", "id": .string(f.chat ?? f.run), "name": .string(name)]) else { return false }
        named(f.run, name.isEmpty ? nil : name); moved = d.act.flatMap { a in name.isEmpty ? nil : .init(count: 0, to: nil, act: a, said: say("Chats.renamed", Text.safe(name, max: 60))) }
        if name.isEmpty { later { [self] in await againEverywhere() } }; return true
    }
    func undoMove() { guard let a = moved?.act else { return }; moved = nil; organise(["action": "undo", "id": .string(a)]) { _ in } }
    func rename(_ p: ChatProject, to name: String) async -> Bool {
        guard !name.isEmpty else { return true }
        if dash.model.pretends("organise", ["action": "change", "project": .string(p.id), "name": .string(name)]) { return true }
        guard await organised(["action": "change", "project": .string(p.id), "name": .string(name)]) != nil else { return false }
        reads.rename(project: p.name, to: name)
        if query.only[.project] == p.name { dash.narrow { $0.only[.project] = name } } else { draw() }
        later { [self] in await againEverywhere() }; return true
    }
    /// nil: it was not kept, and the foot of the page says why.
    private func organised(_ a: [String: JSONValue]) async -> OrganiseDone? {
        dash.actions.clear("project")
        do { let r = try await dash.model.ask("organise", a); return r.data.flatMap { try? Wire.decode(OrganiseDone.self, from: $0) } ?? OrganiseDone() } catch { dash.actions.say(AppModel.words(error), beside: "project"); return nil }
    }
    func colour(_ p: ChatProject, _ word: String) { organise(["action": "change", "project": .string(p.id), "colour": .string(word)]) { _ in } }

    private func movable(_ ids: Set<String>) -> [RunFact] { ids.compactMap { known($0) }.filter { $0.parent == nil } }
    private static func chatIDs(_ f: [RunFact]) -> [JSONValue] { f.map { .string($0.chat ?? $0.run) } }
    private func organise(_ a: [String: JSONValue], then done: @escaping @MainActor (OrganiseDone?) -> Void) {
        dash.actions.clear("project"); guard !dash.model.pretends("organise", a) else { return done(nil) }
        later { [self] in
            do {
                let r = try await dash.model.ask("organise", a), d = r.data.flatMap { try? Wire.decode(OrganiseDone.self, from: $0) }
                await againEverywhere(); done(d)
            } catch { moved = nil; dash.actions.say(AppModel.words(error), beside: "project"); await againEverywhere() }
        }
    }
    /// Every total that can have changed is asked for again: this page now, the others when they are opened.
    private func againEverywhere() async { reads.stale(); dash.reads.forgetUsage(); await read(); draw() }
}

// MARK: The row of projects

/// Which chips have room. The ones that do not are in the list behind the last one, so no chip is ever cut.
enum ChipRoom {
    static let gap: CGFloat = 6, name: CGFloat = 160, plus: CGFloat = 28, end: CGFloat = 20
    /// `ends`: the figure of a project gives its place to the button of its menu under the pointer.
    static func width(_ name: String, isOn: Bool = false, hasDot: Bool = true, tokens: String? = nil, isOpen: Bool = false) -> CGFloat {
        22 + (hasDot ? 9 + gap : 0) + field(min(Self.name, words(name, isOn)), isOpen) + (tokens.map { gap + max(end, ChartType.width($0)) } ?? 0)
    }
    /// The place of a name: while it is written it has room to write in.
    static func field(_ w: CGFloat, _ isOpen: Bool) -> CGFloat { isOpen ? min(180, max(96, w + 8)) : w }
    static func words(_ s: String, _ isOn: Bool = false) -> CGFloat { (s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: isOn ? .semibold : .medium)]).width.rounded(.up) + 1 }
    /// The first ones that fit, and always those in `keep`: the chosen one, and the one of the chat that is open. `more`: the room the last chip needs, when any is left out.
    static func shown(_ w: [CGFloat], keep: [Int] = [], room: CGFloat, more: CGFloat, always: Bool) -> [Int] {
        func fit(_ room: CGFloat, _ order: [Int]) -> [Int] { var x: CGFloat = 0, out: [Int] = []; for i in order { guard x + w[i] + gap <= room else { break }; x += w[i] + gap; out.append(i) }; return out }
        let all = Array(w.indices), first = fit(room - (always ? more + gap : 0), all); if first.count == all.count { return all }
        // In their own order, so a chip does not change its place when the chat beside it is opened.
        let left = room - more - gap, must = fit(left, keep.reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }), used = must.reduce(0) { $0 + w[$1] + gap }
        return (must + fit(left - used, all.filter { !must.contains($0) })).sorted()
    }
    /// How the row stands: with figures while two projects have room, else their names alone. The chats without a project have a chip only where every project has one.
    struct Row: Equatable { var shown: [Int], isShort: Bool, hasNone: Bool }
    /// `chip`, `lead`: the width of a project and of the first chip, whole or short.
    static func row(_ n: Int, keep: [Int], room: CGFloat, more: CGFloat, always: Bool, none: CGFloat?, needsNone: Bool, lead: (Bool) -> CGFloat, chip: (Int, Bool) -> CGFloat) -> Row {
        func at(_ isShort: Bool) -> Row {
            let w = (0..<n).map { chip($0, isShort) }, room = room - lead(isShort) - gap
            // Every project, and then the chats without one: the row is whole.
            if let none, shown(w, room: room - none - gap, more: more, always: always).count == n { return .init(shown: Array(0..<n), isShort: isShort, hasNone: true) }
            return .init(shown: shown(w, keep: keep, room: room - (needsNone ? (none ?? 0) + gap : 0), more: more, always: always || none != nil && !needsNone), isShort: isShort, hasNone: needsNone && none != nil)
        }
        let whole = at(false); if whole.shown.count >= min(2, n) { return whole }
        let short = at(true); return short.shown.count > whole.shown.count ? short : whole
    }
}
/// All, and the projects with the most use. The rest are one click away, and so are the chats in no project where not every project has room. A click shows its chats, and chats can be let go on it.
struct ProjectStrip: View {
    let store: DashStore, chats: ChatStore, width: CGFloat
    static let high: CGFloat = 38
    var body: some View {
        let chosen = store.place.chats.only[.project], all = chats.projects, mine = all.filter { !$0.isFolder }
        // The ones somebody made come first. The folders follow while there is room, because each of them can become one.
        let line = mine + all.filter(\.isFolder), isMaking = Renaming.shared.open == ChatStore.newKey
        let none = chats.noProject.map { ChipRoom.width(say("Chats.noProject"), isOn: chosen == ChatQuery.unknown, hasDot: false, tokens: OneProject.figure(chats.tokens(none: $0))) }
        let more = ChipRoom.width(say("Chats.more", all.count), hasDot: false) + 14, always = !chats.archived.isEmpty, open = chats.detail?.project ?? chats.group.flatMap { $0.projects.count == 1 ? $0.projects.first ?? nil : nil }
        let writes = line.firstIndex { $0.key == Renaming.shared.open }
        let row = ChipRoom.row(line.count, keep: [writes].compactMap(\.self) + [chosen, open].compactMap { n in n.flatMap { n in line.firstIndex { $0.name == n } } }, room: width - 2 * DashLook.edge - (chats.canSort ? (isMaking ? 150 : ChipRoom.plus) + ChipRoom.gap : 0), more: more, always: always, none: none, needsNone: chosen == ChatQuery.unknown,
                               lead: { ChipRoom.width(say($0 ? "Chats.allShort" : "Chats.allProjects"), isOn: chosen == nil, hasDot: false) }, chip: { i, s in ChipRoom.width(line[i].name, isOn: chosen == line[i].name, tokens: s ? nil : OneProject.figure(chats.tokens(of: line[i])), isOpen: i == writes) })
        let shown = row.shown, hasNone = row.hasNone, left = all.count - shown.count + (none != nil && !hasNone ? 1 : 0)
        // It lies on a line of its own height, so a row that is too long never makes the window wider.
        Color.clear.frame(height: Self.high).overlay(alignment: .leading) { HStack(spacing: ChipRoom.gap) {
            ProjectChip(name: say(row.isShort ? "Chats.allShort" : "Chats.allProjects"), isOn: chosen == nil) { chats.only(.project, nil) }
            ForEach(shown.map { line[$0] }) { p in OneProject(chats: chats, project: p, isOn: chosen == p.name, isShort: row.isShort) }
            if hasNone, let n = chats.noProject { NoProject(chats: chats, tokens: chats.tokens(none: n), isOn: chosen == ChatQuery.unknown) }
            if left > 0 || !chats.archived.isEmpty { MoreProjects(chats: chats, left: left, showsNone: none != nil && !hasNone, chosen: chosen, isOn: chosen.map { c in all.contains { $0.name == c } && !shown.contains { line[$0].name == c } } ?? false) }
            if chats.canSort { if isMaking { NewProject(chats: chats) } else { IconButton(say("Chats.newProjectName"), symbol: "plus") { chats.startProject([]) } } }
        }.padding(.horizontal, DashLook.edge) }
        .clipped().moves(Motion.quick, value: isMaking).geometryGroup()
    }
}
private struct OneProject: View {
    let chats: ChatStore, project: ChatProject, isOn: Bool, isShort: Bool
    @State private var isTarget = false
    /// What was shown before the last click. The second half of a double-click brings it back and opens the name.
    @State private var before: ChatQuery?
    static func figure(_ n: Int?) -> String? { n.map { $0 > 0 ? Figures.tokens($0) : ChatWords.dash } }
    var body: some View {
        let p = project
        ProjectChip(name: p.name, colour: chats.colour(of: p.name), tokens: isShort ? nil : chats.tokens(of: p), isOn: isOn, isTarget: isTarget, key: chats.canSort ? p.key : nil, keep: { await chats.rename(p, to: $0) }, unpress: { if let b = before { before = nil; chats.show(b) } }, menu: chats.canSort ? AnyView(ProjectMenu(chats: chats, project: p)) : nil) { before = chats.query; chats.only(.project, isOn ? nil : p.name) }
            .help(chats.canSort ? PanelWords.join([ChipRoom.words(p.name, isOn) > ChipRoom.name ? p.name : nil, say("Chats.dropHelp")]) : p.name)
            .onDrop(of: chats.canSort ? [.chats] : [], isTargeted: $isTarget) { _ in chats.dropped(into: p) }
            .contextMenu { if chats.canSort { ProjectMenu(chats: chats, project: p) } }
    }
}
/// What can be done with a project: on its chip, by the small arrow or a right click, and in the list of all of them.
struct ProjectMenu: View {
    let chats: ChatStore, project: ChatProject; var key: String?       // of the name that is open for writing where this menu is
    var body: some View {
        let p = project, others = chats.projects.filter { !$0.isFolder && $0.id != p.id }
        Button(say("Chats.rename")) { Renaming.shared.open = key ?? p.key }
        Picker(say("Chats.colour"), selection: Binding { p.tone ?? "" } set: { chats.colour(p, $0) }) { ForEach(ProjectInk.choices, id: \.self) { w in Label { Text(Self.word(w)) } icon: { Image(nsImage: Self.dot(w)) }.tag(w) } }
        if !others.isEmpty { Menu(say("Chats.joinWith")) { ForEach(others.prefix(40)) { o in Button(o.name) { chats.join(p, into: o) } } } }
        Divider()
        if p.isFolder { Button(say("Chats.makeProject")) { chats.adopt(p) } } else { Button(say("Chats.archive")) { chats.archive(p) } }
    }
    static func word(_ w: String) -> String {
        switch w { case "green": say("Chats.colour.green"); case "teal": say("Chats.colour.teal"); case "blue": say("Chats.colour.blue"); case "indigo": say("Chats.colour.indigo"); case "purple": say("Chats.colour.purple"); case "pink": say("Chats.colour.pink"); case "brown": say("Chats.colour.brown"); default: say("Chats.colour.yellow") }
    }
    /// A menu draws no shapes, only pictures.
    private static func dot(_ w: String) -> NSImage {
        let i = NSImage(size: .init(width: 12, height: 12), flipped: false) { r in NSColor(ProjectInk.chosen(w) ?? .gray).setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill(); return true }; i.isTemplate = false; return i
    }
}
private struct NoProject: View {
    let chats: ChatStore, tokens: Int?, isOn: Bool
    @State private var isTarget = false
    var body: some View {
        ProjectChip(name: say("Chats.noProject"), colour: nil, tokens: tokens, isOn: isOn, isTarget: isTarget) { chats.only(.project, isOn ? nil : ChatQuery.unknown) }
            .onDrop(of: chats.canSort ? [.chats] : [], isTargeted: $isTarget) { _ in chats.dropped(into: nil) }
    }
}
/// A chip that has no name yet.
private struct NewProject: View {
    let chats: ChatStore
    var body: some View {
        HStack(spacing: ChipRoom.gap) {
            Circle().strokeBorder(PanelLook.quiet, lineWidth: 1.5).frame(width: 9, height: 9)
            NameLabel(name: "", key: ChatStore.newKey, given: say("Chats.newProjectName"), keep: { await chats.make($0) }, isBare: true, closed: { chats.newWith = nil }).frame(width: 113)
        }
        .padding(.horizontal, 11).frame(height: 30).background { Capsule().fill(Color(nsColor: .textBackgroundColor)); Capsule().strokeBorder(.tint, lineWidth: 2) }
    }
}
private struct ProjectChip: View {
    let name: String; var colour: Color?, tokens: Int?; let isOn: Bool; var isTarget = false, key: String?, keep: ((String) async -> Bool)?, unpress: (() -> Void)?, menu: AnyView?
    let press: () -> Void
    @State private var isUnder = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    private func more(_ menu: AnyView, _ wants: Bool) -> some View {
        Menu { menu } label: { Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.primary).frame(width: 24, height: 24).background(.primary.opacity(0.09), in: .circle).contentShape(.circle) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel(PanelWords.join([name, ChatWords.moreActions]))
    }
    var body: some View {
        let isOpen = key != nil && Renaming.shared.open == key, room = min(ChipRoom.name, ChipRoom.words(name, isOn)), wants = menu != nil && isUnder && !isOpen
        HStack(spacing: ChipRoom.gap) {
            if let colour { Circle().fill(colour).frame(width: 9, height: 9).allowsHitTesting(false) }
            // The field has the width the name had, and room to write in when that was short.
            if let key { NameLabel(name: name, key: key, font: .system(size: 13, weight: isOn ? .semibold : .medium), keep: keep, press: press, isBare: true, unpress: unpress).frame(width: ChipRoom.field(room, isOpen), alignment: .leading) }
            else { Text(name).font(.system(size: 13, weight: isOn ? .semibold : .medium)).lineLimit(1).frame(width: room, alignment: .leading).allowsHitTesting(false) }
            if let tokens {
                CountingText(tokens > 0 ? Figures.tokens(tokens) : ChatWords.dash, value: Double(tokens)).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize().allowsHitTesting(false).opacity(wants ? 0 : 1).frame(minWidth: ChipRoom.end, alignment: .trailing)
                    .overlay(alignment: .trailing) {
                        if let menu {
                            more(menu, wants).offset(x: 6).opacity(wants ? 1 : 0).allowsHitTesting(wants)
                        }
                    }
            }
        }
        .padding(.horizontal, 11).frame(height: 30)
        // Without a figure the button of its menu comes over the end of the name.
        .overlay(alignment: .trailing) { if tokens == nil, let menu { more(menu, wants).background(Look.ground, in: .circle).opacity(wants ? 1 : 0).allowsHitTesting(wants).padding(.trailing, 4) } }
        .background {
            Button(action: press) { Capsule().fill(isOpen ? AnyShapeStyle(Color(nsColor: .textBackgroundColor)) : isOn ? AnyShapeStyle(.tint.opacity(scheme == .dark ? 0.26 : 0.14)) : AnyShapeStyle(.primary.opacity(isUnder ? 0.09 : 0.045))).contentShape(.capsule) }.buttonStyle(.plain).disabled(isOpen)
                .accessibilityLabel(PanelWords.join([name, tokens.map(PanelWords.tokens)])).accessibilityAddTraits(isOn ? .isSelected : [])
        }
        .overlay { Capsule().strokeBorder(.tint, lineWidth: 2).opacity(isTarget || isOpen ? 1 : 0).allowsHitTesting(false) }
        .overlay { Capsule().strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0), lineWidth: 1).allowsHitTesting(false) }
        .scaleEffect(isTarget ? 1.05 : 1).onHover { h in isUnder = h }.moves(Motion.quick, value: isTarget).moves(Motion.quick, value: isOn).moves(Motion.quick, value: wants)
    }
}

// MARK: Every project

/// The last chip: how many more there are, and all of them behind it. Chats that are held over it open it.
private struct MoreProjects: View {
    let chats: ChatStore, left: Int, showsNone: Bool, chosen: String?, isOn: Bool
    @State private var isOpen = false
    @State private var isTarget = false
    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 5) { Text(left > 0 ? say("Chats.more", left) : say("Chats.archivedOnes")).font(.system(size: 13, weight: .medium)).fixedSize(); Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)) }
                .foregroundStyle(PanelLook.quiet).padding(.horizontal, 11).frame(height: 30).background(.primary.opacity(isOpen || isTarget ? 0.1 : 0.045), in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(.plain).help(say("Chats.findProject"))
        .onDrop(of: chats.canSort ? [.chats] : [], isTargeted: $isTarget) { _ in false }
        .task(id: isTarget) { guard isTarget else { return }; try? await Task.sleep(for: .milliseconds(450)); if !Task.isCancelled { isOpen = true } }
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { AllProjects(chats: chats, chosen: chosen, showsNone: showsNone) { isOpen = false } }
    }
}
struct AllProjects: View {
    let chats: ChatStore, chosen: String?; var showsNone = false, close: () -> Void = {}
    @State private var search = ""
    @FocusState private var isFinding: Bool
    private func fits(_ p: ChatProject) -> Bool { let q = SearchText.folded(search.trimmingCharacters(in: .whitespaces)); return q.isEmpty || SearchText.folded(p.name).contains(q) }
    var body: some View {
        let mine = chats.projects.filter { !$0.isFolder && fits($0) }, folders = chats.projects.filter { $0.isFolder && fits($0) }, old = chats.archived.filter(fits), none = showsNone && chats.noProject != nil && search.isEmpty
        VStack(spacing: 0) {
            HStack(spacing: 7) { Image(systemName: Symbols.search).foregroundStyle(PanelLook.quiet).accessibilityHidden(true); TextField(say("Chats.findProject"), text: $search).textFieldStyle(.plain).accessibilityLabel(say("Chats.findProject")).focused($isFinding).onSubmit { if let p = (mine + folders).first { pick(p) } } }
                .padding(.horizontal, 10).frame(height: 30).background(.primary.opacity(0.06), in: .rect(cornerRadius: 8, style: .continuous)).padding(10)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(mine) { line($0) }
                    if none, let n = chats.noProject { AnyNone(chats: chats, tokens: chats.tokens(none: n) ?? 0, isOn: chosen == ChatQuery.unknown) { chats.only(.project, ChatQuery.unknown); close() } }
                    if !folders.isEmpty { heading(say("Chats.folders")).padding(.top, mine.isEmpty ? 0 : 8); ForEach(folders) { line($0) } }
                    if !old.isEmpty { heading(say("Chats.archivedOnes")).padding(.top, 8); ForEach(old) { line($0, isOld: true) } }
                    if mine.isEmpty, folders.isEmpty, old.isEmpty { Text(say("Chats.noneFound")).foregroundStyle(PanelLook.quiet).frame(maxWidth: .infinity).padding(.vertical, 24) }
                }
                .padding(8)
            }
            .frame(height: min(420, 28 * CGFloat((none ? 1 : 0) + mine.count + folders.count + old.count) + 29 * CGFloat((folders.isEmpty ? 0 : 1) + (old.isEmpty ? 0 : 1)) + (mine.isEmpty && folders.isEmpty && old.isEmpty ? 80 : 24)))
        }
        .frame(width: 330).onAppear { isFinding = true }
    }
    private func heading(_ s: String) -> some View { Text(s).font(ChartType.axis.weight(.semibold)).foregroundStyle(PanelLook.quiet).padding(.horizontal, 8).frame(height: 24).accessibilityAddTraits(.isHeader) }
    private func pick(_ p: ChatProject) { chats.only(.project, p.name); close() }
    private func line(_ p: ChatProject, isOld: Bool = false) -> some View { AnyProject(chats: chats, project: p, isOn: chosen == p.name, isOld: isOld, pick: { pick(p) }, close: close) }
}
private struct AnyProject: View {
    let chats: ChatStore, project: ChatProject, isOn: Bool, isOld: Bool, pick: () -> Void, close: () -> Void
    @State private var isUnder = false
    @State private var isTarget = false
    private var key: String { "chats.any." + project.id }
    var body: some View {
        let p = project
        HStack(spacing: 8) {
            Circle().fill(chats.colour(of: p.name)).opacity(isOld ? 0.5 : 1).frame(width: 9, height: 9).allowsHitTesting(false)
            NameLabel(name: p.name, key: key, font: .system(size: 13), keep: chats.canSort && !isOld ? { await chats.rename(p, to: $0) } : nil, press: pick, isSwitch: true).foregroundStyle(isOld ? PanelLook.quiet : .primary); Spacer(minLength: 8)
            if chats.canSort, isUnder, p.isFolder || isOld { Button(say(isOld ? "Chats.bringBack" : "Chats.makeProject")) { if isOld { chats.archive(p, false) } else { chats.adopt(p) } }.buttonStyle(.link).font(ChartType.small).fixedSize() }
            else { Text(p.tokens > 0 ? Figures.tokens(p.tokens) : ChatWords.dash).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize().allowsHitTesting(false) }
            if isOn { Image(systemName: Symbols.chosen).font(.system(size: 11, weight: .semibold)).foregroundStyle(.tint).allowsHitTesting(false) }
        }
        .padding(.horizontal, 8).frame(height: 28)
        .background { Button(action: pick) { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(isUnder ? 0.07 : 0)).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel(PanelWords.join([p.name, PanelWords.tokens(p.tokens)])).accessibilityAddTraits(isOn ? .isSelected : []) }
        .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.tint, lineWidth: 2).opacity(isTarget ? 1 : 0).allowsHitTesting(false) }
        .onHover { isUnder = $0 }.onDrop(of: chats.canSort && !isOld ? [.chats] : [], isTargeted: $isTarget) { _ in defer { close() }; return chats.dropped(into: p) }
        .contextMenu { if chats.canSort, !isOld { ProjectMenu(chats: chats, project: p, key: key) } }
    }
}
/// The chats that are in no project, where their chip has no room.
private struct AnyNone: View {
    let chats: ChatStore, tokens: Int, isOn: Bool, pick: () -> Void
    @State private var isUnder = false
    var body: some View {
        HStack(spacing: 8) {
            Circle().strokeBorder(PanelLook.quiet, lineWidth: 1.5).frame(width: 9, height: 9); Text(say("Chats.noProject")); Spacer(minLength: 8); Text(tokens > 0 ? Figures.tokens(tokens) : ChatWords.dash).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit()
            if isOn { Image(systemName: Symbols.chosen).font(.system(size: 11, weight: .semibold)).foregroundStyle(.tint) }
        }
        .allowsHitTesting(false).padding(.horizontal, 8).frame(height: 28)
        .background { Button(action: pick) { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(isUnder ? 0.07 : 0)).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel(say("Chats.noProject")).accessibilityAddTraits(isOn ? .isSelected : []) }
        .onHover { isUnder = $0 }.onDrop(of: chats.canSort ? [.chats] : [], isTargeted: nil) { _ in chats.dropped(into: nil) }
    }
}
/// The menu that puts chats in a project. In the table's menu, and on the name of the project in the detail.
struct ProjectChoices: View {
    let chats: ChatStore, ids: Set<String>, now: String?
    var body: some View {
        ForEach(chats.projects.filter { !$0.isFolder }.prefix(40)) { p in choice(p) }
        let folders = chats.projects.filter(\.isFolder).prefix(20)
        if !folders.isEmpty { Section(say("Chats.folders")) { ForEach(folders) { p in choice(p) } } }
        Divider()
        Button(say("Chats.newProject")) { chats.startProject(ids) }
        if now != nil || ids.count > 1 { Button(say("Chats.takeOut")) { chats.put(ids, into: nil) } }
    }
    private func choice(_ p: ChatProject) -> some View { Toggle(p.name, isOn: Binding { now == p.name } set: { _ in chats.put(ids, into: p) }) }
}
