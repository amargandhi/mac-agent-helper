import SwiftUI
import HelperCore
import struct SwiftUI.Text

// The pages everybody sees: the other Macs, where copies go, what agents may do, and two switches.

/// What stands in the way of every page: the helper is away, or an answer could not be saved.
private struct SetupTrouble: View {
    let guide: SetupGuide, step: SetupStep?
    @Environment(SettingsStore.self) private var store
    var body: some View {
        if guide.canGoOn, store.isDown { SetupNote(SettingsWords.noHelperReply, level: .critical) }
        else if !guide.canGoOn, let p = store.reportProblem ?? store.configProblem {
            SetupNote(p.message, level: .fast)
            Button(SettingsWords.reloadChoices) { Task { await guide.load(store) } }.buttonStyle(.link)
        }
        else if guide.canGoOn, let p = store.reportProblem { SetupNote(p.message, level: .fast); Button(SettingsWords.reloadChoices) { Task { await store.reload(); guide.plan(store) } }.buttonStyle(.link) }
        if let f = step.flatMap({ guide.failed[$0] }) { SetupNote(Beside.sentences([f.message, f.fix]), level: .critical) }
    }
}
/// What an agent chose here, until the person changes it.
private struct AgentChose: View {
    let step: SetupStep, guide: SetupGuide
    @Environment(SettingsStore.self) private var store
    var body: some View { if !guide.draft.isChanged(step), let t = store.report.flatMap({ ChosenBy.words(step, $0) }) { SetupNote(t) } }
}

