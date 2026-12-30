import SwiftUI
import HelperCore

/// The agent apps, commands and Xcode of one Mac, and where they differ from the other Macs. A difference is a fact, not a fault.
struct ToolsPicture: Equatable {
    /// `mark` says what the other Macs have, only where that is something else.
    struct Row: Equatable, Identifiable { var id: String, title: String, version: String, detail: String, mark: String? }
    struct Group: Equatable, Identifiable { var id: String, title: String, rows: [Row] }
    struct Column: Equatable, Identifiable { var id: String, title: String }
    /// One thing on every Mac that was read, in the order of the columns.
    struct Difference: Equatable, Identifiable { var id: String, title: String, values: [String] }
    var groups: [Group] = [], isKnown = false, checkedAt: String?
    var columns: [Column] = [], differences: [Difference] = [], notRead: String?
    var canCompare: Bool { columns.count > 1 }

    init() {}
    init(_ p: PanelFacts, _ m: MacSnapshot) {
        // The system is a version too. It is only known of a Mac whose tools were read.
        let macs = p.fleet.macs.map { m -> MacSnapshot in var m = m; if m.tools != nil { m.tools!.append(.init(id: Self.system, title: MacsWords.system, version: Text.safe(m.osVersion, max: 40).replacingOccurrences(of: "macOS ", with: ""), kind: .developer)) }; return m }
        let read = macs.filter { $0.state == .live && $0.tools != nil }, silent = macs.filter { $0.state != .live || $0.tools == nil }
        columns = read.map { .init(id: $0.id, title: p.short($0.id)) }
        if !silent.isEmpty, !read.isEmpty { notRead = MacsWords.notRead(PanelWords.list(silent.map { p.short($0.id) })) }
        let all = ToolDifferences.compare(macs).sorted { (Self.order($0.id), $0.id) < (Self.order($1.id), $1.id) }
        differences = all.filter(\.isDifferent).map { d in .init(id: d.id, title: d.title, values: d.macs.filter { on in columns.contains { $0.id == on.mac } }.map { Self.words(d, $0) }) }
        guard let mine = macs.first(where: { $0.id == m.id }), mine.tools != nil else { return }
        isKnown = true; if m.state != .live { checkedAt = PanelWords.lastRead(PanelWords.when(m.takenAt, now: p.now)) }
        let rows = all.compactMap { d -> (String, Row)? in
            guard let me = d.macs.first(where: { $0.mac == m.id }), !me.versions.isEmpty else { return nil }
            // Macs with the same other version are named together. One that could not say is left out: it is not another version.
            var other: [(String, [String])] = []
            if d.isDifferent, me.state == .installed { for x in d.macs where x.mac != m.id && x.state != .unknown { let v = Self.words(d, x); if v == Self.words(d, me) { continue }; if let n = other.firstIndex(where: { $0.0 == v }) { other[n].1.append(p.short(x.mac)) } else { other.append((v, [p.short(x.mac)])) } } }
            return (d.kind, .init(id: d.id, title: d.title, version: me.state == .installed ? Self.words(d, me) : Self.last(me), detail: PanelWords.join([(me.versions + me.others).contains { $0.running == true } ? MacsWords.isOpen : nil, me.others.isEmpty ? nil : MacsWords.also(PanelWords.list(me.others.map { Text.safe($0.words, max: 40) }))]), mark: other.isEmpty ? nil : other.map { MacsWords.elsewhere($0, PanelWords.list($1)) }.joined(separator: ", ")))
        }
        groups = [("app", MacsWords.apps), ("command", MacsWords.commands), ("developer", MacsWords.developer)].compactMap { k, t in let r = rows.filter { $0.0 == k }.map(\.1); return r.isEmpty ? nil : .init(id: k, title: t, rows: r) }
    }
    private static let system = "macos"
    private static let place = Dictionary(uniqueKeysWithValues: (AgentTools.apps + AgentTools.commands + [(system, "")] + AgentTools.developer).enumerated().map { ($1.id, $0) })
    private static func order(_ id: String) -> Int { place[id] ?? 999 }
    private static func words(_ d: ToolDifference, _ m: ToolOnMac) -> String { switch m.state { case .installed: Text.safe(d.words(m), max: 60); case .missing: MacsWords.notInstalled; case .unknown: DashWords.unknown } }
    private static func last(_ m: ToolOnMac) -> String { PanelWords.list(m.versions.map { $0.isUnknown ? DashWords.unknown : Text.safe($0.words, max: 40) }) }
}

