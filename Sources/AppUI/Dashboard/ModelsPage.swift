import AppKit
import SwiftUI
import HelperCore

/// For the day a model changes: which instructions to look at again, what changed and when, and the makers' own notes. It only shows; nothing here edits a file.
struct ModelsPage: View {
    @Bindable var store: DashStore
    var body: some View {
        let p = store.models
        if p.phase == .down { PageNote(title: PanelWords.helperDown) }
        else if p.phase == .reading { if let e = p.problem { PageNote(title: DashWords.scanFailed, detail: e, button: DashWords.retry) { store.retry() } } else { PageNote(title: DashWords.scanning) } }
        else {
            // What will break comes first and only when there is something. Then what changed, and under it, closed, what was found in the person's own files.
            DashScroll(widest: .infinity) {
                if !p.findings(.breaks).isEmpty { ModelBreaks(picture: p) } else if p.counts.isEmpty, let e = p.problem { SideNote(PanelWords.join([DashWords.scanFailed, e])) }
                ModelChanges(picture: p)
                ModelRest(store: store, picture: p)
            }
        }
    }
}
/// What stops working with the new model, and one button that hands it to an agent.
private struct ModelBreaks: View {
    let picture: ModelsPicture
    @State private var problem: String?
    var body: some View {
        let p = picture, all = p.findings(.breaks)
        Card {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: Symbols.warning).foregroundStyle(.orange).accessibilityHidden(true)
                Text(DashWords.group(.breaks)).font(ChartType.answer).accessibilityAddTraits(.isHeader); Text(DashWords.toCheck(all.count)).foregroundStyle(PanelLook.quiet).monospacedDigit()
                Spacer(minLength: 8); AskFor(group: .breaks, all: all).buttonStyle(.borderedProminent)
            }
            if let e = problem ?? p.problem { SideNote(e) }
            VStack(spacing: 2) { ForEach(all) { f in FindingRow(finding: f) { problem = $0 } } }.padding(.horizontal, -8)
        }
    }
}
private struct AskFor: View {
    let group: ModelsPicture.Group, all: [ModelsPicture.Finding]
    var body: some View { CopyText(title: say("Dash.askToFix"), help: DashWords.copyFindingsHelp, text: DashWords.findingsRequest(DashWords.group(group), all.prefix(40).map { f in "\(f.path)\(f.line.map { ":\($0)" } ?? "")" })) }
}
/// The name of the file and what is wrong. Where it is and who says so come with a click.
private struct FindingRow: View {
    let finding: ModelsPicture.Finding, failed: (String?) -> Void
    @State private var isOpen = false
    var body: some View {
        let f = finding, name = f.path.split(separator: "/").last.map(String.init) ?? f.path
        VStack(alignment: .leading, spacing: 4) {
            ListRow(isTop: true, spoken: PanelWords.join([name, f.why, f.what])) { Motion.run(Motion.move) { isOpen.toggle() } } icon: { Image(systemName: Symbols.disclosure).font(.system(size: 10, weight: .semibold)).foregroundStyle(PanelLook.quiet).rotationEffect(.degrees(isOpen ? 90 : 0)) }
                name: { Text(name).font(.system(size: 13, weight: .medium)).lineLimit(1).allowsHitTesting(false) } under: { VStack(alignment: .leading, spacing: 2) { if !f.why.isEmpty { Text(f.why).font(.system(size: 13)).foregroundStyle(.primary).lineLimit(isOpen ? nil : 2) }; Text(f.what).font(.system(size: 12, design: .monospaced)).lineLimit(isOpen ? 6 : 1) }.fixedSize(horizontal: false, vertical: true) }
                end: { if f.line != nil { Text(f.place).font(ChartType.small).foregroundStyle(PanelLook.quiet) } }
            if isOpen {
                VStack(alignment: .leading, spacing: 4) {
                    Button { failed(FileOpener.open(f.path, line: f.line) ? nil : DashWords.fileGone) } label: { Text(f.path).lineLimit(1).truncationMode(.middle) }.buttonStyle(.link).help(FileOpener.help(f.line))
                    if let a = f.also { Text(a).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) }
                    if let m = f.maker { MakerLink(maker: m) }
                }
                .font(ChartType.small).padding(.leading, 42).padding(.trailing, 8).padding(.bottom, 8)
            }
        }
    }
}
struct MakerLink: View {
    let maker: ModelsPicture.Maker
    var body: some View { Link(destination: maker.url) { HStack(spacing: 3) { Text(maker.label).lineLimit(1); Image(systemName: Symbols.openElsewhere).imageScale(.small).accessibilityHidden(true) } }.font(PanelLook.note).foregroundStyle(Look.link).help(maker.url.absoluteString) }
}
/// What is new, on one line of time: the day at the left, and what changed on it beside its dot.
private struct ModelChanges: View {
    let picture: ModelsPicture
    @State private var width: CGFloat = 900
    var body: some View {
        let p = picture, day = min(180, max(ChartType.width("00 00") + 40, (p.days ?? []).map { ChartType.width($0.title) + 12 }.max() ?? 0))
        Card(DashWords.changedTitle, answer: p.days.map { DashWords.changes($0.reduce(0) { $0 + $1.changes.count }) }) {
            if let days = p.days {
                if days.isEmpty { SideNote(DashWords.noChanges) }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(days.enumerated()), id: \.element.id) { i, d in
                        HStack(alignment: .top, spacing: 14) {
                            Text(d.title).font(ChartType.small.weight(.medium)).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize(horizontal: false, vertical: true).frame(width: width < 560 ? 76 : day, alignment: .leading).padding(.top, 6).accessibilityAddTraits(.isHeader)
                            ZStack(alignment: .top) {
                                if days.count > 1 { Rectangle().fill(ChartInk.rest).frame(width: 1.5).frame(maxHeight: .infinity).padding(.top, i == 0 ? 14 : 0).frame(height: i == days.count - 1 ? 14 : nil) }
                                Circle().fill(ChartInk.aim).stroke(Look.ground, lineWidth: 2).frame(width: 9, height: 9).padding(.top, 9)
                            }
                            .frame(width: 11).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 0) { ForEach(d.changes) { row($0) } }.padding(.bottom, i == days.count - 1 ? 0 : 14)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if p.missing { Text(DashWords.changesMissing).font(ChartType.small).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) }
            } else { SideNote(DashWords.scanning) }
        } end: { Text(DashWords.changedNote).font(ChartType.small).foregroundStyle(PanelLook.quiet) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
    private func row(_ c: ModelsPicture.Change) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Group { if let v = c.provider { ProviderIcon(provider: v, size: 16) } else { Color.clear } }.frame(width: 16, height: 16).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            // On one line where it is whole there, else what changed stands under its name. Never cut.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 10) { Text(c.title).fixedSize(); Text(c.what).foregroundStyle(PanelLook.quiet).fixedSize() }
                VStack(alignment: .leading, spacing: 2) { Text(c.title).lineLimit(1); if !c.what.isEmpty { Text(c.what).foregroundStyle(PanelLook.quiet).lineLimit(3).fixedSize(horizontal: false, vertical: true) } }
            }
            Spacer(minLength: 8); Text(c.time).font(ChartType.small).foregroundStyle(PanelLook.quiet).monospacedDigit().fixedSize()
        }
        .padding(.vertical, 5).help(PanelWords.join([c.title, c.what])).accessibilityElement(children: .combine)
    }
}
/// What was found in the instruction files and what the makers say, all behind one row, with how many there are of each.
private struct ModelRest: View {
    let store: DashStore, picture: ModelsPicture
    @State private var isOpen = false
    @State private var open: Set<String> = []
    @State private var problem: String?
    var body: some View {
        let p = picture, n = Self.groups.reduce(0) { $0 + (p.counts[$1] ?? 0) } + p.notes.count + p.tools.count
        Card {
            ListRow(spoken: PanelWords.join([say("Chats.files"), say("Chats.notes", n)])) { Motion.run(Motion.move) { isOpen.toggle() } } icon: { Image(systemName: Symbols.disclosure).font(.system(size: 10, weight: .semibold)).foregroundStyle(PanelLook.quiet).rotationEffect(.degrees(isOpen ? 90 : 0)) }
                name: { Text(say("Chats.files")).font(.system(size: 13, weight: .semibold)).allowsHitTesting(false) } under: { EmptyView() } end: { Text(p.counts.isEmpty ? DashWords.scanning : say("Chats.notes", n)).foregroundStyle(PanelLook.quiet).monospacedDigit() }
                .padding(.horizontal, -8).onAppear { if p.group != .breaks, store.place.review != nil { isOpen = true; open.insert(p.group.rawValue) } }
            if isOpen { inside(p) }
        }
    }
    private static let groups = [ModelsPicture.Group.conflict, .stale, .info, .keep]
    @ViewBuilder private func inside(_ p: ModelsPicture) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Self.groups.filter { p.counts[$0] ?? 0 > 0 }) { g in
                    let all = p.findings(g)
                    // Safety rules are never part of a request to change something.
                    row(g.rawValue, DashWords.group(g), all.count, DashWords.groupNote(g), end: g == .keep || g == .info ? nil : AnyView(AskFor(group: g, all: all))) { ForEach(all) { f in FindingRow(finding: f) { problem = $0 } } }
                }
                if !p.notes.isEmpty { row("makers", DashWords.makers, p.notes.count) { ForEach(p.notes) { n in HStack(alignment: .top, spacing: 10) { ProviderIcon(provider: n.provider, size: 18); VStack(alignment: .leading, spacing: 2) { Text(n.why); if let m = n.maker { MakerLink(maker: m) } }.fixedSize(horizontal: false, vertical: true) }.padding(.vertical, 5).padding(.leading, 8) } } }
                if !p.tools.isEmpty { row("tools", DashWords.runThese, p.tools.count) { ForEach(p.tools) { t in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) { Text(t.text).font(.system(.body, design: .monospaced)).lineLimit(2).textSelection(.enabled); Spacer(minLength: 4); CopyText(title: DashWords.copy, help: DashWords.paste(t.provider.title), text: t.text) }
                        Text(PanelWords.join([DashWords.paste(t.provider.title), t.why])).font(PanelLook.note).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true); if let m = t.maker { MakerLink(maker: m) }
                    }
                    .padding(.vertical, 6).padding(.horizontal, 8)
                } } }
                if !p.macs.isEmpty { row("now", DashWords.setNow, nil) { ForEach(p.macs) { m in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack { Text(m.title); Spacer(minLength: 8); Text(m.since ?? DashWords.noRecord).lineLimit(1) }.font(PanelLook.note).foregroundStyle(PanelLook.quiet)
                        ForEach(m.settings) { s in HStack(spacing: 7) { if let pr = s.provider { ProviderIcon(provider: pr, size: 16) }; Text(s.value).lineLimit(1).truncationMode(.middle).textSelection(.enabled) } }
                    }
                    .padding(.vertical, 6).padding(.horizontal, 8).accessibilityElement(children: .combine)
                } } }
            }
            .padding(.horizontal, -8)
            if let problem { SideNote(problem) }
            VStack(alignment: .leading, spacing: 2) { Text(p.isScanning ? DashWords.scanning : p.readNote); if let u = p.unread { Text(u) } }.font(ChartType.small).foregroundStyle(PanelLook.quiet)
    }
    private func row(_ id: String, _ title: String, _ n: Int?, _ note: String? = nil, end: AnyView? = nil, @ViewBuilder _ inside: () -> some View) -> some View {
        let isOpen = open.contains(id)
        return VStack(alignment: .leading, spacing: 2) {
            ListRow(spoken: PanelWords.join([title, n.map(Figures.number)])) { Motion.run(Motion.move) { if isOpen { open.remove(id) } else { open.insert(id) } } } icon: { Image(systemName: Symbols.disclosure).font(.system(size: 10, weight: .semibold)).foregroundStyle(PanelLook.quiet).rotationEffect(.degrees(isOpen ? 90 : 0)) }
                name: { Text(title).font(.system(size: 13, weight: .medium)).allowsHitTesting(false) } under: { if isOpen, let note { Text(note) } } end: { if let n { Text(Figures.number(n)).foregroundStyle(PanelLook.quiet).monospacedDigit() } }
            if isOpen { VStack(alignment: .leading, spacing: 2) { inside(); if let end { end.padding(.leading, 8).padding(.vertical, 6) } }.padding(.leading, 24) }
        }
    }
}