// MARK: 1. The other Macs
struct SetupMacs: View {
    let guide: SetupGuide
    @Environment(SettingsStore.self) private var store
    /// While the first reading is awaited. After half a minute it says it still waits, above the link that reads again.
    static func reading(isWaitingLong: Bool) -> String { isWaitingLong ? SetupWord.waitingHelper : SettingsWords.checkingHelper }
    var body: some View {
        let cards = store.links?.macs ?? [], noCard: (PeerSpec) -> Bool = { !SetupGuide.hasCard($0, cards) }      // a Mac with an iCloud card shows once, as its card
        let listed = store.peers.filter { p in noCard(p) && !guide.known.contains { $0.id == p.id } }, isAlone = guide.known.isEmpty && listed.isEmpty, looks = store.running.contains("discover")
        let ready = guide.canGoOn && store.knowsPeers && !store.isDown
        SetupPage(SetupSay.macs, isAlone && store.found != nil ? SetupSay.macsNone : guide.known.isEmpty ? (store.links != nil && cards.isEmpty ? LinkWords.none : SettingsWords.setupDiscovery) : SetupSay.macsTicked) {
            SetupTrouble(guide: guide, step: .macs)
            SetupCard {
                if let me = store.me { SetupRow(SettingsWords.mac(me.title), guide.taken == me.id ? SetupWord.taken : nil, level: .fast, naming: guide.naming(me.id, store)) { TickMark(isOn: true).opacity(0.4); MacIcon(me) } end: { Text(SetupWord.thisMac) }.help(MacPicture.name(me.modelCode) ?? "") }
                ForEach(listed) { p in SetupRow(SettingsWords.mac(p.title), guide.taken == p.id ? SetupWord.taken : nil, level: .fast, naming: guide.naming(p.id, store)) { TickMark(isOn: true).opacity(0.4); MacIcon(peer: p) } end: { Text(SettingsWords.installed) } }
                ForEach(guide.candidates(store)) { found($0) }
                SetupLinks()
            }
            SetupMacActions(guide: guide).disabled(!ready || looks)
            SetupNote(LinkWords.findOnNetwork)
            if !ready, !store.isDown, store.configProblem == nil, store.reportProblem == nil {
                SetupNote(Self.reading(isWaitingLong: guide.isWaitingLong), isBusy: true)
                // Half a minute and still no answer: the page says it waits, and the reading can be asked for now.
                if guide.isWaitingLong { Button(SettingsWords.reloadChoices) { Task { await guide.load(store) } }.buttonStyle(.link) }
            }
            if let f = store.problems["discover"] { SetupNote(Beside.sentences([f.message, f.fix]), level: .fast) }
            AgentChose(step: .macs, guide: guide)
        } foot: {
            FootButton(SettingsWords.findBySSH, isBusy: looks, busy: SettingsWords.looking) {
                Task { await guide.requestSSHSearch(store) }
            }.disabled(!ready).help(SettingsWords.findDetail)
            switch guide.move(store) {
            case .install(let n): FootButton(installs, isMain: true) { let g = guide, s = store; g.go(n); Task { await g.install(s) } }.disabled(!guide.canGoOn)
            case .next(let n): FootButton(isAlone || guide.wanted(store).isEmpty && !guide.isAgain ? SetupWord.onlyThisMac : SettingsWords.next, isMain: true) { guide.go(n) }.disabled(!guide.canGoOn)
            default: EmptyView()
            }
        }
        .onChange(of: store.config?.peers) { guide.plan(store) }
    }
    private var installs: String { let toInstall = guide.toInstall(store); return guide.others.runs.values.contains { !$0.isListed && !$0.isWaiting } && toInstall.allSatisfy { guide.others.runs[$0.id] != nil } ? SettingsWords.tryAgain : SetupSay.installOn(toInstall.count) }
    @ViewBuilder private func found(_ p: PeerSpec) -> some View {
        let run = guide.others.runs[p.id], isNow = guide.others.now == p.id, isOn = !guide.draft.unticked.contains(p.id), title = SettingsWords.mac(guide.title(p))
        let bad = run?.isWaiting == true ? nil : run?.problem(isRunning: isNow, other: true, mac: title)
        let note = guide.taken == p.id ? SetupWord.taken : run?.isWaiting == true && run?.isListed != true ? SetupWord.farSwitch(guide.title(p)) : bad.map { Beside.sentences([$0.message, $0.fix]) }
        let isOpen = run == nil || bad != nil, flip = { guide.change(.macs, store) { if isOn { $0.unticked.insert(p.id) } else { $0.unticked.remove(p.id) } } }
        SetupRow(title, note, level: bad != nil ? .critical : .fast, naming: guide.naming(p.id, store)) { TickMark(isOn: isOn).opacity(isOpen ? 1 : 0.4); MacIcon(peer: p) } end: {
            if run?.isListed == true { DoneMark(SettingsWords.installed) }
            else if isNow { HStack(spacing: 7) { if let r = run?.rows(other: true).last(where: { $0.state == .running }) { Text(SettingsWords.installing(r.row)).font(SetupLook.note) }; ProgressView().controlSize(.mini) } }
            else if run == nil, !guide.isQueued(p.id) { Text(store.newMacs?.contains { $0.id == p.id } == true ? SetupSay.macsFound : SettingsWords.addedByName) }
        }
        .pressed(isOpen ? flip : nil).modifier(KeyStop(shape: .rect(cornerRadius: SetupLook.corner).inset(by: 3), act: { if isOpen { flip() } })).help(MacLook.found(p))
        .accessibilityElement(children: .contain).accessibilityLabel(title).accessibilityValue(isOn ? SettingsWords.on : SettingsWords.off).accessibilityAction(.default) { if isOpen { flip() } }
    }
}

/// A separate sheet keeps the list of nearby Macs off the fixed-height question.
/// Opening this page or returning with Back must never start browsing.
struct SetupMacActions: View {
    let guide: SetupGuide
    @Environment(SettingsStore.self) private var store
    @State private var showsNearby = false
    @State private var showsName = false
    var body: some View {
        HStack(spacing: 10) {
            RowButton(SettingsWords.findNearbyMacs) { showsNearby = true }
                .buttonStyle(.borderedProminent).help(SettingsWords.nearbyDetail)
                .sheet(isPresented: $showsNearby, onDismiss: { guide.plan(store) }) { NearbyMacPicker(store: store) }
            RowButton(SettingsWords.addBySSH) { showsName = true }
                .popover(isPresented: $showsName) { SetupSSHName(guide: guide) }
        }
    }
}

