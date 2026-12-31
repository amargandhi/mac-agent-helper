import SwiftUI
import HelperCore

/// One line about saving: is it on, where to, when it was last checked, and what is missing.
struct SavingLine: Equatable {
    /// `setup`: the first set-up was left before Finish, which is why nothing is saved; it goes on where it was.
    enum Act: Equatable { case choose, save, resume, setup, none }
    var title: String, detail: String, level: PanelPicture.Level, symbol: String?, act = Act.none, progress: Double?

    /// Saving is on and cannot go on until somebody chooses a folder. Being off is a choice, and nothing is said about it.
    var needsYou = false, isOff = false

    /// `setupLeft`: the first set-up was left half-way on this Mac (SetupGuide.isLeft).
    init(_ r: HistoryReport?, problem: String?, now: Date, setupLeft: Bool = false) {
        guard let r else { title = ChatWords.savingUnknown; detail = problem ?? ""; level = .old; symbol = Symbols.unknown; return }
        let place = r.place.map { Text.safe($0.title, max: 40) }, missing = r.counts.uncopied > 0 ? ChatWords.missing(r.counts.uncopied) : nil
        // The chats go without saying. What else is kept beside them does not.
        let also = r.kinds.filter { $0.kept && !$0.kind.isChat }.reduce(into: [String]()) { a, k in if !a.contains(k.kind.words) { a.append(k.kind.words) } }
        let whole = PanelWords.sentence(place.map(ChatWords.to), also.isEmpty ? nil : "· " + ChatWords.also(also)) ?? ""
        level = .calm; detail = PanelWords.join([place.map(ChatWords.to), missing]); symbol = nil
        switch !r.on ? "off" : r.paused ? "paused" : r.state {
        case "off" where setupLeft: title = ChatWords.offSetupLeft; detail = SettingsWords.resumeDetail; level = .fast; symbol = Symbols.warning; act = .setup; isOff = true; needsYou = true
        case "off": title = ChatWords.notSaved; detail = ChatWords.notSavedDetail; level = .fast; symbol = Symbols.warning; act = .choose; isOff = true
        case "paused": title = ChatWords.savingPaused; symbol = Symbols.paused; level = .old; act = .resume
        case "no_place": title = ChatWords.noFolder; level = .fast; symbol = Symbols.warning; act = .choose; needsYou = true
        case "running": title = ChatWords.savingNow; progress = r.progress.flatMap { p in p.of.flatMap { $0 > 0 ? min(1, max(0, Double(p.done) / Double($0))) : nil } }; symbol = Part.sync.apple
        case "moving": title = ChatWords.moving
        case "waiting": title = ChatWords.waiting; detail = PanelWords.join([r.waitingFor.map { Text.safe($0.text, max: 120) }, missing]); level = .old; symbol = Symbols.paused; act = .save
        case "incomplete": title = ChatWords.partSaved; detail = PanelWords.join([missing, r.problems.first.map { Text.safe($0.text, max: 160) } ?? r.lastChecked.map { DashWords.lastChecked(PanelWords.when($0, now: now)) }]); level = .fast; symbol = Symbols.warning; act = .save
        case "checked": title = r.lastChecked.map { ChatWords.saved(PanelWords.when($0, now: now)) } ?? ChatWords.nothingSaved; detail = whole; symbol = r.lastChecked == nil ? nil : Symbols.confirmed; act = .save
        default: title = ChatWords.savingUnknown; detail = Text.safe(r.message, max: 160); level = .old; symbol = Symbols.unknown; act = .save
        }
    }
}
struct SavingStrip: View {
    let store: DashStore, line: SavingLine; var isPlain = false
    var body: some View {
        let l = line, isBusy = store.actions.busy.contains("copies")
        HStack(spacing: 8) {
            if let y = l.symbol { Image(systemName: y).foregroundStyle(l.level == .fast ? AnyShapeStyle(.orange) : AnyShapeStyle(PanelLook.quiet)).accessibilityHidden(true) }
            Text(l.title).font(PanelLook.strong).fixedSize()
            if let p = l.progress { ProgressView(value: p).frame(width: 110).controlSize(.small).accessibilityLabel(l.title) }
            Text(store.actions.problem["copies"] ?? l.detail).foregroundStyle(store.actions.problem["copies"] == nil ? PanelLook.quiet : Look.warnText).lineLimit(1).truncationMode(.tail).help(l.detail)
            Spacer(minLength: 8)
            if !isPlain { Button(ChatWords.details) { store.go(.saved) }.buttonStyle(.link).help(ChatWords.detailsHelp) }
            Group {
                switch l.act {
                case .choose: Button(ChatWords.chooseFolder) { store.openSettings("storage") }
                case .save: Button(ChatWords.saveNow) { store.copies(nil) }
                case .resume: Button(DashWords.resume) { store.copies("resume") }
                case .setup: Button(SettingsWords.resumeSetUp) { store.openSettings("setup") }
                case .none: EmptyView()
                }
            }
            .controlSize(.small).disabled(isBusy)
        }
        .accessibilityElement(children: .contain)
    }
}
/// Saving in a few words at the foot of the list, with the way to turn it on. Never an alarm.
struct SavingMark: View {
    let line: SavingLine, turnOn: () -> Void, open: () -> Void; var goOn: () -> Void = {}
    var body: some View {
        if line.act == .setup { HStack(spacing: 6) { Text(line.title).foregroundStyle(PanelLook.quiet).lineLimit(1); Button(SettingsWords.resumeSetUp, action: goOn).buttonStyle(.link) }.frame(height: 28) }
        else if line.isOff { HStack(spacing: 6) { Text(say("Helper.hist.off")).foregroundStyle(PanelLook.quiet).lineLimit(1); Button(say("Panel.turnOn"), action: turnOn).buttonStyle(.link) }.frame(height: 28) }
        else if !line.isOff, !line.needsYou {
            Button(action: open) { HStack(spacing: 5) { if let p = line.progress { ProgressView(value: p).progressViewStyle(.circular).controlSize(.mini) } else if let y = line.symbol, y != Symbols.warning { Image(systemName: y).imageScale(.small) }; Text(line.title).lineLimit(1) }.foregroundStyle(PanelLook.quiet).frame(height: 28).contentShape(.rect) }
                .buttonStyle(.plain).help(ChatWords.detailsHelp)
        }
    }
}
