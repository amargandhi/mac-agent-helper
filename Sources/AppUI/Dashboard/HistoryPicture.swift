import Foundation
import HelperCore

/// Which copy of the chats was last checked, and the messages somebody looked for.
struct HistoryPicture: Equatable {
    struct Copy: Equatable, Identifiable { var id: String, part: Part, title: String, mac: String, value: String, details: [String], level: PanelPicture.Level }
    struct Hit: Equatable, Identifiable { var id: String, title: String, text: String, under: String, isHere = false
        /// The chat it is in, as in `RunFact.id`. nil when an older helper did not say.
        var chat: String?, provider: Provider? }
    var phase = OverviewPicture.Phase.reading, macs: [PanelPicture.Mac] = [], mac = "", copies: [Copy] = [], silent: String?
    var own: OwnCopies?, ownProblem: String?, isSaved = false
    var hits: [Hit]?, hitsFor = "", isSearching = false, hitsNote: String?, isWhole = true, problem: String?

    init() {}
    @MainActor init(_ f: DashFacts?, hitsFor: String?, isSaved: Bool, mac: String?, reads: DashReads, now: Date) {
        guard let f else { return }
        let p = f.panel; phase = .ready; macs = p.fleet.macs.map(p.mac); self.mac = mac ?? p.fleet.me
        own = reads.copies?.value.map { OwnCopies($0, now: now) }; ownProblem = reads.copies?.problem
        // This Mac says more about its own copies than the picture of every Mac does.
        copies = p.fleet.macs.filter(p.live).flatMap { m in Self.copies(m, p, now).filter { own == nil || $0.id != "\(p.fleet.me)|backup" } }
        let quiet = p.fleet.macs.filter { !p.live($0) }.map { PanelWords.quote(p.title($0.id)) }; silent = quiet.isEmpty ? nil : DashWords.copiesUnknown(PanelWords.list(quiet))
        guard let hitsFor else { return }
        self.hitsFor = hitsFor; self.isSaved = isSaved
        if isSaved {
            let s = reads.saved; isSearching = s == nil; problem = s?.problem; isWhole = s?.value?.complete ?? true
            hits = s?.value?.items.map { x in
                .init(id: x.id, title: Text.safe(x.title, max: 120), text: x.snippet.map { PanelWords.quote(Text.safe($0, max: 400)) } ?? "",
                      under: PanelWords.join([DashFacts.tool(x.provider), p.title(x.mac), x.versions.count > 1 ? say("Count.versions", x.versions.count) : nil, x.here ? nil : DashWords.copyAway, x.lastAt.map { PanelWords.when($0, now: now) }]), isHere: x.here, chat: "\(x.mac)/\(x.chat)", provider: Provider(rawValue: x.provider))
            }
            hitsNote = s?.value?.note.map { Text.safe($0, max: 200) } ?? (!isWhole ? DashWords.savedPartial : (hits?.count ?? 0) >= DashReads.mostHits ? DashWords.firstHits(DashReads.mostHits) : hits?.isEmpty == true ? DashWords.notKept : nil)
            return
        }
        let h = reads.hits; isSearching = h == nil; problem = h?.problem; isWhole = !reads.isPartialSearch
        hits = h?.value?.filter { $0.kind != "drive" }.map { x in .init(id: x.id, title: Text.safe(x.title, max: 120), text: PanelWords.quote(Text.safe(x.snippet, max: 400)), under: PanelWords.join([p.title(x.mac), x.at.map { PanelWords.when($0, now: now) }]), chat: x.run.map { "\(x.mac)/\($0)" }) }
        hitsNote = !isWhole ? DashWords.searchPartial : (h?.value?.count ?? 0) >= DashReads.mostHits ? DashWords.firstHits(DashReads.mostHits) : hits?.isEmpty == true ? DashWords.searchedWhat : nil
    }
    /// Sync with each Mac, and each backup. An error is shown in full, in the words it came in.
    private static func copies(_ m: MacSnapshot, _ p: PanelFacts, _ now: Date) -> [Copy] {
        func when(_ d: Date) -> String { PanelWords.when(d, now: now) }
        var out: [Copy] = []; let mac = p.short(m.id)
        for s in m.sync?.perPeer ?? [] {
            let clash = s.conflicts > 0 ? DashWords.conflictsIn(s.conflicts) : nil, error = s.error.map { Text.safe($0, max: 300) }
            out.append(.init(id: "\(m.id)|sync/\(s.id)", part: .sync, title: DashWords.syncWith(p.title(s.id)), mac: mac, value: m.sync?.running == true ? PanelWords.syncing : s.lastSynced.map { DashWords.lastSynced(when($0)) } ?? PanelWords.notSynced, details: [error, clash].compactMap(\.self), level: error != nil && !s.reachable ? .old : error != nil || clash != nil ? .fast : s.lastSynced == nil ? .old : .calm))
        }
        if let b = m.backup, b.destination != nil || !b.sources.isEmpty {
            let bad = b.sources.filter { $0.error != nil || $0.oldestUnprotected != nil }, checked = b.sources.compactMap(\.verifiedTo).min()
            var d = bad.map { s in PanelWords.join([Text.safe(s.title, max: 40), DashWords.saved(s.saved, s.found), s.error.map { Text.safe($0, max: 200) } ?? s.oldestUnprotected.map { DashWords.notSaved(when($0)) }]) }
            if d.isEmpty, b.health == .warning || b.health == .problem { d = [Text.safe(b.message, max: 300)] }
            // Only a copy that was read back and matched counts as checked.
            if let checked, checked.timeIntervalSince1970 > 0 { d.append(DashWords.checkedTo(when(checked))) }
            out.append(.init(id: "\(m.id)|backup", part: .backups, title: b.destination.map { DashWords.backupTo(Text.safe(($0 as NSString).lastPathComponent, max: 40)) } ?? DashWords.backup, mac: mac, value: b.running ? DashWords.backingUp : b.lastFinished.map { DashWords.finished(when($0)) } ?? DashWords.noBackup, details: d, level: b.health == .problem ? .critical : b.health == .warning || !bad.isEmpty ? .fast : b.health == .unknown || b.lastFinished == nil ? .old : .calm))
        }
        return out
    }
}

