import AppKit
import SwiftUI
import HelperCore
import struct SwiftUI.Text

// The pages that come only when they are needed, and the ways through macOS.

struct SetupAside: View {
    let guide: SetupGuide, side: SetupSide
    @Environment(SettingsStore.self) private var store
    @State private var name = ""
    var body: some View {
        switch side {
        case .net:
            SetupPage(SetupSay.netTitle, SetupSay.netSentence, small: true) { } foot: { back; FootButton(SettingsWords.next, isMain: true) { Task { await guide.find(store) } } }
        case .none:
            SetupPage(SetupSay.noneTitle, SetupSay.noneSentence, small: true) {
                SetupCard {
                    HStack(spacing: 10) {
                        TextField(SetupSay.noneField, text: $name).textFieldStyle(.plain).autocorrectionDisabled().onSubmit(add).accessibilityLabel(SetupSay.noneField)
                        RowButton(SettingsWords.add, action: add).buttonBorderShape(.capsule).disabled(guide.sshNameProblem(name, store) != nil)
                    }
                    .padding(.horizontal, SetupLook.pad).padding(.vertical, 8).frame(minHeight: SetupLook.row + 8)
                }
                if !name.isEmpty, let issue = guide.sshNameProblem(name, store) { SetupNote(issue, level: .fast) }
            } foot: { back; FootButton(SetupSay.again, isMain: name.isEmpty) { Task { await guide.find(store) } } }
        case .pick(let of): SetupPick(guide: guide, of: of)
        case .off:
            SetupPage(SetupSay.gone, SetupSay.goneSentence) { SetupNote(SetupSay.away) } foot: { back; FootButton(SetupSay.pickConnect, isMain: true) { NetworkDrive.connect(store) } }
        case .drive:
            SetupPage(SetupSay.drive, SetupSay.driveSentence) { } foot: { back; FootButton(SettingsWords.next, isMain: true, isBusy: guide.isOpening) { Task { await guide.open(store) } } }
        case .refused:
            SetupPage(SetupSay.refused, SetupSay.refusedSentence, small: true) { SwitchPicture(place: SetupSay.refusedPlace, plays: !store.model.isPreview) } foot: { back; FootButton(SetupSay.openSettings, isMain: true) { SystemSettings.open("com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders") } }
        }
    }
    private var back: some View { FootButton(SettingsWords.back, key: .init("[")) { if let p = guide.previous { guide.go(p) } } }
    private func add() { guard guide.sshNameProblem(name, store) == nil else { return }; guide.add(name, store); guide.go(.ask(.macs)) }
}
/// Where a network drive is connected: straight to the one another Mac of the person's uses, or Finder's list of what is on the network.
@MainActor enum NetworkDrive {
    /// Known from the other Macs and not connected here.
    static func missing(_ s: SettingsStore) -> URL? {
        let mine = Set((s.me?.drives ?? []).map { $0.id.lowercased() })
        return s.otherMacs.flatMap(\.drives).first { $0.kind == .network && $0.id.hasPrefix("net:") && !mine.contains($0.id.lowercased()) }.flatMap { d in d.id.dropFirst(4).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).flatMap { URL(string: "smb://" + $0) } }
    }
    static func connect(_ s: SettingsStore) { guard !s.model.isPreview else { return }; NSWorkspace.shared.open(missing(s) ?? URL(filePath: "/Network")) }
}
/// Every place there is, one for each drive, and the two ways to another one. A click chooses and goes back. With the arrow keys the choice only moves.
struct SetupPick: View {
    let guide: SetupGuide, of: SetupSide.PlaceFor
    @Environment(SettingsStore.self) private var store
    /// A folder that only one Mac can reach was chosen for all.
    @State private var refused = false
    var body: some View {
        SetupPage(SetupSay.pick, SetupSay.pickSentence, small: true) {
            if let r = store.report {
                let f = PlacesFacts(guide: guide, store: store, r: r), rows = places(f), now = chosen(f)
                if refused { SetupNote(SetupWord.only(f.myTitle), level: .fast) }
                if rows.isEmpty { SetupNote(SetupWord.noNAS, level: .fast) }
                else {
                    SetupChoices(rows.map { p in .init(id: p.spot.value, title: p.title, note: p.note, level: p.level, isShut: p.isShut) }, chosen: now) { v in Image(symbol: rows.first { $0.spot.value == v }?.spot.symbol ?? "folder").font(.system(size: 16)).foregroundStyle(PanelLook.quiet).frame(width: 24).accessibilityHidden(true) }
                        end: { v in if let free = rows.first(where: { $0.spot.value == v })?.free { Text(free).monospacedDigit() } } press: { v in take(v, f); guide.go(.ask(.history)) } pick: { take($0, f) }
                }
                if !isFar {
                    SetupCard {
                        PressRow(SetupRow(SetupSay.pickFolder, mark: { sign("folder") })) { choose(f) }
                        PressRow(SetupRow(SetupSay.pickConnect, mark: { sign(Symbols.networkDrive) })) { NetworkDrive.connect(store) }
                    }
                }
            }
        } foot: { FootButton(SettingsWords.done, isMain: true) { guide.go(.ask(.history)) } }
        .onExitCommand { guide.go(.ask(.history)) }
    }
    private func sign(_ s: String) -> some View { Image(symbol: s).font(.system(size: 16)).foregroundStyle(PanelLook.quiet).frame(width: 24).accessibilityHidden(true) }
    private var isFar: Bool { if case .mac = of { true } else { false } }
    private struct Place { var spot: Spot, title: String, note: String?, free: String?, level = PanelPicture.Level.calm, isShut = false }
    private func chosen(_ f: PlacesFacts) -> String? { if case .mac(let id) = of { f.others.first { $0.id == id }.flatMap(f.theirs)?.place } else { f.place } }
    private func places(_ f: PlacesFacts) -> [Place] {
        func place(_ s: Spot, need: Int64?, on mac: String?) -> Place {
            let small = s.isSmall(for: need), only = of == .all && s.kind != .network
            let note = only ? SetupWord.only(f.myTitle) : small || s.isReadOnly ? f.detail(s, need: need) ?? SetupWord.small : s.kind == .network ? SetupSay.pickNetwork : s.kind == .external ? mac == nil ? SetupSay.pickPlugged : nil : SetupSay.pickHere
            return Place(spot: s, title: f.title(s, on: mac), note: note, free: small ? nil : s.free.map { SettingsWords.free($0) }, level: small ? .fast : .calm, isShut: only || small || s.isReadOnly)
        }
        switch of {
        case .mine: return f.spots.map { place($0, need: f.need, on: nil) }
        case .all: return (f.shared + f.onlyHere).map { place($0, need: f.need, on: nil) }
        case .mac(let id): return f.others.first { $0.id == id }.flatMap { p in f.theirs(p).map { $0.spots.map { place($0, need: nil, on: guide.title(p)) } } } ?? []
        }
    }
    private func take(_ v: String, _ f: PlacesFacts) {
        refused = false
        switch of {
        case .mine: f.keep(at: v)
        case .all: f.change { $0.keeps = true; $0.shape = .one; $0.shared = v }
        case .mac(let id): f.change { $0.keeps = true; $0.shape = .each; if $0.place == nil { $0.place = f.place }; $0.far[id] = v }
        }
    }
    private func choose(_ f: PlacesFacts) {
        Task {
            guard let u = await FilePicker.folder(message: SettingsWords.chooseFolderMessage, prompt: SettingsWords.useFolder, startingAt: "/Volumes") else { return }
            let p = u.path(percentEncoded: false).trimmedSlash
            if of == .all { if f.share(p) { f.change { $0.keeps = true; $0.shape = .one }; guide.go(.ask(.history)) } else { refused = true } } else { f.keep(at: p); guide.go(.ask(.history)) }
        }
    }
}