/// Entering a name only selects a candidate. The separate Install button is still required.
private struct SetupSSHName: View {
    let guide: SetupGuide
    @Environment(SettingsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(SetupSay.noneSentence).fixedSize(horizontal: false, vertical: true)
            TextField(SettingsWords.sshName, text: $name, prompt: Text(SettingsWords.sshExample))
                .autocorrectionDisabled().onSubmit(add)
            if !name.isEmpty, let issue = guide.sshNameProblem(name, store) { SetupNote(issue, level: .fast) }
            HStack {
                Spacer()
                Button(SettingsWords.cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(SettingsWords.add, action: add).keyboardShortcut(.defaultAction).disabled(!canAdd)
            }
        }
        .padding(16).frame(width: 350)
    }
    private var canAdd: Bool { !store.isDown && store.knowsPeers && guide.sshNameProblem(name, store) == nil }
    private func add() {
        guard canAdd else { return }
        guide.add(name.trimmingCharacters(in: .whitespacesAndNewlines), store)
        dismiss()
    }
}

// MARK: 2. Where the copies go
struct SetupPlaces: View {
    let guide: SetupGuide
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let f = store.report.map { PlacesFacts(guide: guide, store: store, r: $0) }
        SetupPage(SetupSay.copies, f.flatMap(says)) {
            SetupTrouble(guide: guide, step: .history)
            if guide.canGoOn, let f {
                if !f.others.isEmpty { SetupChoices([.init(id: KeepShape.one, title: SetupSay.together), .init(id: .each, title: SetupWord.each)], chosen: f.shape) { f.pick($0) } }
                SetupCard {
                    if f.shape == .each, !f.others.isEmpty {
                        ForEach([f.r.mac] + f.others.map(\.id), id: \.self) { each($0, f) }
                    } else { PressRow(SetupRow(SetupWord.place) { } end: { Onward(text: f.spot.map { f.title($0) } ?? SettingsWords.notChosen) }) { guide.go(.side(.pick(f.others.isEmpty ? .mine : .all))) } }
                    Often(f: f)
                }
                notes(f)
                AgentChose(step: .history, guide: guide)
            }
        } foot: {
            if let p = guide.previous { FootButton(SettingsWords.back, key: .init("[")) { guide.go(p) } }
            FootButton(SetupSay.notYet) { f?.keepNothing(); guide.go(.ask(.access)) }.disabled(!guide.canGoOn)
            FootButton(f.map(button) ?? SettingsWords.next, isMain: true) { let to = guide.afterPlaces(store); if case .side(.pick) = to {} else { guide.takePlaces(store) }; guide.go(to) }.disabled(!guide.canGoOn || store.isDown)
        }
        .task(id: guide.canGoOn) { if guide.canGoOn { await guide.loadFar(store) } }
    }
    /// What the choice does, always said, so that nothing under it moves when another one is made.
    private func says(_ f: PlacesFacts) -> String? {
        if !f.others.isEmpty, f.shape == .one, f.shared.isEmpty { return SetupWord.noNAS }
        if !f.others.isEmpty { return f.shape == .each ? SetupSay.eachSays : SetupSay.togetherSays(f.others.count + 1, f.drive?.title ?? "NAS") }
        guard let s = f.spot else { return SetupWord.unchosen }
        return s.kind == .internal ? SetupSay.hereSays : SetupSay.driveSays(f.title(s))
    }
    /// The button says where the copies go. With no place that can take them it leads to the list.
    private func button(_ f: PlacesFacts) -> String {
        if f.isAway { return SettingsWords.next }
        guard f.isUsable, let s = f.spot else { return SettingsWords.chooseFolder }
        return f.shape == .each && !f.others.isEmpty ? SetupSay.saveEach : s.kind == .internal ? SetupSay.saveHere : SetupSay.save(f.title(s))
    }
    /// One Mac and its own place.
    @ViewBuilder private func each(_ id: String, _ f: PlacesFacts) -> some View {
        let mine = f.spot.map { f.title($0) } ?? SettingsWords.notChosen
        if id == f.r.mac { PressRow(SetupRow(SettingsWords.mac(f.myTitle)) { MacIcon(id, f.myTitle, code: store.me?.modelCode) } end: { Onward(text: mine) }, spoken: PanelWords.join([SetupWord.pick(f.myTitle), mine])) { guide.go(.side(.pick(.mine))) } }
        else if let p = f.others.first(where: { $0.id == id }) {
            let title = guide.title(p)
            if let there = f.theirs(p) { let place = there.spots.first { $0.value == there.place }.map { f.title($0, on: title) } ?? SettingsWords.notChosen; PressRow(SetupRow(SettingsWords.mac(title)) { MacIcon(peer: p) } end: { Onward(text: place) }, spoken: PanelWords.join([SetupWord.pick(title), place])) { guide.go(.side(.pick(.mac(id)))) } }
            else { SetupRow(SettingsWords.mac(title), guide.isComing(id) ? nil : SetupWord.unread(title)) { MacIcon(peer: p) } end: { if guide.isComing(id) { Text(SetupWord.folder(title)) } } }
        }
    }
    /// One thing at a time, the one to deal with first. Then what happens by itself.
    @ViewBuilder private func notes(_ f: PlacesFacts) -> some View {
        if f.isAway { SetupNote(SetupSay.gone, level: .fast) }
        else if f.isTooSmall { SetupNote(SetupWord.small, level: .fast) }
        else if let d = f.drive, !f.unreached.isEmpty { SetupNote(SetupWord.unreached(f.unreached.map(guide.title), d.title), level: .fast) }
        else if f.hours == 0 { SetupNote(SetupWord.everyAsked, level: .fast) }
        else if guide.installing != nil { SetupNote(SetupSay.macsBusy, isBusy: true) }
        else if let s = f.spot, s.kind != .internal { SetupNote(SetupSay.away) }
    }
}
/// How often, with six hours to begin with. The arrow keys change it too.
private struct Often: View {
    let f: PlacesFacts
    var body: some View {
        let now = f.hours, all = Choices.of([1, 6, 24, 0], and: now, SetupSay.often), set = { (h: Int) in f.change { $0.everyHours = Double(h) } }
        let step = { (by: Int) in if let i = all.firstIndex(where: { $0.0 == now }) { set(all[min(max(i + by, 0), all.count - 1)].0) } }
        SetupRow(SetupWord.every) { } end: {
            Picker(SetupWord.every, selection: Binding { now } set: { set($0) }) { ForEach(all, id: \.0) { h, t in Text(t).tag(h) } }.labelsHidden().pickerStyle(.menu).fixedSize().help(SetupWord.everyAway).accessibilityValue(all.first { $0.0 == now }?.1 ?? "")
        }
        .modifier(KeyStop(shape: .rect(cornerRadius: SetupLook.corner).inset(by: 3), isControl: true, act: { if let i = all.firstIndex(where: { $0.0 == now }) { set(all[(i + 1) % all.count].0) } }, move: step))
    }
}