/// This Mac's own copies of chats: are they on, are they paused, and since when has something not been copied.
struct OwnCopies: Equatable {
    struct Fact: Equatable, Identifiable { var id: String, value: String }
    struct Note: Equatable, Identifiable { var id: String { text }; var text: String, level: PanelPicture.Level }
    var state: String, symbol: String?, level: PanelPicture.Level, message: String, progress: Double?
    var facts: [Fact] = [], notes: [Note] = [], isOn: Bool, isPaused: Bool, canCopy: Bool, place: String?, size: String

    init(_ r: HistoryReport, now: Date) {
        func when(_ d: Date) -> String { PanelWords.when(d, now: now) }
        isOn = r.on; isPaused = r.on && r.paused; let isRunning = r.state == "running"
        // Off and paused are two things: off copies nothing until it is chosen, and paused carries on where it was.
        (state, symbol, level) = Self.words(!r.on ? "off" : r.paused ? "paused" : r.state)
        message = KeptSaid.words(Text.safe(r.message, max: 240)); canCopy = r.on && !r.paused && !isRunning && r.state != "no_place" && r.state != "moving"
        progress = isRunning ? r.progress.flatMap { p in p.of.flatMap { $0 > 0 ? min(1, max(0, Double(p.done) / Double($0))) : nil } } : nil
        place = r.place.map { Text.safe($0.title, max: 40) }
        size = r.counts.versions > 0 ? PanelWords.join([Figures.bytes(r.counts.bytes), say("Count.savedVersions", r.counts.versions)]) : DashWords.noneChecked
        if r.on || r.counts.versions > 0 {
            facts.append(.init(id: DashWords.lastChecked, value: r.lastChecked.map(when) ?? DashWords.notYetChecked))
            if r.on, !r.paused, let n = r.next { facts.append(.init(id: DashWords.nextCopy, value: when(n))) }
            if let p = r.place { facts.append(.init(id: DashWords.folder, value: PanelWords.join([place, p.connected == false ? DashWords.copyAway : p.connected == nil ? DashWords.unknown : nil]))) }
            facts.append(.init(id: DashWords.copies, value: size))
            let kept = r.kinds.filter(\.kept).reduce(into: [String]()) { a, k in let t = k.kind.words; if !a.contains(t) { a.append(t) } }; if !kept.isEmpty { facts.append(.init(id: DashWords.keeping, value: kept.joined(separator: ", "))) }
        }
        func note(_ t: String?, _ l: PanelPicture.Level) { if let t = t.map({ KeptSaid.words($0) }), !t.isEmpty, t != message, !notes.contains(where: { $0.text == t }) { notes.append(.init(text: t, level: l)) } }
        for p in r.problems { note(Text.safe(p.text, max: 240), .fast) }
        if let g = r.gap { let why = Text.safe(g.why, max: 200); note(g.to.map { DashWords.gap(when(g.from), when($0), why) } ?? DashWords.notCopiedSince(when(g.from), why), g.to == nil && r.on && !r.paused ? .fast : .calm) }
        if r.on, !r.paused, let w = r.waitingFor { note(Text.safe(w.text, max: 200), .calm) }
        if let j = r.job, !isRunning { if j.state == "interrupted" { note(DashWords.copyInterrupted(when(j.startedAt)), .fast) } else if j.state == "stopped" { note(DashWords.copyStopped(when(j.finishedAt ?? j.startedAt)), .calm) }; note(j.problem.map { Text.safe($0, max: 240) }, .fast) }
        if r.counts.waiting > 0 { note(DashWords.stagedHere(r.counts.waiting), .calm) }
        for l in r.leftOut { note(Text.safe(l.text, max: 200), .calm) }
        for t in r.originals?.tools ?? [] { note(t.text.map { Text.safe($0, max: 200) }, .calm) }; note(LevelWords.why(r.originals?.waitingFor), .calm)
        if let e = r.expiry, e.count > 0 { note(DashWords.expired(e.count, e.days), .calm) }
        note(r.earlier.map { Text.safe($0, max: 200) }, .calm); note(DashWords.notKept, .calm)
    }
}

extension OwnCopies {
    fileprivate static func words(_ state: String) -> (String, String?, PanelPicture.Level) {
        switch state {
        case "off": (DashWords.copiesOff, nil, .old); case "paused": (DashWords.copiesPaused, Symbols.paused, .old); case "no_place": (DashWords.noFolder, Symbols.warning, .fast)
        case "running": (DashWords.copyingNow, nil, .calm); case "waiting": (DashWords.copiesWait, nil, .old); case "checked": (DashWords.copiesChecked, Symbols.confirmed, .calm)
        case "incomplete": (DashWords.copiesIncomplete, Symbols.warning, .fast); case "moving": (DashWords.changingFolder, nil, .calm); default: (DashWords.unknown, Symbols.unknown, .old)
        }
    }
}