struct ToolsTile: View {
    @Bindable var store: DashStore; let picture: ToolsPicture, mac: String
    var body: some View {
        let p = picture, onlyDifferences = store.showsDifferences
        Tile(MacsWords.tools, note: p.canCompare ? (p.differences.isEmpty ? MacsWords.same : MacsWords.differs(p.differences.count)) : nil) {
            if onlyDifferences, p.canCompare { Differences(picture: p) }
            else if !p.isKnown { TileNote(MacsWords.toolsUnknown) }
            else { TileRow(least: 250, gap: 28) { ForEach(p.groups) { g in GroupColumn(group: g) } } }
            if let c = p.checkedAt, !onlyDifferences { Text(c).font(PanelLook.note).foregroundStyle(PanelLook.quiet) }
            if p.isKnown || onlyDifferences, let n = p.notRead { Text(n).font(PanelLook.note).foregroundStyle(PanelLook.quiet) }
        } end: {
            if p.canCompare { Picker(DashWords.show, selection: $store.showsDifferences) { Text(mac).tag(false); Text(MacsWords.differences).tag(true) }.pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small) }
        }
    }
}
private struct GroupColumn: View {
    let group: ToolsPicture.Group
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(group.title).font(PanelLook.note).foregroundStyle(PanelLook.quiet).accessibilityAddTraits(.isHeader)
            ForEach(group.rows) { r in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) { ToolIcon(id: r.id); Text(r.title).lineLimit(1).truncationMode(.middle).layoutPriority(1); Spacer(minLength: 6); Text(r.version).lineLimit(2).multilineTextAlignment(.trailing).textSelection(.enabled) }
                    if r.mark != nil || !r.detail.isEmpty { HStack(alignment: .firstTextBaseline, spacing: 8) { if let m = r.mark { HStack(alignment: .firstTextBaseline, spacing: 5) { Image(systemName: Symbols.differs).imageScale(.small).accessibilityHidden(true); Text(m) } }; Spacer(minLength: 0); if !r.detail.isEmpty { Text(r.detail).multilineTextAlignment(.trailing) } }.font(PanelLook.note).foregroundStyle(PanelLook.quiet).padding(.leading, 24) }
                }
                .fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
/// The icon of a tool that has one. Node or Swift are no product of an agent maker, and keep only the space.
private struct ToolIcon: View {
    let id: String
    var body: some View { Group { if let b = Brand.app(id) { BrandIcon(brand: b, size: 16) } else { Color.clear.frame(width: 16, height: 1) } }.alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }.accessibilityHidden(true) }
}
/// Only what is not the same everywhere, with a column for each Mac.
private struct Differences: View {
    let picture: ToolsPicture
    var body: some View {
        if picture.differences.isEmpty { TileNote(MacsWords.noDifferences) }
        else {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 20, verticalSpacing: 8) {
                GridRow {
                    Text(MacsWords.tool).font(PanelLook.note).foregroundStyle(PanelLook.quiet)
                    ForEach(picture.columns) { c in Text(c.title).font(PanelLook.strong).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
                }
                .accessibilityHidden(true)      // each row says its Macs
                ForEach(picture.differences) { d in
                    Divider()
                    GridRow {
                        HStack(alignment: .firstTextBaseline, spacing: 8) { ToolIcon(id: d.id); Text(d.title).lineLimit(1) }
                        ForEach(Array(d.values.enumerated()), id: \.offset) { _, v in Text(v).foregroundStyle(v == MacsWords.notInstalled || v == DashWords.unknown ? PanelLook.quiet : .primary).lineLimit(2).textSelection(.enabled) }
                    }
                    .accessibilityElement(children: .ignore).accessibilityLabel(d.title).accessibilityValue(PanelWords.join(zip(picture.columns, d.values).map { "\($0.title): \($1)" }))
                }
            }
        }
    }
}
