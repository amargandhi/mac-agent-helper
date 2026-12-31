import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// What the Settings tabs share: the helper's settings, which actions are running, and what went wrong with each.
@MainActor @Observable
final class SettingsStore {
    let model: AppModel
    private(set) var config: Config?
    private(set) var configProblem: Failure?
    private(set) var running: Set<String> = []
    private(set) var problems: [String: Failure] = [:]
    var notes: [String: String] = [:]

    let taught: Taught
    let system: SystemSettings
    /// Every choice the owner or an agent can make, with who made it. The set-up and Settings both draw from it.
    private(set) var report: SetupReport?
    private(set) var reportProblem: Failure?
    /// Macs that answered a search and are not in the list yet. nil before the first search.
    private(set) var found: [PeerSpec]?
    private(set) var prices: Prices?
    /// The newest answer to `history`, `awake` and `vpn-state`, by verb.
    var live: [String: JSONValue] = [:]
    var aim: SettingsAim = .here { didSet { if aim != oldValue { clearAimNotes(); fleetSaid = [:] } } }
    var fleetSaid: [FleetSettings.About: FleetSaid] = [:]
    /// A speed test that is being decided on.
    var speedAsked: SpeedAsked?
    var speedRoutes: [String: [MacRoutes]] = [:]      // Mac -> its ways to the others, as its helper answered
    var speedPast: [String: [SpeedResult]] = [:]      // Mac -> the tests it kept, newest first
    /// The access level just pressed, so only its line shows progress.
    var wanted: String?
    /// Made-up answers, for pictures and tests.
    @ObservationIgnored let preview: SettingsPreview
    /// Whether the window these pages are in can be seen. The model only knows whether any window can.
    @ObservationIgnored var isWindowSeen: (@MainActor () -> Bool)?
    /// Somebody can see these pages, so they ask the helper.
    var isWatched: Bool { model.isWatched && isWindowSeen?() ?? true }

    init(model: AppModel, preview made: SettingsPreview? = nil) {
        let preview = made ?? (model.isPreview ? .ready : SettingsPreview()); self.model = model; self.preview = preview
        taught = model.isPreview ? preview.taught : Taught(); system = SystemSettings(isReal: !model.isPreview)
        if model.isPreview { system.login = preview.login; system.alerts = preview.alerts; system.access = preview.access; system.helperBlocked = preview.helperBlocked; config = preview.config; report = preview.report; found = preview.found; prices = preview.prices; live = preview.live }
    }

    var me: MacSnapshot? { model.me }
    var myID: String { model.fleet?.me ?? config?.macID ?? "" }
    var otherMacs: [MacSnapshot] { (model.fleet?.macs ?? []).filter { $0.id != myID } }
    var storage: StorageStatus? { me?.storage }

    var facts: PanelFacts? { model.fleet.map { PanelFacts($0, down: isDown, readAt: model.readAt) } }
    var isDown: Bool { if case .down = model.connection { true } else { false } }
    var roots: [StorageRoot] { storage?.roots ?? config?.roots ?? [] }
    /// False until the settings have arrived: an empty `peers` then says nothing.
    var knowsPeers: Bool { config != nil }
    var peers: [PeerSpec] { (config?.peers ?? []).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }

    func title(ofMac id: String) -> String {
        model.fleet?.macs.first { $0.id == id }?.title ?? config?.peers.first { $0.id == id }?.title ?? id
    }

    // A page can join the read following a save. AppModel.send already asked for a
    // fleet snapshot after that change, even if its snapshot has finished by now.
    private enum Reading { case choices, page, fleetRequested }
    @ObservationIgnored private var reading: Reading = .choices
    @ObservationIgnored private var readingSetup: SetupGlance?
    @ObservationIgnored private var choicesRead: Task<Void, Never>?
    @ObservationIgnored private var reportRead: Task<Void, Never>?

    private func supersedeReads() {
        choicesRead?.cancel(); choicesRead = nil; readingSetup = nil
        reportRead?.cancel(); reportRead = nil
    }

    func reload() async { await readChoices(.page) }
    /// The choices and what they stand on, without asking for a reading of every Mac.
    func loadChoices() async { await readChoices(.choices) }

