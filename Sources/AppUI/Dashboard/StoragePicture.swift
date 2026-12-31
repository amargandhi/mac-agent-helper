import Foundation
import HelperCore

/// The drives of one Mac against their minimums, the network drives every Mac shares, and where the working files are.
struct StoragePicture: Equatable {
    struct Drive: Equatable, Identifiable {
        var id: String, driveID: String, name: String, symbol: String, mac: String, macID: String, kind: String
        var free: String, note: String, level = PanelPicture.Level.calm      // note: how far above or below the minimum
        var isOld: Bool, about: String, keep = 0.0, used: Double?            // keep: GB the person wants free. used: 0...100, nil when the drive did not say how full it is
    }
    /// One tool's chats on one Mac.
    struct Place: Equatable, Identifiable { var id: String, provider: Provider?, title: String, place: String, detail: String, state: String, level: PanelPicture.Level, size: String, progress: Double? }
    var drives: [Drive] = [], shared: [Drive] = [], chosen: Drive?, space: DriveSpace?, places: [Place] = [], isGone = false, isPartial = false, problem: String?
    var all: [Drive] { shared + drives }

    static func series(_ d: Drive) -> String { "disk/\(d.macID)/\(d.driveID)" }

    init() {}
    /// `chosen` is the drive whose graph is open. None is until somebody picks one.
    @MainActor init(_ p: PanelFacts, mac m: MacSnapshot, chosen: String?, span: MacSpan, reads: DashReads, now: Date) {
        // The drive that is short comes first, else the order the Mac gave.
        let own = m.drives.filter { $0.kind != .network }.map { Self.drive($0, m, p, now) }; drives = own.filter { $0.level > .calm } + own.filter { $0.level <= .calm }
        shared = Self.shared(p, now)
        if let d = all.first(where: { $0.id == chosen }) {
            self.chosen = d
            let from = now.addingTimeInterval(-span.seconds)
            let track = reads.track(Self.series(d))
            var points = track?.window(from, now) ?? []
            // What the drive says now is the end of the line, so the chart and the row above it never disagree.
            if !d.isOld, let spare = p.fleet.macs.first(where: { $0.id == d.macID })?.drives.first(where: { $0.id == d.driveID })?.knownSpare { points.append(.init(at: now, value: Double(spare) / 1e9)) }
            var history = DriveSpace(drive: d.name, keep: d.keep, from: from, now: now, points: points, hold: 200)
            if !d.isOld, d.macID == m.id, d.driveID == m.drives.startupDisk?.id,
               let due = m.host?.readings?.diskFullAt, due > now, let spare = history.last, spare > 0 {
                history.falls = spare / due.timeIntervalSince(now)
            }
            space = history
            isPartial = track?.isPartial == true
            problem = reads.trackProblem
        }
        isGone = chosen != nil && self.chosen == nil
        places = (m.storage?.stores ?? []).map { Self.place($0, m, p, now) }
    }
    /// A drive on the network is one drive, whichever Macs have it open, and whatever name each Mac reached it by. The figures are from a Mac that replies, this one first.
    static func shared(_ p: PanelFacts, _ now: Date) -> [Drive] {
        var firsts: [DriveInfo] = []
        for m in p.fleet.macs { for d in m.drives where d.kind == .network && !firsts.contains(where: { DriveIdentity.sameShare($0, in: m.drives)?.id == d.id }) { firsts.append(d) } }
        return firsts.compactMap { first in
            let id = first.id, on = p.fleet.macs.compactMap { m in DriveIdentity.sameShare(first, in: m.drives).map { (mac: m, drive: $0) } }
            guard let best = on.first(where: { p.live($0.mac) && $0.drive.spaceKnown != false }) ?? on.max(by: { $0.mac.takenAt < $1.mac.takenAt }) else { return nil }
            var d = drive(best.drive, best.mac, p, now); d.id = "net|\(id)"
            if best.drive.label == nil, let l = on.compactMap(\.drive.label).first { d.name = Text.safe(l, max: 60) }
            d.about = PanelWords.join([d.kind, MacsWords.on(PanelWords.list(on.map { p.short($0.mac.id) })), DashWords.ofTotal(Figures.bytes(best.drive.totalBytes)), d.isOld ? PanelWords.lastRead(PanelWords.when(best.mac.takenAt, now: now)) : nil]); return d
        }
    }
    private static func drive(_ d: DriveInfo, _ m: MacSnapshot, _ p: PanelFacts, _ now: Date) -> Drive {
        let old = !p.live(m), isStart = m.drives.startupDisk?.id == d.id, spare = d.knownSpare, soon = isStart && !old ? m.host?.readings?.diskFullAt.flatMap { $0 > now ? $0.timeIntervalSince(now) : nil } : nil
        let kind = d.kind == .network ? DashWords.networkKind : d.kind == .external ? (d.medium == .ssd ? DashWords.ssdKind : d.medium == .hdd ? DashWords.hardDiskKind : DashWords.externalKind) : isStart ? DashWords.startupKind : DashWords.internalKind
        let note = spare.map { $0 < 0 ? DashWords.below(DashWords.size(-$0)) : soon.map { DashWords.drops(PanelWords.span($0)) } ?? DashWords.above(DashWords.size($0)) } ?? ""
        return .init(id: "\(m.id)|\(d.id)", driveID: d.id, name: Text.safe(d.label ?? d.name, max: 60), symbol: Symbols.drive(d), mac: p.short(m.id), macID: m.id, kind: kind,
                     free: d.knownFree.map(DashWords.size) ?? DashWords.unknown, note: note, level: old || spare == nil ? .old : spare! < 0 ? .critical : (soon ?? .infinity) < 7200 ? .fast : .calm, isOld: old,
                     about: PanelWords.join([kind, d.label != nil && d.label != d.name ? Text.safe(d.name, max: 60) : nil, d.purpose.map { Text.safe($0, max: 80) }, DashWords.ofTotal(Figures.bytes(d.totalBytes)), d.readOnly == true ? MacsWords.readOnly : nil, old ? PanelWords.lastRead(PanelWords.when(m.takenAt, now: now)) : nil]),
                     keep: d.knownFree.flatMap { f in d.knownSpare.map { max(0, Double(f - $0) / 1e9) } } ?? 0,
                     used: d.knownFree.flatMap { d.totalBytes > 0 ? min(100, max(0, 100 * (1 - Double($0) / Double(d.totalBytes)))) : nil })
    }
    private static func place(_ s: StoreStatus, _ m: MacSnapshot, _ p: PanelFacts, _ now: Date) -> Place {
        let root = s.rootID.flatMap { id in m.storage?.roots.first { $0.id == id } }, name = root.map { Text.safe($0.title, max: 40) }, old = !p.live(m)
        let (state, level): (String, PanelPicture.Level) = switch s.phase { case .original, .switched: (old ? PanelWords.lastRead(PanelWords.when(m.takenAt, now: now)) : DashWords.inUse, old ? .old : .calm); case .copying: (DashWords.moving, .calm); case .verifying: (DashWords.checking, .calm); case .away: (DashWords.away, .fast); case .needsAttention: (DashWords.needsReview, .fast) }
        let isMoving = s.phase == .copying || s.phase == .verifying
        return .init(id: "\(m.id)|\(s.id)", provider: s.spec.tool, title: Text.safe(s.spec.title, max: 40), place: name ?? DashWords.appFolder,
                     detail: PanelWords.join([s.message.isEmpty || (!isMoving && level == .calm) ? nil : Text.safe(s.message, max: 240), s.keptOriginal != nil && s.phase == .switched ? DashWords.originalKept : nil]),
                     state: state, level: level, size: !s.isUncounted ? PanelWords.join([Figures.bytes(s.bytes), DashWords.files(s.files)]) : DashWords.notCounted, progress: isMoving ? s.progress.map { min(1, max(0, $0)) } : nil)
    }
}
