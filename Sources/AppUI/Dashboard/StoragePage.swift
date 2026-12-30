import SwiftUI
import HelperCore

/// "All Macs" or one, wherever a page can show either.
struct MacPicker: View {
    let macs: [PanelPicture.Mac], mac: String?, all: String?, pick: (String?) -> Void
    var body: some View {
        if macs.count > 1 { Picker(DashWords.mac, selection: Binding(get: { mac ?? "" }, set: { pick($0.isEmpty ? nil : $0) })) { if let all { Text(all).tag("") }; ForEach(macs) { Text($0.title).tag($0.id) } }.labelsHidden().fixedSize() }
    }
}
/// Drives, one row each. Picking one opens how much space it had along the page's period, and picking it again closes that.
struct DrivesTile: View {
    let store: DashStore, title: String; var note: String?
    let drives: [StoragePicture.Drive], picture: StoragePicture; var places: [StoragePicture.Place] = []
    @State private var showsPlaces = false
    var body: some View {
        Tile(title, note: note) {
            VStack(spacing: 2) {
                ForEach(drives) { d in
                    if d.id != drives.first?.id { Divider() }
                    row(d, isChosen: d.id == picture.chosen?.id)
                    if d.id == picture.chosen?.id { graph.padding(.vertical, 8) }
                }
            }
            if !places.isEmpty {
                Divider()
                // Closed, unless one of them needs the owner.
                let isOpen = showsPlaces || places.contains { $0.level > .calm || $0.progress != nil }
                HStack { Disclosure(title: MacsWords.folders(places.count), isOpen: $showsPlaces); SmallLink(DashWords.openStorage) { store.openSettings("storage") } }
                if isOpen { VStack(spacing: 0) { ForEach(places) { s in if s.id != places.first?.id { Divider() }; PlaceRow(place: s) } } }
            }
        }
    }
    @ViewBuilder private var graph: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !store.macs.isLive { HStack { Spacer(minLength: 0); SpanPicker(span: store.place.span) { store.pick(span: $0) } } }
            if let space = picture.space { SpaceDay(space: space, cursor: store.driveCursor) }
            if picture.isPartial { TileNote(DashWords.partLeftOut) }
            if let e = picture.problem { PanelNoteLine(text: PanelWords.join([DashWords.graphFailed, e]), level: .fast) }
        }
    }
    private func row(_ d: StoragePicture.Drive, isChosen: Bool) -> some View {
        Button { store.pick(drive: isChosen ? nil : d.id) } label: {
            HStack(spacing: 12) {
                Image(symbol: d.symbol).font(.title2).foregroundStyle(PanelLook.quiet).frame(width: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) { Text(d.name).font(PanelLook.strong).lineLimit(1).truncationMode(.tail); Text(d.about).font(PanelLook.note).foregroundStyle(PanelLook.quiet) }.frame(maxWidth: .infinity, alignment: .leading)
                if let u = d.used { LimitBar(used: u / 100, colour: Hue.mac.solid, height: 6).frame(width: 90); Text(DashWords.percent(u)).monospacedDigit().frame(width: 40, alignment: .trailing) }
                VStack(alignment: .trailing, spacing: 1) { Text(MacsWords.freeOf(d.free)).foregroundStyle(d.used == nil ? .primary : PanelLook.quiet); if !d.note.isEmpty { Text(d.note).font(PanelLook.note).foregroundStyle(PanelLook.quiet).multilineTextAlignment(.trailing) } }.frame(minWidth: 150, idealWidth: 230, maxWidth: 260, alignment: .trailing)
            }
            .fixedSize(horizontal: false, vertical: true).foregroundStyle(d.isOld ? PanelLook.quiet : .primary).padding(.vertical, 6).padding(.horizontal, 8).background { RowGround(isChosen: isChosen, isUnder: false) }.contentShape(.rect)
        }
        .buttonStyle(.plain).padding(.horizontal, -8)
        .accessibilityElement(children: .ignore).accessibilityLabel(d.name).accessibilityValue(PanelWords.join([d.about, d.used.map(DashWords.percent), MacsWords.freeOf(d.free), d.note])).accessibilityHint(isChosen ? MacsWords.hidesSpace : MacsWords.showsSpace)
    }
}
/// How the free space went, what the person keeps free as a thin line, and what comes next as the answer. The table is one press away.
private struct SpaceDay: View {
    let space: DriveSpace, cursor: ChartCursor
    @State private var showsTable = false
    var body: some View {
        let l = DayLine(space: space), f = space.finding, at = cursor.at
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(at.map { l.value(at: $0).map { W.t("drive.free", ["gb": l.words($0)]) } ?? "\u{2013}" } ?? f.title).font(.system(size: 13, weight: .medium))
                    Text(at.map(l.time) ?? (space.keep > 0 ? W.t("drive.label.keep", ["gb": F.bytes(space.keep)]) : space.drive)).font(ChartType.small).foregroundStyle(PanelLook.quiet)
                }.monospacedDigit().fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if !showsTable, l.isEnough { ReplayButton(cursor: cursor) }
                if !l.runs.isEmpty { IconButton(W.t(showsTable ? "mac.showGraph" : "mac.showTable"), symbol: showsTable ? "chart.xyaxis.line" : "tablecells") { showsTable.toggle() } }
            }
            if showsTable { ReadingTable(rows: space.model.macRows).frame(height: 172) }
            else if l.isEnough { DayLineChart(line: l, name: W.t("drive.question"), cursor: cursor, id: "home.space") }
        }
    }
}
private struct PlaceRow: View {
    let place: StoragePicture.Place
    var body: some View {
        let s = place
        HStack(alignment: .top, spacing: 10) {
            if let v = s.provider { ProviderIcon(provider: v, size: 22) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) { Text(s.title).font(PanelLook.strong).lineLimit(1); Spacer(minLength: 8); Text(s.state).foregroundStyle(s.level > .calm ? PanelLook.text(s.level) : PanelLook.quiet).fixedSize() }
                Text(PanelWords.join([s.place, s.size])).font(PanelLook.note).foregroundStyle(PanelLook.quiet).lineLimit(1)
                if let v = s.progress { ProgressView(value: v).controlSize(.small).accessibilityLabel(s.state) }
                if !s.detail.isEmpty { Text(s.detail).font(PanelLook.note).foregroundStyle(s.level > .calm ? PanelLook.text(s.level) : PanelLook.quiet).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .padding(.vertical, 8).accessibilityElement(children: .combine)
    }
}