/// macOS keeps the helper from starting until the person allows it. It goes on by itself.
struct SetupHeld: View {
    let close: () -> Void
    @Environment(SettingsStore.self) private var store
    var body: some View {
        SetupPage(SetupSay.switchTitle, SetupSay.switchSentence, small: true) { SwitchPicture(plays: !store.model.isPreview); SetupNote(SetupSay.switchWaits, isBusy: true) }
            foot: { FootButton(SettingsWords.later, action: close); FootButton(SetupSay.switchOpen, isMain: true) { SystemSettings.openLoginItems() } }
    }
}
/// The helper does not run, and nobody holds it back.
struct SetupDown: View {
    @Environment(SettingsStore.self) private var store
    @State private var actions: PanelActions?
    var body: some View {
        SetupPage(SettingsWords.helperStart, small: true) { if let p = actions?.problem["helper"] { SetupNote(p, level: .critical) } }
            foot: { FootButton(PanelWords.startHelper, isMain: true, isBusy: actions?.busy.contains("helper") == true) { let a = actions ?? PanelActions(model: store.model); actions = a; a.startHelper() } }
    }
}
/// Another of the person's Macs asked this one to save. One question and one answer, here, on its own screen.
struct SetupFar: View {
    let guide: SetupGuide
    @Environment(SettingsStore.self) private var store
    @State private var isBusy = false
    @State private var isShut = false
    var body: some View {
        let a = store.report?.waiting, place = FarAsked.place(a, store.report, store.me?.drives ?? [])
        let about = a.map(FarAsked.isAboutCopies) != false, mac = store.me?.title ?? store.report?.title ?? ""
        SetupPage(about ? SetupSay.far : SettingsWords.needsYouNow, !about ? nil : isShut ? SetupSay.refusedSentence : SetupSay.farSentence(place?.title ?? SetupWord.folderInside(mac)), small: true) {
            if let a {
                if isShut { SwitchPicture(place: SetupSay.refusedPlace, plays: !store.model.isPreview) }
                // Only the choices about copies are asked in these words. Anything else is shown as it is, each choice by itself.
                else if !about { AskedCard().frame(maxWidth: SetupLook.card) }
                else {
                    SetupCard {
                        if let place { SetupRow(SetupWord.place) { } end: { Text(place.title ?? SetupWord.folder(mac)) } }
                        if let h = a.fields.first(where: { $0.field == "history.every_h" })?.after?.double ?? store.report?.value("history.every_h")?.double { SetupRow(SetupWord.every) { } end: { Text(SetupSay.often(Int(h))) } }
                    }
                    if place.map({ $0.kind != .internal }) == true { SetupNote(SetupSay.away) }
                }
                if let p = store.problems[AskedCard.key] { SetupNote(p.code == .notMet ? SettingsWords.changedElsewhere : Beside.sentences([p.message, p.fix]), level: .critical) }
            }
        } foot: {
            if let a, about {
                FootButton(SetupSay.farNo) { Task { await store.answer(a, "decline") } }.disabled(isBusy)
                if isShut { FootButton(SetupSay.openSettings, isMain: true) { isShut = false; SystemSettings.open("com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders") } }
                else { FootButton(SetupSay.farYes, isMain: true, isBusy: isBusy || a.state == .saving) { yes(a, place) } }
            }
        }
    }
    /// Its own drive is opened first, because macOS asks at that moment. A no to macOS is not taken for a yes to saving.
    private func yes(_ a: SetupRequest, _ place: Spot?) {
        guard !isBusy else { return }; isBusy = true
        Task {
            defer { isBusy = false }
            if let place, place.kind != .internal, await store.reach(place.value) == .refused { isShut = true; return }
            await store.answer(a, "approve")
        }
    }
}
/// What the other Mac asked for, as this Mac knows it.
enum FarAsked {
    static func value(_ a: SetupRequest?, _ id: String) -> String? { (a?.fields.first { $0.field == id } ?? a?.same?.first { $0.field == id })?.after?.string }
    static func isAboutCopies(_ a: SetupRequest) -> Bool { a.fields.allSatisfy { ["history.on", "history.place", "history.every_h"].contains($0.field) } }
    static func place(_ a: SetupRequest?, _ r: SetupReport?, _ drives: [DriveInfo]) -> Spot? { (value(a, "history.place") ?? r?.value("history.place")?.string).flatMap { v in Spot.all(r, drives, also: v).first { $0.value == v } } }
}
/// The last words, under the last film.
struct SetupEnd: View {
    let keeps: Bool, isThere: Bool
    var body: some View { SetupPage(isThere ? SetupSay.inTheBar : keeps ? SetupSay.saving : SetupSay.notSaving) { } foot: { } .contentTransition(.opacity) }
}