    private func readChoices(_ request: Reading) async {
        guard !model.isPreview else { return }
        if choicesRead == nil {
            reading = request
            readingSetup = me?.setup
            choicesRead = Task {
                defer { if !Task.isCancelled { choicesRead = nil; readingSetup = nil } }
                guard !Task.isCancelled else { return }
                do {
                    let answer = try await ask("config", [:])
                    guard !Task.isCancelled else { return }
                    config = try Self.config(from: answer.data)
                    configProblem = nil
                    model.show(ProvidersShown(config))
                } catch {
                    guard !Task.isCancelled else { return }
                    configProblem = Self.failure(error)
                }
                await loadReport()
                if !Task.isCancelled, reading == .page { await model.refresh() }
            }
        } else if request == .page, reading == .choices {
            reading = .page
        }
        // If another line was saved meanwhile, a queued edit needs its revision too.
        while let read = choicesRead {
            await read.value
            if !read.isCancelled { break }
        }
    }

    // MARK: Choices

    @ObservationIgnored var window: SetupWindow? {
        didSet { if window != oldValue { reportRead?.cancel(); reportRead = nil } }
    }
    /// Says what the set-up window shows with each reading. An agent can read that, and answer.
    func shows(_ w: SetupWindow?) async {
        guard !model.isPreview else { return }; window = w
        if w == nil { _ = try? await ask("setup", ["window": .null]) } else { await loadReport() }
    }
    func loadReport() async {
        if reportRead == nil {
            reportRead = Task {
                defer { if !Task.isCancelled { reportRead = nil } }
                if !Task.isCancelled { await readReport() }
            }
        }
        while let read = reportRead {
            await read.value
            if !read.isCancelled { break }
        }
    }
    private func readReport() async {
        do {
            guard let data = try await ask("setup", window.map { ["window": Wire.value($0)] } ?? [:]).data else { throw Failure(.failed, SettingsWords.cantLoadSetup) }
            guard !Task.isCancelled else { return }
            let next = try await AppModel.offMain { try Wire.decode(SetupReport.self, from: data).inWords() }
            guard !Task.isCancelled else { return }
            report = next; reportProblem = nil; isOlder = false
        } catch {
            guard !Task.isCancelled else { return }
            // A helper from before these fields refuses the word itself. What an earlier one said is not true of it.
            let f = Self.failure(error); if f.code == .usage { report = nil }
            // In the middle of an update the app is new and the helper is not. That one knows the word, but not this app: it answers that only the app may ask.
            if f.code != .usage, model.me == nil {
                // This fallback also fulfils a page's request for a snapshot.
                if choicesRead != nil { reading = .fleetRequested }
                await model.refresh()
            }
            guard !Task.isCancelled else { return }
            isOlder = f.code == .usage || Self.isOlder(model.me, than: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
            reportProblem = isOlder ? Failure(.failed, SettingsWords.oldHelper) : Failure(.failed, SettingsWords.cantLoadSetup)
        }
    }
    /// A read that was cancelled, or ended with nothing, leaves no problem of its own. The set-up must never wait for it silently: it says it, and is read again.
    func noteMissingRead() {
        if config == nil, configProblem == nil { configProblem = Failure(.failed, SettingsWords.cantLoadSetup) }
        if report == nil, reportProblem == nil { reportProblem = Failure(.failed, SettingsWords.cantLoadSetup) }
    }
    /// The helper that answers is from before this app.
    private(set) var isOlder = false
    /// `build`: this app's own. A helper that does not say its build is from before updates.
    static func isOlder(_ me: MacSnapshot?, than build: String?) -> Bool { me.map { m in m.update.map { UpdateBuild.isNewer(build, than: $0.build) } ?? true } ?? false }
    /// Something else changed a setting: read what is true now. Nothing that is being typed or waits to be saved is touched.
    func catchUp() async {
        guard !model.isPreview, running.isEmpty else { return }
        if choicesRead == nil || readingSetup != me?.setup { supersedeReads() }
        await loadChoices()
    }
    /// One change at a time on each line, in the order they were made. None is dropped, and each starts from what the one before it left.
    func inTurn<T>(_ line: String, _ work: () async -> T) async -> T {
        if lines[line] == nil { lines[line] = [] } else { await withCheckedContinuation { lines[line]!.append($0) } }
        defer { if lines[line]!.isEmpty { lines[line] = nil } else { lines[line]!.removeFirst().resume() } }
        return await work()
    }
    func isLast(_ line: String) -> Bool { lines[line]?.isEmpty != false }
    @ObservationIgnored private var lines: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// The menu as the helper last had it, while changes to it are on their way.
    @ObservationIgnored var settledPanel: CataloguePanel? { didSet { model.isArrangingPanel = settledPanel != nil } }
    func field(_ id: String) -> SetupField? { report?.fields.first { $0.id == id } }
    static func key(_ field: String) -> String { "field/" + field }
    /// Sent with a whole list, so the helper refuses it if anything changed since the list was read. An older helper has no such mark.
    var unchanged: [String: JSONValue] { report?.revision.map { ["if_revision": .string($0)] } ?? [:] }
    /// Changes one or more choices together: all of them or none.
    @discardableResult
    func choose(_ values: [String: JSONValue], key: String? = nil, only: [String: JSONValue] = [:]) async -> Bool {
        let k = key ?? Self.key(values.keys.sorted().first ?? ""); return await inTurn(k) { await save(values, k, only) }
    }
    /// A tick in a list: worked out from the list as it is when its turn comes.
    @discardableResult
    func change(_ id: String, key: String? = nil, _ next: (JSONValue?) -> JSONValue) async -> Bool {
        await inTurn(Self.key(id)) {
            let old = field(id)?.value, v = next(old); if v == old { return true }
            let isList = if case .array = v { true } else { false }
            return await save([id: v], key ?? Self.key(id), isList ? unchanged : [:])
        }
    }
    private func save(_ values: [String: JSONValue], _ k: String, _ only: [String: JSONValue]) async -> Bool {
        guard let a = await run(k, "setup-set", ["action": "set", "values": .object(values)].merging(only) { $1 }) else { return false }
        if a.outcome == .partial { fail(k, Failure(.failed, HelperCore.Text.safe(a.text, max: 300))) }      // saved, but something in it does not work
        if values.keys.contains(where: { $0.hasPrefix("menubar.") }) { await model.loadPanelLayout() }
        if let v = values["accounts.shown"] { model.show(ProvidersShown(shownValue: v)) }      // drawn everywhere at once, not at the next look at the settings
        return true
    }

    /// Settings names the selected tab in the toolbar, the dashboard names its page in the title.
    /// Compare these locally across the await. Only fixed, localised words may be spoken.
    struct AnnouncementPage: Equatable {
        let window: ObjectIdentifier
        let title: String
        let tab: String?
    }
    @ObservationIgnored var announcementPage: @MainActor (SettingsStore) -> AnnouncementPage? = { store in
        guard store.isWatched, let app = NSApp, app.isActive, let w = app.keyWindow,
              w.isVisible, !w.isMiniaturized, w.occlusionState.contains(.visible), w.attachedSheet == nil else { return nil }
        return AnnouncementPage(window: ObjectIdentifier(w), title: w.title, tab: w.toolbar?.selectedItemIdentifier?.rawValue)
    }
    @ObservationIgnored var announce: @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    @ObservationIgnored private var speakingFor: String?

    /// Runs one verb. `key` names the control, so its spinner, note and error stay beside it.
    @discardableResult
    func run(_ key: String, _ verb: String, _ args: [String: JSONValue] = [:], reloads: Bool = true, combined: Bool = false) async -> Answer? {
        guard !running.contains(key) else { return nil }
        let onPage = Self.aimed(key)
        let target: SettingsAim = combined || verb == "fleet-settings" ? .all : args["on"]?.string.map(SettingsAim.mac) ?? .here
        let origin = announcementPage(self), setupPage = window
        speakingFor = key
        running.insert(key); problems[key] = nil; notes[key] = nil
        defer {
            running.remove(key)
            if speakingFor == key { speakingFor = nil }
        }
        do {
            let answer = combined ? try await combinedAnswer(verb, args) : try await checkedAnswer(verb, args)
            if !onPage || target == aim {
                notes[key] = answer.text.isEmpty ? nil : onPage ? HelperCore.Text.safe(answer.text, max: 300) : answer.text
            }
            if reloads, !model.isPreview {
                if !combined, Self.readOnly(verb, args) { await reload() }
                else {
                    supersedeReads()
                    await readChoices(combined ? .page : .fleetRequested)
                }
            }
            return answer
        } catch {
            guard !onPage || target == aim else { return nil }
            var failure = Self.failure(error)
            if onPage {
                failure.message = HelperCore.Text.safe(failure.message, max: 300)
                failure.fix = failure.fix.map { HelperCore.Text.safe($0, max: 300) }
            }
            problems[key] = failure.code == .unconfirmed ? Failure(.unconfirmed, SettingsWords.unconfirmed(verb), fix: failure.fix ?? SettingsWords.checkFirst) : failure
            // Keep the full problem beside the control even if the person has moved on.
            if let origin, speakingFor == key, isLast(key), !Task.isCancelled,
               setupPage == window, origin == announcementPage(self) {
                announce(failure.code == .unconfirmed ? SettingsWords.unconfirmed(verb) : SettingsWords.notDone)
            }
            // A refused list may have changed elsewhere. Keep any other line's
            // pending refresh, but start it after the refusal. Never resend the edit.
            if !model.isPreview, verb == "setup-set" {
                let pending = choicesRead == nil ? nil : reading
                supersedeReads()
                if let pending { await readChoices(pending) }
                else if args["action"] == "set" { await loadReport() }
            }
            return nil
        }
    }

    @discardableResult
    func set(_ key: String, _ value: JSONValue) async -> Bool { await run("set/" + key, "set", [key: value]) != nil }

    /// Adds or changes a Mac. The helper tests it first, and changes an entry only if the same Mac answers.
    /// Without `syncChats` that choice stays as the helper has it.
    func savePeer(_ key: String, id: String?, title: String, hosts: [String], syncChats: Bool? = nil, expectedUUID: String? = nil) async -> Bool {
        var args: [String: JSONValue] = ["title": .string(title), "hosts": .array(hosts.map { .string($0) })]
        if let id { args["id"] = .string(id) }; if let syncChats { args["sync_chats"] = .bool(syncChats) }
        if let expectedUUID { args["expected_uuid"] = .string(expectedUUID) }
        guard await run(key, "peer-add", args) != nil else { return false }
        notes[key] = nil; return true
    }
    /// Asks the Mac which one it is, and changes nothing.
    func testPeer(_ key: String, _ peer: PeerSpec) async -> Bool { await run(key, "peer-add", ["id": .string(peer.id), "test_only": true], reloads: false) != nil }

    /// The list of Macs as the helper has it now. Never build a whole list from a page read started before this turn.
    func freshList() async { supersedeReads(); await reload() }

    /// Alerts start off here too, so allowing them in macOS also turns them on.
    func askForAlerts() async { await system.requestAlerts(); if system.alerts == .on, field("notify.on")?.value?.bool != true { await choose(["notify.on": true]) } }
    /// Turning them on is the one moment macOS is asked, and only on the Mac that shows them. What macOS allows and what was chosen stay two things.
    func setAlerts(_ on: Bool) async -> Bool {
        if on, notifiesHere, system.alerts == .notAsked { await system.requestAlerts() }
        return await choose(["notify.on": .bool(on)])
    }
    /// This Mac shows them itself, or would.
    var notifiesHere: Bool { field("notify.target")?.value?.string ?? "local" == "local" }
    /// What stands between a request and this screen. Nothing while they are off, or while another Mac shows them.
    var alertProblem: AlertProblem? {
        guard field("notify.on")?.value?.bool == true, notifiesHere else { return nil }
        if system.alerts == .notAsked { return .init(text: SettingsWords.alertsNotAsked, asks: true) }
        return (system.access?.exception(wantsSound: field("notify.sound")?.value?.bool == true) ?? model.notices.trouble).map { .init(text: $0, asks: false) }
    }

    /// A name changed where it stands, on every Mac at once. Kind is account, mac or drive.
    func naming(_ kind: String, _ id: String, given: String? = nil) -> Naming {
        Naming(key: "settings/\(kind)/\(id)", given: given) { [weak self] n in
            guard let self, kind != "mac" || !n.isEmpty else { return kind == "mac" }      // a Mac always has a name: an emptied one stays as it was
            guard await model.rename(kind, id, to: n) else { return false }
            if !model.isPreview { supersedeReads(); await loadChoices() }; return true
        }
    }
    /// The item for a menu that opens the name.
    func openName(_ kind: String, _ id: String) { Renaming.shared.open = "settings/\(kind)/\(id)" }

    // MARK: Looked up when a page asks

    func findMacs() async {
        guard let answer = await run("discover", "peer-discover", reloads: false) else { return }
        notes["discover"] = nil
        guard let data = answer.data, let list = try? Wire.decode([PeerSpec].self, from: data) else { return fail("discover", Failure(.failed, SettingsWords.noMacList)) }
        Motion.run(Motion.move) { found = list }
    }
    /// Leaves out the ones that were added since.
    var newMacs: [PeerSpec]? { found.map { all in all.filter { f in !peers.contains { $0.id == f.id || !Set($0.hosts).isDisjoint(with: f.hosts) } } } }

    func loadPrices() async {
        do {
            guard let data = try await ask("catalogue", ["action": "show", "section": "models"]).data else { return }
            prices = try await AppModel.offMain { try Prices(data) }; problems["prices"] = nil
        } catch { problems["prices"] = Self.failure(error) }
    }

    func fail(_ key: String, _ failure: Failure) { problems[key] = failure; notes[key] = nil }
    func say(_ key: String, _ text: String) { notes[key] = text }
    func clear(_ key: String) {
        if speakingFor == key { speakingFor = nil }
        problems[key] = nil; notes[key] = nil
    }

    /// The model may throw a failure or hand it back inside the answer. Either way it is an error here.
    func ask(_ verb: String, _ args: [String: JSONValue]) async throws -> Answer {
        // The set-up guide writes directly through ask, then does its own reread.
        defer { if verb == "setup-set" { supersedeReads() } }
        return try await checkedAnswer(verb, args)
    }

    private func checkedAnswer(_ verb: String, _ args: [String: JSONValue]) async throws -> Answer {
        let answer = try await answer(verb, args)
        if answer.outcome == .unconfirmed { throw Failure(.unconfirmed, answer.text) }
        if answer.outcome == .notDone { throw Failure(.failed, answer.text.isEmpty ? SettingsWords.notDone : answer.text) }
        return answer
    }

    private static func readOnly(_ verb: String, _ args: [String: JSONValue]) -> Bool {
        Verbs.reads.contains(verb) || (verb == "mailbox" && args.isEmpty)
    }

    /// Synthetic reads can be held until after a later reply in tests.
    @ObservationIgnored var readAnswer: (@MainActor (String, [String: JSONValue]) async throws -> Answer)?

    /// The same without a word on what was not done: a plan that says why it cannot go is still a plan.
    func answer(_ verb: String, _ args: [String: JSONValue]) async throws -> Answer {
        // A report is not an action. Polling it must not ask for another fleet snapshot.
        if !model.isPreview, Self.readOnly(verb, args) {
            if let readAnswer { return try await readAnswer(verb, args) }
            return try await model.ask(verb, args, timeout: AppModel.patience(verb))
        }
        let answer = model.pretends(verb, args) ? preview.answer(verb, args) : try await model.send(verb, args); if let error = answer.error { throw error }; return answer
    }

    static func failure(_ error: Error) -> Failure { error as? Failure ?? Failure(.failed, error.localizedDescription) }

    /// The helper leaves secrets out of its answer, so missing fields take their defaults instead of failing the whole page.
    static func config(from data: JSONValue?) throws -> Config {
        guard case .object(let sent)? = data else { throw Failure(.failed, SettingsWords.cantReadSettings, fix: SettingsWords.updateApp) }
        guard case .object(var whole) = Wire.value(Config(macID: sent["macID"]?.string ?? "", macTitle: sent["macTitle"]?.string ?? "")) else { throw Failure(.failed, SettingsWords.cantReadSettings) }
        for (key, value) in sent where value != .null {
            if case .object(let part) = value, case .object(let old)? = whole[key] { whole[key] = .object(old.merging(part) { $1 }) } else { whole[key] = value }
        }
        return try Wire.decode(Config.self, from: .object(whole))
    }
}
struct AlertProblem: Equatable { var text: String, asks: Bool }
