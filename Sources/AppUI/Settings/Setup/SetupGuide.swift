import SwiftUI
import HelperCore

/// Where the owner is in the set-up and what was changed so far. Kept when the window closes, saved only by Finish.
@MainActor @Observable final class SetupGuide {
    /// `side`: a page that is there only when it is needed. `far`: another Mac's app asks this one to save. `done`: something is left to say.
    enum Page: Hashable { case ask(SetupStep), last, side(SetupSide), agent, far, done }
    private(set) var page = Page.ask(.macs)
    /// The page with the two switches, notifications and the icon at login. The owner has not decided whether it stays: false takes it out, and nothing else has to change.
    nonisolated static let hasLast = true
    private(set) var isSaving = false
    private(set) var saved: [SetupStep] = []
    private(set) var failed: [SetupStep: Failure] = [:]
    private(set) var endFailure: Failure?
    private(set) var alertsOff = false
    private(set) var warnings: [SetupStep: String] = [:]      // saved, but the helper had something to add
    private(set) var endsWithAgent = false                    // Finish found something of an agent's still open
    private(set) var lost: [SetupStep: String] = [:]          // sent, and the answer never came: its request ID
    var draft = SetupDraft()
    let others: InstallGuide
    private(set) var known: [PeerSpec] = []      // kept once found, so a row stays when its Mac is added
    private(set) var steps = SetupStep.allCases
    /// Asks the other Macs, also after this window is closed.
    @ObservationIgnored let asks: FarAsks
    /// What the other Macs say of themselves, and what came of asking each.
    private(set) var farReports: [String: SetupReport] = [:]
    private(set) var asked: [String: Bool] = [:]
    /// A name that could not be taken, by Mac.
    private(set) var taken: String?
    private(set) var isAgain = false                          // this Mac has been set up before: every answer starts as the settings are now
    /// macOS was asked about the local network from here before, so that is not explained a second time.
    private(set) var hasSearched = false
    /// Drives the helper has opened since the window did.
    var opened: Set<String> = []
    /// The helper is opening the drive, and macOS may be asking the person.
    var isOpening = false
    @ObservationIgnored private var followed: Date?           // the agent's set-up that was already shown by itself
    @ObservationIgnored private var mac = ""
    /// A hide and return can both happen before SwiftUI next draws the window.
    private(set) var visit: UUID?
    @ObservationIgnored private var checkDriveOnReturn = false
    @ObservationIgnored var loadingChoices = false
    /// The first reading is asked again on the window's own ticks, further apart each time, until the helper has answered.
    @ObservationIgnored var firstReads = 0
    @ObservationIgnored var nextFirstRead = Date.distantPast
    @ObservationIgnored var firstReadSince: Date?
    /// The first reading has taken more than half a minute: the page says it still waits, and offers to read again.
    var isWaitingLong = false
    nonisolated static let longWait: TimeInterval = 30
    /// Seconds before the next try after `n` tries: 2, 4, 8, 16, then every 30.
    nonisolated static func firstReadPause(after n: Int) -> TimeInterval { min(longWait, pow(2, Double(max(1, n)))) }
    /// Only a person who reached the two switches can ask for them to be applied, including after Try Again.
    @ObservationIgnored private var pendingLast = false
    @ObservationIgnored private var savedQuestions = false
    @ObservationIgnored private var lastStep: SetupStep?
    @ObservationIgnored private let memory: UserDefaults?
    nonisolated private static let key = "setupDraft", searched = "setupSearched"
    /// Left half-way, so General, History and the saving lines offer to go on.
    nonisolated static var isUnfinished: Bool { isUnfinished(in: .standard) }
    nonisolated static func isUnfinished(in memory: UserDefaults) -> Bool { memory.data(forKey: key) != nil }
    /// Left half-way on a Mac whose set-up was never finished. `done`: the helper's setupDone, nil when not read.
    nonisolated static func isLeft(done: Bool?, in memory: UserDefaults = .standard) -> Bool { done != true && isUnfinished(in: memory) }
    /// The first set-up no longer opens by itself: it was done, or answers of it are kept and History and General offer to go on.
    nonisolated static func isFirstRunSettled(done: Bool, in memory: UserDefaults = .standard) -> Bool { done || isUnfinished(in: memory) }
    /// Escape or the close button was pressed with answers only Finish saves: the done page says they are not saved yet. The page it came from, to go back to.
    private(set) var isLeaving = false
    @ObservationIgnored private var leftFrom: Page?
    private struct Kept: Codable { var mac: String, step: SetupStep?, draft: SetupDraft, lost: [SetupStep: String] }

