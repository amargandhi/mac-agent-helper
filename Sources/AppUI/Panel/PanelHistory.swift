import SwiftUI
import HelperCore

extension PanelFacts {
    /// One line for every Mac that answers: how many chats today, how many agents work, and the oldest of their last saves. What is wrong comes before what is right, and what nobody knows is not called saved.
    func history(_ today: UsageReport?) -> PanelPicture.History {
        let chats = today.flatMap { r in Self.isToday(r, now) ? r.total.chats.flatMap { PanelWords.chatsToday($0, all: r.countedThroughEnd(now) && r.coverage.macs.allSatisfy { $0.filesLeft == 0 }) } : nil }
        let n = agents.count { $0.state == .working }, working = n > 0 ? PanelWords.workingCount(n) : nil
        let all = fleet.macs.filter(live).compactMap { m in m.backup.map { (mac: m, saved: $0) } }
        func line(_ s: String, _ l: PanelPicture.Level = .calm, _ detail: String? = nil, isOff: Bool = false) -> PanelPicture.History { .init(chats: down ? nil : chats, saved: s, level: l, detail: detail, isOff: isOff, working: working) }
        guard !all.isEmpty else { return line(PanelWords.savedUnknown, .old) }
        func said(_ x: (mac: MacSnapshot, saved: BackupStatus), _ words: String) -> String? {
            let words = Text.safe(words, max: 160); return words.isEmpty ? nil : fleet.macs.count > 1 ? PanelWords.join([short(x.mac.id), words]) : words
        }
        if let bad = all.first(where: { !$0.saved.isOff && Self.badBackup($0.mac) }) {
            let n = Self.notCopied(bad.saved)
            // How many and where, once.
            var h = n > 0 ? line(fleet.macs.count > 1 ? PanelWords.notSaved(n, on: short(bad.mac.id)) : PanelWords.notSaved(n), .fast, alert?.issue == .backup ? nil : bad.saved.sources.lazy.compactMap(\.error).first.map { Text.safe($0, max: 160) })
                : line(PanelWords.savingFailed, .fast, alert?.issue == .backup ? nil : said(bad, bad.saved.sources.lazy.compactMap(\.error).first ?? bad.saved.message))
            h.isCounted = has(.backup); return h
        }
        let kept = all.filter { !$0.saved.isOff && !$0.saved.isPaused }
        // Off because the first set-up was left before Finish: said, and a click goes on with it.
        if kept.isEmpty, setupLeft, !all.contains(where: { $0.saved.isPaused }) { var h = line(ChatWords.offSetupLeft, .fast, SettingsWords.resumeDetail, isOff: true); h.isSetupLeft = true; return h }
        guard !kept.isEmpty else { return all.contains { $0.saved.isPaused } ? line(PanelWords.savingPaused, .old, isOff: true) : line(PanelWords.notSaved, .old, isOff: true) }
        // Found in review: no figure here tells a first save from a later one (lastFinished is cleared when the place moves), so it says Saving now, as the Dashboard does.
        if kept.contains(where: \.saved.running) { return line(PanelWords.savingNow) }
        let waits = kept.first { $0.saved.health == .warning }, why = waits.flatMap { said($0, $0.saved.message) }
        guard let oldest = kept.map({ $0.saved.lastFinished ?? .distantPast }).min(), oldest > .distantPast else { return line(PanelWords.notSavedYet, waits == nil ? .old : .fast, why) }
        return line(kept.count < all.count ? PanelWords.savedOn(kept.count, of: all.count) : PanelWords.saved(PanelWords.when(oldest, now: now)), waits == nil ? .calm : .fast, why)
    }
    /// Yesterday's report is never called today's.
    static func isToday(_ r: UsageReport, _ now: Date) -> Bool { r.query.range == .today && r.zone == TimeZone.current.identifier && now >= r.from && Calendar.current.isDate(r.from, inSameDayAs: now) }
}

/// The day in one line: chats today and agents at work. A click opens History in the window. Saving has a word only when chats may be lost.
struct PanelHistoryRow: View {
    let store: PanelStore, history: PanelPicture.History, isSaid: Bool, isSecond: Bool      // the card at the top says or counts the same; or it speaks of something else, and only one thing calls at a time
    @Environment(\.panelSizes) private var sizes
    var body: some View {
        PanelRow(store: store, stop: .history) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    // A figure rolls into a figure. A word and a figure are two things: one goes, then the other stands there.
                    ZStack(alignment: .leading) { Text(history.line).font(PanelLook.rowName).monospacedDigit().contentTransition(history.isNamed ? .identity : .numericText()).lineLimit(1).id(history.isNamed).transition(.handOver) }.moves(value: history.line); Spacer(minLength: 0)
                    Image(systemName: Symbols.disclosure).font(.system(size: 10, weight: .semibold)).foregroundStyle(PanelLook.quiet)
                }
                if let t = history.trouble, !isSaid { Text(t).font(PanelLook.second).foregroundStyle(isSecond ? PanelLook.quiet : Look.warnText).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(.horizontal, PanelLook.pad).padding(.vertical, 4).frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
        }
        .accessibilityLabel(PanelWords.history).accessibilityValue(PanelWords.join([history.chats, history.working, history.trouble]))
    }
}