// MARK: 3. What agents may do
struct SetupLevels: View {
    let guide: SetupGuide, finish: () -> Void
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let r = store.report, now = r.map(guide.draft.level)
        SetupPage(SetupSay.agents) {
            SetupTrouble(guide: guide, step: .access)
            if let r {
                if now == AgentAccess.today.rawValue { SetupCard { AccessCustom() } }
                SetupChoices(r.access.offered.map { l in .init(id: l.id, title: l.title, note: AgentAccess(rawValue: l.id).map { SetupSay.may($0, l.what) } ?? l.what) }, chosen: now) { id in guide.change(.access, store) { $0.level = id } }
                AgentChose(step: .access, guide: guide)
            }
        } foot: {
            FootButton(SettingsWords.back, key: .init("[")) { if let p = guide.previous { guide.go(p) } }
            if let n = guide.next { FootButton(SettingsWords.next, isMain: true) { guide.go(n) }.disabled(!guide.canGoOn) } else { DoneButton(guide: guide, finish: finish) }
        }
    }
}
private struct DoneButton: View {
    let guide: SetupGuide, finish: () -> Void
    @Environment(SettingsStore.self) private var store
    var body: some View { FootButton(SettingsWords.done, isMain: true, isBusy: guide.isSaving, busy: SettingsWords.savingSetup, action: finish).disabled(!guide.canGoOn || store.isDown) }
}