    init(memory: UserDefaults? = .standard, others: InstallGuide? = nil, asks: FarAsks? = nil) { self.memory = memory; self.others = others ?? InstallGuide(); self.asks = asks ?? (memory == .standard ? .shared : FarAsks(memory: memory)); hasSearched = memory?.bool(forKey: Self.searched) == true }
    /// For pictures.
    init(page: Page, draft: SetupDraft, saved: [SetupStep] = [], failed: [SetupStep: Failure] = [:], others: InstallGuide? = nil, known: [PeerSpec] = [], steps: [SetupStep] = SetupStep.allCases, isAgain: Bool = false, far: [String: SetupReport] = [:], asked: [String: Bool] = [:], isOpening: Bool = false) {
        self.isOpening = isOpening; memory = nil; asks = FarAsks(memory: nil); self.others = others ?? InstallGuide(); self.known = known; self.page = page; self.draft = draft; self.saved = saved; self.failed = failed; self.steps = steps; self.isAgain = isAgain; farReports = far; self.asked = asked; mac = "pro"
    }

    func sight(ordered: Bool, minimised: Bool, visible: Bool) {
        let seen = ordered && !minimised && visible
        if seen != (visit != nil) { visit = seen ? UUID() : nil }
    }

    /// Activation can precede uncovering Setup. Only retry a refused drive after returning to the app.
    func shouldRecheckDrive(activated: Bool) -> Bool {
        if activated { checkDriveOnReturn = page == .side(.refused) }
        guard visit != nil else { return false }
        defer { checkDriveOnReturn = false }
        return checkDriveOnReturn && page == .side(.refused)
    }