/// Opens an instruction file, at its line when the owner has an editor that can be sent to one. Only text files, and only those in the home folder.
@MainActor enum FileOpener {
    private nonisolated static let kinds: Set = ["md", "mdc", "toml", "json", "jsonc", "rules", "txt", "yaml", "yml", "markdown"]
    private static let editors = [("vscode", "VS Code"), ("cursor", "Cursor"), ("zed", "Zed"), ("windsurf", "Windsurf")]
    static let editor: (scheme: String, name: String)? = editors.lazy.compactMap { s, n in URL(string: "\(s)://file").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) } != nil ? (s, n) : nil }.first
    static func help(_ line: Int?) -> String { line != nil && editor != nil ? DashWords.openAt(editor!.name) : DashWords.openFile(line) }

    /// nil when it is not a file this app should open.
    nonisolated static func file(_ shown: String, home: String = NSHomeDirectory()) -> URL? {
        let p = shown.hasPrefix("~/") ? home + shown.dropFirst(1) : shown, u = URL(filePath: p).resolvingSymlinksInPath(), top = URL(filePath: home).resolvingSymlinksInPath().path
        var isFolder: ObjCBool = false
        guard u.path.hasPrefix(top + "/"), FileManager.default.fileExists(atPath: u.path, isDirectory: &isFolder), !isFolder.boolValue, kinds.contains(u.pathExtension.lowercased()) || ["AGENTS", "CLAUDE"].contains(u.lastPathComponent) else { return nil }
        return u
    }
    nonisolated static func link(_ scheme: String, _ file: URL, _ line: Int) -> URL? { var c = URLComponents(); c.scheme = scheme; c.host = "file"; c.path = file.path + ":\(line)"; return c.url }
    static func open(_ shown: String, line: Int?) -> Bool {
        guard let f = file(shown) else { return false }
        if let line, let e = editor, let u = link(e.scheme, f, line) { return NSWorkspace.shared.open(u) }
        return NSWorkspace.shared.open(f)
    }
}
/// Chips one after another, on as many lines as they need.
struct Flow: Layout {
    var gap: CGFloat = 6
    private func plan(_ width: CGFloat, _ s: Subviews) -> ([CGPoint], CGSize) {
        var at: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, most: CGFloat = 0
        for v in s { let z = v.sizeThatFits(.unspecified); if x > 0, x + z.width > width { x = 0; y += line + gap; line = 0 }; at.append(.init(x: x, y: y)); x += z.width + gap; most = max(most, x - gap); line = max(line, z.height) }
        return (at, .init(width: most, height: y + line))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { plan(proposal.width ?? .infinity, subviews).1 }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) { for (p, v) in zip(plan(b.width, subviews).0, subviews) { v.place(at: .init(x: b.minX + p.x, y: b.minY + p.y), proposal: .unspecified) } }
}