/// Only when something is not finished: a choice that was not saved, or another Mac that needs something.
struct SetupUnfinished: View {
    let guide: SetupGuide, finish: () -> Void, close: () -> Void
    @Environment(SettingsStore.self) private var store
    var body: some View {
        if guide.isLeaving { leaving } else { done }
    }
    /// What the page says when closing was asked before Finish.
    static let leavingWords = (title: SetupWord.leftEarlyTitle, body: SetupWord.leftEarlyBody)
    /// Closing was asked before Finish: nothing is saved yet, the answers are kept, and the person can go back or still close.
    private var leaving: some View {
        SetupPage(Self.leavingWords.title, Self.leavingWords.body, small: true) { EmptyView() } foot: {
            FootButton(SettingsWords.done, action: close); FootButton(SettingsWords.resumeSetUp, isMain: true) { guide.goOn() }
        }
    }
    @ViewBuilder private var done: some View {
        let mac = Dictionary((guide.known + store.peers).map { ($0.id, $0) }) { $1 }, bad = !guide.failed.isEmpty || guide.endFailure != nil, lost = !guide.lost.isEmpty || guide.endFailure?.code == .unconfirmed
        SetupPage(lost ? SettingsWords.changeUnconfirmed : bad ? SettingsWords.setupPartly : SettingsWords.almostDone, SettingsWords.inSettings, small: true) {
            if guide.alertsOff {
                SetupCard {
                    SetupRow(SetupSay.alerts, store.system.alerts == .on ? nil : say("Notice.exception")) {
                        Image(systemName: "bell").foregroundStyle(PanelLook.quiet).frame(width: 24)
                    } end: {
                        if store.system.alerts == .on { DoneMark(SettingsWords.done) }
                        else { RowButton(SettingsWords.open) { SystemSettings.openAlertSettings() }.accessibilityLabel(SettingsWords.openNotifications) }
                    }
                }
            }
            if !guide.failed.isEmpty || !guide.warnings.isEmpty {
                SetupCard {
                    ForEach(SetupStep.allCases.filter { guide.saved.contains($0) || guide.failed[$0] != nil }) { s in
                        let f = guide.failed[s]
                        SetupRow(SettingsWords.short(s), guide.lost[s] != nil ? SettingsWords.changeUnconfirmed : f.map { Beside.sentences([$0.message, $0.fix]) } ?? guide.warnings[s], level: f != nil && guide.lost[s] == nil ? .critical : f != nil || guide.warnings[s] != nil ? .fast : .calm) { Image(symbol: SetupLook.symbol(s)).foregroundStyle(PanelLook.quiet).frame(width: 24) } end: { if f == nil { DoneMark(SettingsWords.savedMark) } }
                    }
                }
            }
            let ids = guide.known.map(\.id).filter { guide.others.runs[$0] != nil } + guide.asked.keys.filter { guide.others.runs[$0] == nil }.sorted()
            if !ids.isEmpty { SetupCard { ForEach(ids, id: \.self) { id in if let p = mac[id] { line(p) } } } }
            if let f = guide.endFailure { SetupNote(Beside.sentences([f.message, f.fix]), level: .critical) }
        } foot: {
            if bad { FootButton(SettingsWords.done, action: close); FootButton(guide.lost.isEmpty ? SettingsWords.tryAgain : SettingsWords.checkRequest, isMain: true, isBusy: guide.isSaving, busy: SettingsWords.savingSetup, action: finish) }
            else { FootButton(SettingsWords.done, isMain: true, action: close) }
        }
    }
    /// An installation can still be going when the questions are done, and each Mac has its own yes to give.
    private func line(_ p: PeerSpec) -> some View {
        let title = guide.title(p), run = guide.others.runs[p.id], isNow = guide.others.now == p.id, bad = run?.problem(isRunning: isNow, other: true, mac: SettingsWords.mac(title)), asked = guide.asked[p.id]
        let note = run?.isWaiting == true && run?.isListed != true ? SetupWord.farSwitch(title) : bad.map { Beside.sentences([$0.message, $0.fix]) } ?? asked.map { $0 ? SetupWord.farAsks(title) : SetupWord.farFailed(title) }
        return SetupRow(SettingsWords.mac(title), note, level: bad == nil ? .calm : .critical) { MacIcon(peer: p) } end: { if run?.isListed == true { DoneMark(SettingsWords.installed) } else if isNow { ProgressView().controlSize(.mini) } }
    }
}