// MARK: 4. Two switches, and what happens now
struct SetupLast: View {
    let guide: SetupGuide, finish: () -> Void
    @Environment(SettingsStore.self) private var store
    var body: some View {
        SetupPage(SetupSay.last, SetupSay.lastSentence) {
            SetupTrouble(guide: guide, step: nil)
            SetupCard {
                flip(SetupSay.alerts, SetupSay.alertsNote, guide.wantsAlerts(store)) { v in guide.set(store) { $0.alerts = v } }
                flip(SetupSay.login, SetupSay.loginNote, guide.wantsLogin(store)) { v in guide.set(store) { $0.login = v } }
            }
            SetupPromise(guide: guide)
        } foot: {
            FootButton(SettingsWords.back, key: .init("[")) { if let p = guide.previous { guide.go(p) } }.disabled(guide.isSaving)
            DoneButton(guide: guide, finish: finish)
        }
    }
    private func flip(_ title: String, _ note: String, _ isOn: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        PressRow(SetupRow(title, note) { } end: { Toggle(title, isOn: .constant(isOn)).toggleStyle(.switch).labelsHidden().allowsHitTesting(false).accessibilityHidden(true) }, isOn: isOn) { set(!isOn) }
    }
}
/// What will happen after the last button, where and when, and which Macs still need something. Nobody leaves believing that a Mac saves when it does not.
struct SetupPromise: View {
    let guide: SetupGuide
    @Environment(SettingsStore.self) private var store
    struct Line: Equatable { var text: String, level = PanelPicture.Level.calm, isBusy = false }
    var body: some View {
        let all = Self.lines(guide, store, Date()), leads = Self.leads(all)
        VStack(spacing: 6) { ForEach(Array(all.enumerated()), id: \.offset) { _, l in SetupNote(l.text, level: l.level, isBusy: l.isBusy, leads: leads) } }.padding(.top, 4)
    }
    /// Calm sentences stand in the middle. With a mark among several of them they are a list, and a list has one edge.
    static func leads(_ all: [Line]) -> Bool { all.count > 1 && all.contains { $0.level != .calm || $0.isBusy } }
    static func lines(_ guide: SetupGuide, _ store: SettingsStore, _ now: Date) -> [Line] {
        var all: [Line] = []
        if let t = guide.promise(store, now) { all.append(.init(text: t)) }
        if let r = store.report {
            let f = PlacesFacts(guide: guide, store: store, r: r), keeps = guide.draft.isKeeping(r), asks = keeps ? f.willAsk.map(guide.title) : []
            if keeps, let d = f.drive, !f.unreached.isEmpty { all.append(.init(text: SetupWord.unreachedLast(f.unreached.map(guide.title), d.title), level: .fast)) }
            if !asks.isEmpty { all.append(.init(text: SetupWord.othersAsk(asks))) }
        }
        if let now = guide.installing { all.append(.init(text: SetupWord.going(guide.title(now)), isBusy: true)) }
        for p in guide.waitingForSwitch { all.append(.init(text: SetupWord.farSwitch(guide.title(p)), level: .fast)) }
        if !guide.withoutApp.isEmpty { all.append(.init(text: SetupWord.without(guide.withoutApp.map(guide.title)), level: .fast)) }
        return all
    }
}