    /// Once, when the helper has answered: a set-up that was left goes on from the same question.
    func begin(_ s: SettingsStore) {
        guard mac.isEmpty else { return }
        guard let r = s.report, s.config != nil else { if !s.isDown, !s.model.isPreview { s.noteMissingRead() }; return }
        isWaitingLong = false; firstReadSince = nil
        mac = r.mac; isAgain = r.value("setup.done")?.bool == true
        if let d = memory?.data(forKey: Self.key), let k = try? JSONDecoder().decode(Kept.self, from: d), k.mac == mac {
            // Answers left behind before it was finished another way are not what is in force now. Only one that may still be on its way is looked up.
            if !isAgain || !k.lost.isEmpty { draft = k.draft; lost = k.lost; lastStep = k.step } else { memory?.removeObject(forKey: Self.key) }
        }
        plan(s)
        page = .ask(lastStep.flatMap { steps.contains($0) ? $0 : nil } ?? steps[0])
    }
    /// An agent that starts on this set-up is shown at work, once, unless the person has answers of their own here.
    func follow(_ s: SettingsStore) {
        let p = s.report?.progress, running = p.map { $0.finishedAt == nil && $0.stoppedAt == nil } == true
        guard canGoOn, !isSaving, !hasChanges, ![.agent, .far, .done].contains(page), let at = running ? p?.startedAt : s.report?.waiting?.at, at != followed else { return }
        followed = at; go(!running && s.report?.waiting?.from != nil ? .far : .agent)
    }
    /// What another Mac's app asked has had its answer. True: that was all there was to do here. After a no, this Mac's own questions are there again.
    func answered(_ was: SetupRequest?, _ now: SetupRequest?, _ s: SettingsStore) -> Bool {
        guard page == .agent || page == .far, was?.from != nil, now == nil else { return false }
        if s.field("setup.done")?.value?.bool == true { return true }
        go(.ask(steps[0])); return false
    }
    var canGoOn: Bool { !mac.isEmpty }
    /// A Mac added through the nearby picker is already on the list. A pending SSH name for it
    /// must not offer another installation. Keep the progress rows owned by this installer.
    func plan(_ s: SettingsStore) {
        let found = s.newMacs ?? []
        guard !known.isEmpty || !found.isEmpty else { return }
        let peers = s.config?.peers ?? []
        func listed(_ p: PeerSpec) -> Bool {
            peers.contains { other in
                other.id == p.id || (p.uuid?.isEmpty == false && p.uuid == other.uuid) || p.hosts.contains { other.hosts.contains($0) }
            }
        }
        func alreadyAdded(_ p: PeerSpec) -> Bool { others.now != p.id && !others.isDone(p.id) && listed(p) }
        if !peers.isEmpty, known.contains(where: { alreadyAdded($0) }) { known.removeAll { alreadyAdded($0) } }
        for p in found where !known.contains(where: { $0.id == p.id }) && !listed(p) { known.append(p) }
    }
    /// Only the explicit SSH search goes through the Remote Login route.
    func requestSSHSearch(_ s: SettingsStore) async {
        guard page == .ask(.macs), canGoOn, s.knowsPeers, !s.isDown, !s.running.contains("discover") else { return }
        if hasSearched { await find(s) } else { go(.side(.net)) }
    }
    /// Found from the first page: the page of Macs comes before the one with their places.
    func find(_ s: SettingsStore) async {
        hasSearched = true; memory?.set(true, forKey: Self.searched); let before = known.count
        if page != .ask(.macs) { go(.ask(.macs)) }
        await s.findMacs(); plan(s)
        // Nobody new: what the other Mac needs is said, and a Mac can be named.
        if page == .ask(.macs), known.count == before, s.problems["discover"] == nil { go(.side(.none)) }
    }
    /// A name can already be known under a different route. Only reselect a pending row.
    func sshNameProblem(_ name: String, _ s: SettingsStore) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard OpenAccount.isHost(n) else { return say("MacDiscovery.invalid") }
        if n == s.myID || s.peers.contains(where: { $0.id == n || $0.hosts.contains(n) }) { return say("MacDiscovery.listed") }
        return nil
    }
    /// A Mac by its SSH name, without a search.
    func add(_ name: String, _ s: SettingsStore) {
        guard sshNameProblem(name, s) == nil else { return }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = known.first(where: { $0.id == n || $0.hosts.contains(n) }) {
            draft.unticked.remove(existing.id)
        } else {
            known.append(PeerSpec(id: n, title: n, hosts: [n]))
            draft.unticked.remove(n)
        }
        plan(s)
    }
    /// A Mac with an iCloud card shows once, as its card, and is never installed on from here. Its hardware ID decides when it has one, else its name.
    static func hasCard(_ p: PeerSpec, _ cards: [LinkMac]) -> Bool {
        if let u = p.uuid, !u.isEmpty { return cards.contains { $0.id == u } }
        return cards.contains { $0.id == p.id || $0.macID == p.id }
    }
    /// The found Macs that stand as rows of their own: the rows, the count on the button and the install all come from this.
    func candidates(_ s: SettingsStore) -> [PeerSpec] { let cards = s.links?.macs ?? []; return known.filter { !Self.hasCard($0, cards) } }
    /// The ticked ones the app has not been installed on yet.
    func toInstall(_ s: SettingsStore) -> [PeerSpec] { candidates(s).filter { !draft.unticked.contains($0.id) && !others.isDone($0.id) && others.runs[$0.id]?.isWaiting != true } }

    // MARK: Names
    func title(_ p: PeerSpec) -> String { draft.names[p.id] ?? p.title }
    /// The name a Mac gave itself when it was found. An emptied field goes back to it.
    func given(_ id: String) -> String? { known.first { $0.id == id }?.title }
    /// The app's own name for a Mac, at any moment. One that has not got the app yet is told as soon as it answers.
    func rename(_ id: String, to name: String, first: String? = nil, _ s: SettingsStore) async -> Bool {
        let n = name.isEmpty ? first ?? given(id) ?? "" : HelperCore.Text.safe(name, max: 40); guard !n.isEmpty else { taken = nil; return true }
        let others = [(s.myID, s.me?.title ?? s.config?.macTitle ?? "")] + s.peers.map { ($0.id, $0.title) } + known.filter { k in !s.peers.contains { $0.id == k.id } }.map { ($0.id, title($0)) }
        guard !others.contains(where: { $0.0 != id && $0.1.lowercased() == n.lowercased() }) else { taken = id; return false }
        taken = nil
        guard id == s.myID || s.peers.contains(where: { $0.id == id }) else { draft.names[id] = n == given(id) ? nil : n; keep(); return true }
        guard await s.model.rename("mac", id, to: n) else { return false }
        draft.names[id] = nil; if !s.model.isPreview { await s.catchUp() }; keep(); return true
    }
    /// Puts the app on the ticked Macs, one after another, while the person goes on.
    func install(_ s: SettingsStore) async {
        asks.isInstalling = true; defer { asks.isInstalling = false }
        await others.install(on: toInstall(s), s, title: { [self] in title($0) }) { [self] id in await listed(id, s) }
    }
    /// That Mac answers now: it gets the name that was given meanwhile, and what was chosen for it.
    private func listed(_ id: String, _ s: SettingsStore) async {
        if let n = draft.names[id], await s.model.rename("mac", id, to: n) { draft.names[id] = nil; await s.catchUp() }
        plan(s); await loadFar(s, only: id); tell(await asks.look(s, only: id))
    }
    /// A Mac whose switch was still off is looked at again.
    func lookAgain(_ s: SettingsStore) async { await others.lookAgain(known, s, title: { [self] in title($0) }) { [self] id in await listed(id, s) } }

    /// The name in its place, open to a click, a pencil and Return.
    func naming(_ id: String, _ s: SettingsStore) -> Naming {
        Naming(key: "setup/mac/" + id, given: given(id)) { [weak self] n in await self?.rename(id, to: n, s) ?? false }
    }

    // MARK: The other Macs
    /// The Macs whose chats are part of this: on the list, or getting the app now. One where that failed is not.
    func wanted(_ s: SettingsStore) -> [PeerSpec] { s.peers + known.filter { p in !s.peers.contains { $0.id == p.id } && isComing(p.id) } }
    /// Being installed, waiting its turn, or waiting for its switch.
    func isComing(_ id: String) -> Bool { !others.isDone(id) && (others.now == id || isQueued(id) || others.runs[id]?.isWaiting == true || others.runs[id]?.isInstalled == true) }
    func isQueued(_ id: String) -> Bool { others.queue.contains(id) }
    /// Their places are theirs, so each is asked. One that does not reply has none here.
    func loadFar(_ s: SettingsStore, only: String? = nil) async {
        guard !s.model.isPreview else { return }
        for p in s.peers where only == nil && farReports[p.id] == nil || only == p.id {
            if let r = await FarAsks.report(p.id, s) { farReports[p.id] = r }
        }
    }
    /// Answers now. A report from earlier does not say that: a Mac can go away while the window is open.
    func isAwake(_ id: String, _ s: SettingsStore) -> Bool {
        guard !s.isDown, s.report != nil else { return false }
        if id == s.myID { return true }
        guard s.peers.contains(where: { $0.id == id }) else { return false }
        return s.model.fleet?.macs.first { $0.id == id }.map { $0.state == .live } ?? (farReports[id] != nil)
    }
    func drives(_ id: String, _ s: SettingsStore) -> [DriveInfo] { s.model.fleet?.macs.first { $0.id == id }?.drives ?? [] }
    /// The place as this Mac has it.
    func spot(_ s: SettingsStore) -> Spot? { s.report.flatMap { r in draft.place(r).flatMap { v in Spot.all(r, s.me?.drives ?? [], also: v).first { $0.value == v } } } }
    /// `as`: the answers as a page shows them, when they are not chosen yet.
    func far(_ id: String, _ s: SettingsStore, _ as: SetupDraft? = nil) -> FarPlace {
        guard let r = s.report else { return .unread }; let d = `as` ?? draft
        return d.far(id, r, there: farReports[id], spot: d.place(r).flatMap { v in Spot.all(r, s.me?.drives ?? [], also: v).first { $0.value == v } }, drives: drives(id, s))
    }
    /// What the page of places starts with, while nothing has been chosen on this Mac.
    func proposal(_ s: SettingsStore) -> Proposal? {
        guard let r = s.report, draft.keeps == nil, r.field("history.on")?.chosen != true else { return nil }
        return suggestion(s, r)
    }
    func suggestion(_ s: SettingsStore, _ r: SetupReport) -> Proposal? {
        SetupDraft.proposal(r, s.me?.drives ?? [], need: need(s), others: wanted(s).map { p in s.model.fleet?.macs.first { $0.id == p.id && $0.state == .live }?.drives })
    }
    private func tell(_ came: [String: Bool]) { asked.merge(came) { $1 } }
    /// What the other Macs are still to be asked, as it was finished here. Every one needs its own yes, on its own screen: that is the helper's rule, and this only asks.
    private func wish(_ s: SettingsStore, _ mine: SetupReport) -> FarWish {
        let all = wanted(s), new = all.filter { p in !s.peers.contains { $0.id == p.id } }.map { p in var q = p; q.title = title(p); return q }
        return FarWish(draft: draft.settled(mine), spot: spot(s), waits: Set(all.map(\.id)), adding: new, names: draft.names)
    }

    /// Every change to an answer goes through here.
    func change(_ s: SetupStep, _ store: SettingsStore, _ f: (inout SetupDraft) -> Void) {
        guard let r = store.report else { return }
        Motion.run(Motion.quick) { draft.noting(s, r); f(&draft) }
        saved.removeAll { $0 == s }; failed[s] = nil; lost[s] = nil; keep()      // a new answer is a new request
    }
    func go(_ to: Page) {
        if to != .done { isLeaving = false }
        guard to != page else { return }
        Motion.run(Motion.turn) { page = to }
        keep()
    }
    var next: Page? {
        switch page {
        case .ask(let s): steps.firstIndex(of: s).flatMap { $0 + 1 < steps.count ? .ask(steps[$0 + 1]) : Self.hasLast ? .last : nil }
        default: nil
        }
    }
    var previous: Page? {
        switch page {
        case .ask(let s): steps.firstIndex(of: s).flatMap { $0 > 0 ? .ask(steps[$0 - 1]) : nil }
        case .last: .ask(steps.last!)
        case .side(let s): .ask(s.step)
        case .agent: .ask(steps[0])
        case .far: nil
        case .done: SetupStep.allCases.first { failed[$0] != nil }.map { .ask($0) }      // to the question that needs another look
        }
    }
    var hasChanges: Bool { draft != SetupDraft() || !lost.isEmpty }
    /// Finish has saved the answers: closing now is the end of the set-up.
    var isFinished: Bool { savedQuestions }
    /// Closing loses nothing and hides nothing: no answers of a first set-up wait for Finish, or the person was already told. A set-up opened again keeps the settings as they are when it is left.
    nonisolated static func mayCloseQuietly(hasChanges: Bool, isFinished: Bool, isAgain: Bool = false, isTold: Bool = false) -> Bool { !hasChanges || isFinished || isAgain || isTold }
    /// Escape or the close button. True: the window may go. Else the done page says nothing is saved yet, and the window stays; the answers are kept either way.
    func leave() -> Bool {
        guard !Self.mayCloseQuietly(hasChanges: hasChanges, isFinished: isFinished, isAgain: isAgain, isTold: page == .done || isSaving || !canGoOn) else { return true }
        keep(); leftFrom = page; go(.done); isLeaving = true
        return false
    }
    /// From the not-saved page back to the question that was left.
    func goOn() { go(leftFrom ?? .ask(lastStep ?? steps[0])); leftFrom = nil }
    /// The switches of the last page. Nothing is asked of macOS until Done.
    func set(_ store: SettingsStore, _ f: (inout SetupDraft) -> Void) { Motion.run(Motion.flip) { f(&draft) }; keep() }
    /// Never after Finish: what was saved is not a change any more. Nor when set-up was only opened again: leaving it half-way keeps the settings as they are.
    func keep() {
        guard !isAgain || !lost.isEmpty else { memory?.removeObject(forKey: Self.key); return }
        guard page != .done || !failed.isEmpty, let memory, canGoOn else { return }
        if let s = page.step { lastStep = s }
        memory.set(try? JSONEncoder().encode(Kept(mac: mac, step: lastStep, draft: draft, lost: lost)), forKey: Self.key)
    }

    /// One question at a time, so one that fails does not hold the others up. Only what was changed is sent, and what was saved is dropped.
    /// True when everything is saved and there is nothing left to say.
    @discardableResult func finish(_ s: SettingsStore) async -> Bool {
        guard !isSaving, canGoOn else { return false }
        isSaving = true; endFailure = nil; defer { isSaving = false }
        if page == .last { pendingLast = Self.hasLast && (!isAgain || draft.alerts != nil || draft.login != nil) }
        await s.reload()      // as it is now: something else may have changed it, or a lost answer may have been saved after all
        guard s.report != nil, s.config != nil, !s.isDown else { endFailure = s.configProblem ?? Failure(.appDown, SettingsWords.noHelperReply); go(.done); return false }
        if page == .agent { SetupStep.allCases.forEach { draft.drop($0) }; lost = [:]; failed = [:] }      // the agent's set-up is finished, not answers left behind on the other route
        // Every question is checked before the first one is sent, and the one that needs another look is shown.
        let wrong = SetupStep.allCases.filter { step in
            guard lost[step] == nil, let why = draft.problem(step, s.report!) else { return false }
            if why == SettingsWords.changedElsewhere { draft.drop(step) }; failed[step] = Failure(.notMet, why); return true      // the question shows what is true now
        }
        if let first = wrong.first { go(.ask(first)); plan(s); return false }
        var hopes: FarWish?
        // The other Macs are asked only when something about the copies was changed here.
        if draft.isChanged(.history), draft.isKeeping(s.report!) { await loadFar(s); hopes = wish(s, s.report!) } else if draft.isChanged(.history) { asks.keep(nil) }
        var seen = s.unchanged
        for step in SetupStep.allCases { await send(step, s, &seen) }
        // What an agent asks for, or could not do, is still open. Finishing would clear that, so it is shown first.
        if failed.isEmpty, page != .agent, s.report?.waiting != nil || s.report?.progress?.failed?.isEmpty == false { endsWithAgent = true; go(.agent); return false }
        // Finished before, and nothing was changed now: then nothing is sent at all.
        let isSame = isAgain && saved.isEmpty && page != .agent && s.field("setup.done")?.value?.bool == true
        if failed.isEmpty, !savedQuestions {
            do {
                if !isSame { _ = try await s.ask("setup-set", ["action": "done"]) }
                savedQuestions = true
                memory?.removeObject(forKey: Self.key); lastStep = nil
            } catch { endFailure = SettingsStore.failure(error) }
        }
        await s.reload()
        if failed.isEmpty, endFailure == nil, let hopes { asks.keep(hopes); asked = [:]; tell(await asks.look(s)) }
        if failed.isEmpty, endFailure == nil { await setLast(s) }
        if failed.isEmpty, endFailure == nil, !alertsOff, warnings.isEmpty, others.isQuiet, !asked.values.contains(false) { return true }
        go(.done); keep(); return false
    }
    /// Each answer counts only for the settings as they were read. When something changed meanwhile it is read and checked again, so a level that was lowered is never raised again.
    private func send(_ step: SetupStep, _ s: SettingsStore, _ seen: inout [String: JSONValue]) async {
        for isAgain in [false, true] {
            guard let r = s.report else { return }
            let v = draft.values(step, r)
            if v.isEmpty { if draft.isChanged(step), failed[step] != nil || lost[step] != nil { settle(step) } else { failed[step] = nil; lost[step] = nil; draft.drop(step) }; return }
            if let id = lost[step] { return await look(step, id, s) }      // never sent twice before the first one is looked up
            if isAgain, let why = draft.problem(step, r) { if why == SettingsWords.changedElsewhere { draft.drop(step) }; failed[step] = Failure(.notMet, why); return }
            do {
                let a = try await s.ask("setup-set", ["action": "set", "values": .object(v)].merging(seen) { $1 })
                if !seen.isEmpty, let c = a.data?["id"]?.string { seen["if_revision"] = .string(c) }
                settle(step); warnings[step] = a.outcome == .partial ? Text.safe(a.text, max: 200) : nil; return
            } catch {
                let f = SettingsStore.failure(error)
                if f.code == .notMet, !isAgain { await s.reload(); if s.unchanged != seen { seen = s.unchanged; continue } }
                failed[step] = f; lost[step] = f.code == .unconfirmed ? Self.request(f) : nil; return
            }
        }
    }
    // MARK: The two switches of the last page
    /// Notifications as they will be. In a first set-up they begin on, because an agent that waits is what people miss most.
    func wantsAlerts(_ s: SettingsStore) -> Bool { draft.alerts ?? (isAgain ? s.field("notify.on")?.value?.bool == true : true) }
    func wantsLogin(_ s: SettingsStore) -> Bool {
        if let login = draft.login { return login }
        if !s.system.hasLoginItem { return !isAgain || [.on, .needsApproval].contains(s.system.login) }
        return s.system.initialLogin
    }
    /// Finish waits for the notification decision, independently of Login Items.
    private func setLast(_ s: SettingsStore) async {
        guard pendingLast else { return }
        if let problem = s.reportProblem { endFailure = problem; return }
        let alerts = wantsAlerts(s)
        if alerts != (s.field("notify.on")?.value?.bool == true) {
            let saved = await s.choose(["notify.on": .bool(alerts)])
            let problem = s.problems[SettingsStore.key("notify.on")]
            guard saved, problem == nil else { endFailure = problem ?? Failure(.failed, SettingsWords.noHelperReply); return }
        }
        pendingLast = false
        // The installed app has already applied the first-run default. Never
        // undo a change made in Login Items just because setup was finished.
        if let login = draft.login, s.system.login == .unknown || login != [.on, .needsApproval].contains(s.system.login) {
            Task { _ = await s.system.setLogin(login) }
        }
        if alerts, s.notifiesHere {
            await s.system.allowSetupAlerts()
            alertsOff = s.system.alerts == .off
        }
        draft.alerts = nil; draft.login = nil
    }
    private func settle(_ step: SetupStep) { failed[step] = nil; lost[step] = nil; draft.drop(step); if !saved.contains(step) { saved.append(step) } }
    /// Asks what became of a request, and sends nothing. While it is not known, it stays unconfirmed: it may still be on its way. Only a failure the helper is sure of may be tried again.
    private func look(_ step: SetupStep, _ id: String, _ s: SettingsStore) async {
        do { _ = try await s.ask("show", ["topic": "request", "id": .string(id)]); settle(step) } catch {
            let f = SettingsStore.failure(error); guard ![.unconfirmed, .appDown, .notFound].contains(f.code) else { return }
            lost[step] = nil; failed[step] = f
        }
    }
    private static func request(_ f: Failure) -> String? { f.fix.flatMap { CommandName.starts($0, " show request ") ? $0.split(separator: " ").last.map(String.init) : nil } }
}
