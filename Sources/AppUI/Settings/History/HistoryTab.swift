import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Copies first, because that is what keeps an old chat safe. Where the chats in use live comes after, on its own.
struct HistoryTab: View {
    @Environment(SettingsStore.self) private var store
    @State private var saved = SavedFlow()
    private var fields: [SetupField] { (store.report?.fields ?? []).filter { $0.group == "history" } }
    private func some(_ ids: [String]) -> [SetupField] { ids.compactMap { i in fields.first { $0.id == "history." + i } } }
    private static let tools = ["data_claude", "data_codex", "data_antigravity"], kept = ["level", "data", "providers"], times = ["every_h", "from", "after_chat", "when", "wifi"], limits = ["away", "keep_days", "max_gb"], besides = SavedPart.allCases.map(\.rawValue)
    private var rest: [SetupField] { let known = Set((Self.tools + Self.kept + Self.times + Self.limits + Self.besides + ["on", "place"]).map { "history." + $0 }); return fields.filter { !known.contains($0.id) } }
    var body: some View {
        let tools = some(Self.tools), r = store.live["history"]
        SettingsPage {
            // Nothing was ever read: the notice above is all there is to say, and a switch here would be a guess.
            if !store.isDown || r != nil || store.report != nil {
            ChatsMoving()
            CopiesNow()
            SettingsCard(note: ConnectWords.earlier(r?.words("earlier"))) { PlaceLine(); MoveLine(); ForEach(some(["level"])) { f in FieldLine(f.id, title: SettingsWords.field(f.id), detail: f.value?.string.flatMap { ["light", "core", "all"].contains($0) ? say("History.keeps.\($0)") : nil }) }; SaveFoot() }
            SavedChats(flow: saved)
            SettingsCard(say("History.watched"), note: say("History.watched.note")) { DriveLines() }
            Deeper {
            SettingsCard(SettingsWords.whatIsKept, note: (r?["leftOut"]?.items ?? []).map(HistorySaid.left).first) { if r != nil { KindLines() } else { SourceLines() }; ReadableLines() }
            FieldsCard(fields: some(Self.kept.filter { $0 != "level" }) + tools)
            FieldsCard(heading: SettingsWords.alsoSaved, fields: some(Self.besides))
            if !some(Self.times).isEmpty { SettingsCard(SettingsWords.whenCopied, note: later(some(Self.times)) ?? r?["next"]?.date.map { SettingsWords.nextCopy(When.at($0)) }) { ForEach(some(Self.times)) { FieldLine($0.id, title: SettingsWords.field($0.id), hidesNote: later(some(Self.times)) != nil) } } }
            FieldsCard(heading: SettingsWords.howLong, fields: some(Self.limits) + rest)
            SettingsCard(SettingsWords.chats, note: SettingsWords.staysHere) { ChatLines() }
            SettingsCard { FieldLine("drives.keep_free_gb", symbol: "internaldrive") }
            }
            }
        }
        .task(id: store.isWatched) { await store.watch("history") }
        .task(id: store.isWatched) { await saved.watch(store) }
    }
    /// One note for the ones that are only saved so far. Copying every few hours already works.
    private func later(_ f: [SetupField]) -> String? { let l = f.filter { !$0.inUse }; return l.isEmpty ? nil : l.count == f.count - 1 && f.first?.inUse == true ? SettingsWords.laterThanFirst(f[0].title) : l.count == f.count ? SettingsWords.laterNote : nil }
}
/// The owner's own chats on their way to another drive. It comes first, whatever the copies are doing.
private struct ChatsMoving: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        if let s = store.storage?.stores.first(where: \.isMoving) {
            VStack(alignment: .leading, spacing: 10) {
                NowHeader("folder", SettingsWords.movingChats, s.moveWords) { EmptyView() }
                PanelBar(used: (s.progress ?? 0) * 100, level: .calm).underHeader()
                Text(SettingsWords.canClose).font(PanelLook.note).foregroundStyle(PanelLook.quiet).underHeader()
            }
            .accessibilityElement(children: .combine)
        }
    }
}
extension StoreStatus {
    var isMoving: Bool { phase == .copying || phase == .verifying }
    var moveWords: String { SettingsWords.join(spec.title, phase == .copying ? SettingsWords.copyingNow : SettingsWords.checkingEvery, progress.map { "\(Int($0 * 100))%" }) }
}
/// Copies going to a new folder, with the two ways out.
private struct MoveLine: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        if let m = store.live["history"]?["move"], m != .null {
            SettingsLine(store.roots.first { $0.id == m["to"]?.string }.map { SettingsWords.toFolder($0.title) } ?? SettingsWords.changingFolder, keys: ["history-move"], icon: { LineSymbol("folder") }) {
                HStack {
                    // Going over to the new folder starts a backup, so it waits for the pause to end.
                    if store.live["history"]?["paused"]?.bool != true { ActButton(SettingsWords.useNewNow, key: "history-move") { await act("leave", m["id"]) }.help(SettingsWords.useNewDetail) }
                    ActButton(SettingsWords.cancel, key: "history-move") { await act("cancel", m["id"]) }      // this move, not a newer one
                }
            }
        }
    }
    private func act(_ a: String, _ id: JSONValue? = nil) async { await store.run("history-move", "history-set", ["action": .string(a)].merging(id.map { ["id": $0] } ?? [:]) { $1 }); await store.look("history") }
}
/// One line for each tool: which kinds are kept, and how many were found.
private struct KindLines: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let all = store.live["history"]?["kinds"]?.items ?? []
        ForEach(Provider.allCases, id: \.self) { p in
            let mine = all.filter { $0["provider"]?.string == p.rawValue && $0["kept"]?.bool == true }, notes = mine.compactMap { $0.words("note") }
            if all.contains(where: { $0["provider"]?.string == p.rawValue }) {
                SettingsLine(p.title, SettingsWords.join(mine.isEmpty ? SettingsWords.nothingKept : mine.map { k in [k["kind"]?.string.flatMap { HistoryKind(rawValue: $0) }?.words ?? k.words("title", max: 30), k["found"]?.double.map { Int($0).formatted() }].compactMap(\.self).joined(separator: " ") }.joined(separator: ", "), notes.first), icon: { ProviderIcon(provider: p, size: PanelLook.icon) }) { EmptyView() }
            }
        }
    }
}
/// At the levels core and all: one line for each tool whose files go into folders that other programs can read.
private struct ReadableLines: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        ForEach((store.live["history"]?["originals"]?["tools"]?.items ?? []).filter { $0["text"]?.string != nil }, id: \.["id"]) { t in SettingsLine(t.words("title", max: 40) ?? "", t.words("text", max: 160) ?? "", icon: { LineSymbol("folder") }) { EmptyView() } }
    }
}
/// What the last backup did, as words a person can check. Pure, so it can be tested.
struct CopiesState: Equatable {
    var title: String, detail: String, symbol: String, level: PanelPicture.Level, canRun: Bool
    /// How far a copy or a move is, where its size is known.
    var share: Share?, isUnderWay = false
    /// When everything was read back, and nothing waits, is missing or went wrong.
    var safeAt: Date?
    struct Share: Equatable { var done: Int, of: Int, since: Date?; var tenths: Int { of > 0 ? min(max(done * 10 / of, 0), 10) : 0 } }
    init(_ b: BackupStatus?, isOn: Bool, hasPlace: Bool) {
        let found = b?.sources.reduce(0) { $0 + $1.found } ?? 0, saved = b?.sources.reduce(0) { $0 + $1.saved } ?? 0, when = b?.lastFinished.map { SettingsWords.lastBackup(When.at($0)) }
        let counts = SettingsWords.join(saved > 0 ? SettingsWords.checkedCopies(saved) : nil, found > saved ? SettingsWords.waitingCopies(found - saved) : nil, when)
        canRun = isOn && hasPlace && b?.running != true
        if !hasPlace { title = SettingsWords.noCopies; detail = SettingsWords.chooseCopies; symbol = "folder.badge.questionmark"; level = .old }
        else if !isOn { title = SettingsWords.copiesPaused; detail = counts; symbol = "pause.circle"; level = .old }
        else if b?.running == true { title = SettingsWords.backingUp; detail = counts; symbol = Part.backups.name; level = .calm }
        else if b == nil { title = SettingsWords.backupUnknown; detail = ""; symbol = "questionmark.circle"; level = .old }
        else if b?.lastFinished == nil && b?.health != .problem { title = SettingsWords.noCopies; detail = SettingsWords.noBackupYet; symbol = Part.backups.name; level = .old }
        else if b!.health == .problem || b!.health == .warning || b!.sources.contains(where: { $0.error != nil }) {
            title = SettingsWords.copiesIncomplete; symbol = Symbols.warning; level = b!.health == .problem ? .critical : .fast
            detail = HelperCore.Text.safe(b!.message, max: 160)      // when it was tried is not when it last worked
        } else { title = SettingsWords.backedUp; detail = counts; symbol = Symbols.confirmed; level = .calm }
    }
}
/// A large copy, watched from this page: moment 7 of the project’s own notes. The lid fills with the tenths that are done, and he is glad only when all of it was read back.
struct CarryWatch: Equatable {
    /// The small ones of every day keep their symbol. A run counts what is there already, so what is left says how large it is.
    static let least = 50
    /// nil: the symbol stands there.
    private(set) var act: FaceAct?
    private var since: Date?
    private var carries: Bool { if case .carries = act { true } else { false } }
    /// `begin` is asked once, when all of it has arrived. False: the end picture, which is the tick.
    mutating func look(_ s: CopiesState, begin: () -> Bool) {
        if s.isUnderWay {
            guard let c = s.share else { if !carries { act = nil }; return }      // between two parts of one run there is no figure
            guard carries || c.of - c.done >= Self.least else { act = nil; return }
            if !carries { since = c.since }; act = .carries(c.tenths); return
        }
        if carries, let at = s.safeAt, at >= since ?? at { act = begin() ? .landed : nil } else if act != .landed || s.safeAt == nil { act = nil }
    }
}
extension SettingsStore {
    var savesChats: Bool { live["history"]?["on"]?.bool ?? field("history.on")?.value?.bool ?? false }
    /// Saving is off because the first set-up on this Mac was left half-way.
    var isSetupLeft: Bool { !model.isPreview && !savesChats && SetupGuide.isLeft(done: config?.setupDone) }
    var copies: CopiesState { live["history"].map { CopiesState($0, setupLeft: isSetupLeft) } ?? (field("history.on") == nil ? .checking : CopiesState(me?.backup, isOn: savesChats, hasPlace: (field("history.place")?.value ?? .null) != .null)) }
    /// The place chosen for saved chats when it is a folder on another drive, not the drive itself. nil: a drive, this Mac's own disk, or not read yet.
    var chosenFolder: Spot? {
        guard let r = report, let v = field("history.place")?.value?.string, let s = Spot.all(r, me?.drives ?? [], also: v).first(where: { $0.value == v }), s.folder != nil else { return nil }
        return s
    }
    func holdCopies(_ a: String) async { await run("backup", "backup", ["action": .string(a)]); await look("history") }
}
/// What can be done with saving now, under the place it goes to. The head says only how it stands, and has the switch.
private struct SaveFoot: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        if store.copies.canRun, store.live["history"]?["paused"]?.bool != true {
            CardFoot {
                ActButton(SettingsWords.backUpNow, key: "backup") { await store.run("backup", "backup"); await store.look("history") }
            }
        }
    }
}
private struct CopiesNow: View {
    @Environment(SettingsStore.self) private var store
    /// Off can mean for now or for good, so the switch asks. There is no second control for it on the page.
    @State private var asksOff = false
    @State private var carry = CarryWatch()
    @State private var isInSight = true
    private func turn(_ on: Bool) async -> Bool { let ok = await store.choose(["history.on": .bool(on)]); await store.look("history"); return ok }
    var body: some View {
        let r = store.live["history"], f = store.field("history.on"), isOn = store.savesChats, key = SettingsStore.key("history.on"), s = store.copies
        let hasPlace = r?["state"]?.string != "no_place" && (r != nil || f == nil || (store.field("history.place")?.value ?? .null) != .null)
        VStack(alignment: .leading, spacing: 6) {
            NowHeader(s.symbol, s.title, s.detail, level: s.level, face: carry.act) {
                HStack(spacing: 10) {
                    // A pause holds every copy and saving stays on, so there is one button here and the switch is one step in.
                    if r?["paused"]?.bool == true, isOn { ActButton(SettingsWords.resumeCopies, key: "backup") { await store.holdCopies("resume") }
                        MoreMenu(SettingsWords.copies) { if let t = f?.title { Toggle(t, isOn: Binding { true } set: { on in Task { _ = await store.choose(["history.on": .bool(on)]); await store.look("history") } }) } } }
                    // Without a folder there is nothing to switch on yet: the folder is asked first, in the next card.
                    if (r?["paused"]?.bool != true || !isOn) && (isOn || hasPlace) {
                    HelperSwitch(store.field("history.on")?.title ?? SettingsWords.copies, value: isOn) { on in if !on, r?["paused"]?.bool == false { asksOff = true; return false }; return await turn(on) }.controlSize(.regular).disabled(f == nil)
                        .confirmationDialog(say("History.off.ask"), isPresented: $asksOff) {
                            Button(SettingsWords.pauseCopies) { Task { await store.holdCopies("pause") } }
                            Button(say("History.off.turnOff")) { Task { _ = await turn(false) } }
                        } message: { Text(say("History.off.note")) }
                    }
                }
            }
            if store.isSetupLeft { Button(SettingsWords.resumeSetUp) { SettingsLinker.openSetup() }.underHeader() }
            ForEach(["backup", key].filter { store.problems[$0] != nil }, id: \.self) { ProblemNote(store.problems[$0]!).underHeader() }
            ForEach(r?["problems"]?.items ?? [], id: \.["id"]) { PanelNoteLine(text: $0.words("text") ?? "", level: .fast).underHeader() }
            if let e = r?["expiry"], let n = e["due"]?.double, n > 0, let from = e["from"]?.date { InfoNote(SettingsWords.willDelete(Int(n), Int64(e["bytes"]?.double ?? 0), When.at(from))).underHeader() }
            if let o = r?["offer"], let t = o.words("text", max: 240), let all = o["data"] {
                InfoNote(t).underHeader().padding(.top, 8)
                // Either answer is a choice, so it is not asked again.
                HStack(spacing: 10) {
                    ActButton(SettingsWords.saveThemToo, key: SettingsStore.key("history.data")) { await choose(all) }
                    if let now = store.field("history.data")?.value { ActButton(SettingsWords.keepAsItIs, key: SettingsStore.key("history.data")) { await choose(now) } }
                }.underHeader().padding(.bottom, 8)
            }
        }
        .onScrollVisibilityChange(threshold: 0.2) { isInSight = $0 }
        .onChange(of: s, initial: true) { _, s in carry.look(s) { MomentStage.shared.begin(.copied, seen: isInSight && (store.model.isWatched || store.model.isPreview)) } }
    }
    private func choose(_ v: JSONValue) async { _ = await store.choose(["history.data": v]); await store.look("history") }
}
extension CopiesState {
    static var checking: CopiesState { var s = CopiesState(nil, isOn: true, hasPlace: true); s.title = SettingsWords.checkingHelper; s.canRun = false; return s }
    /// From the helper's own report, which already says it in one line.
    init(_ r: JSONValue, setupLeft: Bool = false) {
        let state = r["state"]?.string ?? "", c = r["counts"], n = { (k: String) in Int(c?[k]?.double ?? 0) }, p = r["progress"], waits = n("waiting") + n("uncopied")
        let held = r["paused"]?.bool == true && r["on"]?.bool != false, gap = r["gap"].flatMap { $0["to"]?.date == nil ? $0["from"]?.date : nil }
        let said = held ? nil : HistorySaid.line(r, setupLeft: setupLeft)
        let next = r["next"]?.date.map { SettingsWords.nextCopy(When.at($0)) } ?? (n("items") > 0 ? SettingsWords.checkedCopies(n("items")) : nil)
        let checked = r["lastChecked"]?.date, isFine = !held && state == "checked"
        title = held ? SettingsWords.copiesHeld : isFine && checked != nil ? say("History.savedAt", When.at(checked!)) : said?.title.trimmingCharacters(in: [".", "。"]) ?? (state == "checked" ? SettingsWords.backedUp : nil) ?? r.words("message", max: 160).map { KeptSaid.words($0) }?.trimmingCharacters(in: [".", "。"]) ?? SettingsWords.unknown
        detail = SettingsWords.join(said?.more, p.flatMap { p in p["of"]?.double.map { SettingsWords.moved(Int(p["done"]?.double ?? 0), Int($0)) } }, isFine ? next : n("items") > 0 ? SettingsWords.checkedCopies(n("items")) : nil, waits > 0 && !isFine ? SettingsWords.waitingCopies(waits) : nil,      // what came since the last save is no news: the next one takes it
            isFine || gap != nil ? nil : checked.map { SettingsWords.lastBackup(When.at($0)) }, gap.map { SettingsWords.gap(When.at($0)) }, r["job"]?["state"] == "interrupted" ? SettingsWords.interrupted : nil, state == "no_place" ? SettingsWords.chooseCopies : nil)
        (symbol, level) = switch held ? "paused" : state {
        case "running", "moving": (Part.backups.name, .calm); case "checked": (Symbols.confirmed, .calm); case "waiting": ("hourglass", .calm); case "no_place": ("folder.badge.questionmark", .old)
        case "incomplete": ("exclamationmark.circle", .fast); case "paused": ("pause.circle", .old); case "off": (Part.backups.name, .old); default: ("questionmark.circle", .old)
        }
        // The helper's one line holds both what it does and how far it is.
        if !held, state == "moving", let m = r.words("message", max: 160).map({ KeptSaid.words($0) }) { title = SettingsWords.changingFolder; detail = m.hasPrefix(title + " · ") ? String(m.dropFirst(title.count + 3)) : m }
        canRun = !held && ["checked", "waiting", "incomplete"].contains(state)
        // Old versions that are deleted, or chats that are put back, are not on their way to the drive.
        isUnderWay = !held && ["running", "moving"].contains(state)
        if isUnderWay, let q = p ?? r["move"], p == nil || [nil, "Checking", "Saving waiting chats", "Saving to the drive", "Changing folder"].contains(q["step"]?.string), let of = q["of"]?.double, of > 0 { share = Share(done: Int(q["done"]?.double ?? 0), of: Int(of), since: q["startedAt"]?.date) }
        if isFine, waits == 0, gap == nil, r["problems"]?.items.isEmpty != false, [nil, "checked"].contains(r["job"]?["state"]?.string) { safeAt = checked }
    }
}
private struct SourceLines: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        ForEach(store.me?.backup?.sources ?? []) { s in
            SettingsLine(HelperCore.Text.safe(s.title, max: 40), s.error.map { HelperCore.Text.safe($0, max: 200) } ?? SettingsWords.sourceState(s.found, s.saved), level: s.error == nil ? .calm : .fast, icon: {
                if let p = Provider.allCases.first(where: { s.id.hasPrefix($0.rawValue) }) { ProviderIcon(provider: p, size: PanelLook.icon) } else { LineSymbol(Part.history.name) }
            }) { if s.error == nil, s.found > 0, s.saved >= s.found { DoneMark(SettingsWords.checkedMark) } }
        }
    }
}
/// Where the copies go. A network drive is fine here: a copy is written once and never renamed over another.
struct PlaceLine: View {
    @Environment(SettingsStore.self) private var store
    @State private var cloud: Cloud?
    /// A cloud folder that waits for a yes. The question names the folder it is about.
    private struct Cloud { var value: JSONValue, name: String }
    private var key: String { SettingsStore.key("history.place") }
    /// The helper refuses a cloud folder that nobody was asked about. At All it refuses it either way, and says why.
    private func choose(_ v: JSONValue, _ title: String) async {
        let path = v.string.flatMap { t in t.hasPrefix("/") ? t : store.roots.first { $0.id == t }?.path }
        if let path, store.field("history.level")?.value?.string != "all", await Task.detached(operation: { CloudFolder.holds(path) }).value { cloud = Cloud(value: v, name: HelperCore.Text.safe(title, max: 40)) } else { await store.choose(["history.place": v]) }
    }
    var body: some View {
        let f = store.field("history.place"), now = f?.value?.string, choices = f?.choices ?? [], title = choices.first { $0.value.string == now }?.title ?? store.roots.first { $0.id == now }?.title ?? now
        // A folder chosen on a drive is named with its drive, as in the set-up.
        let inFolder = store.chosenFolder.flatMap(SetupWord.name)
        SettingsLine(SettingsWords.placeFor, choices.first { $0.value.string == now }?.note.map { HelperCore.Text.safe(DriveWords.note($0), max: 160) }.flatMap { $0.hasPrefix("/") ? nil : $0 } ?? (now == nil ? f?.what : nil), keys: [key], icon: { LineSymbol(Place.symbol(now, choices.first { $0.value.string == now }?.note)) }) {
            Menu(inFolder ?? title.map { HelperCore.Text.safe($0, max: 30) } ?? SettingsWords.choose) {
                ForEach(choices, id: \.title) { c in Button { Task { await choose(c.value, c.title) } } label: { Text(HelperCore.Text.safe(c.title, max: 60)); if let n = c.note { Text(HelperCore.Text.safe(n, max: 80)) } } }
                if !choices.isEmpty { Divider() }
                Button(SettingsWords.chooseFolder) { Task { if let u = await FilePicker.folder(message: SettingsWords.chooseFolderMessage, prompt: SettingsWords.useFolder, startingAt: "/Volumes") { await choose(.string(u.path(percentEncoded: false).trimmedSlash), u.lastPathComponent) } } }
            }
            .fixedSize().disabled(f == nil || store.running.contains(key))
        }
        .help(store.roots.first { $0.id == now }?.path ?? now ?? "")
        .confirmationDialog(SettingsWords.cloudAskTitle, isPresented: Binding { cloud != nil } set: { if !$0 { cloud = nil } }, presenting: cloud) { c in
            Button(SettingsWords.cloudAskButton) { Task { await store.choose(["history.place": c.value], only: ["cloud": true]) } }
        } message: { Text(SettingsWords.cloudAskBody($0.name)) }
    }
}
extension String { var trimmedSlash: String { count > 1 && hasSuffix("/") ? String(dropLast()) : self } }

/// Which drives are watched: all, none, or some by id. Turning one off names the others.
enum Watching {
    static func isOn(_ id: String, _ v: JSONValue?) -> Bool { switch v { case .string("none"): false; case .array(let a): a.contains(.string(id)); default: true } }
    static func setting(_ id: String, on: Bool, _ v: JSONValue?, all: [String]) -> JSONValue {
        var away: [String] = []; if case .array(let a) = v { away = a.compactMap(\.string).filter { !all.contains($0) } }      // a drive that is unplugged stays chosen
        let next = away + all.filter { $0 == id ? on : isOn($0, v) }
        return next.isEmpty ? "none" : away.isEmpty && next.count == all.count ? "all" : .array(next.map(JSONValue.string))
    }
}
/// Every drive and chosen folder, what it can hold, and whether it is watched.
struct DriveLines: View {
    @Environment(SettingsStore.self) private var store
    var body: some View {
        if store.me == nil { WaitLine(SettingsWords.checkingDrives) }
        ForEach(store.places) { DriveLine(place: $0) }
        if !store.places.contains(where: { $0.kind == .network }) { SettingsLine(SettingsWords.noNetworkDrive, icon: { LineSymbol(Symbols.networkDrive) }) { Button(SettingsWords.openNetwork) { NSWorkspace.shared.open(URL(filePath: "/Network")) } } }
    }
}
private struct DriveLine: View {
    let place: Place
    @Environment(SettingsStore.self) private var store
    @State private var asksToRemove = false
    private var key: String { "place/" + place.id }
    private var isUsed: Bool { (store.storage?.stores.contains { $0.rootID != nil && $0.rootID == place.root?.id } ?? false) || place.root.map { r in store.config?.libraryRootID == r.id || store.field("history.place")?.value == .string(r.id) } ?? false }
    var body: some View {
        let f = store.field("drives.watch"), all = (f?.choices ?? []).compactMap(\.value.string).filter { $0 != "all" && $0 != "none" }, d = place.drive
        SettingsLine(HelperCore.Text.safe(place.title, max: 40), SettingsWords.join(place.isHere ? d.map { SettingsWords.free($0.freeBytes) } : SettingsWords.driveUnavailable, nil), level: place.isHere ? .calm : .old, keys: [key, "watch/" + place.id], icon: { LineSymbol(place.symbol) }) {
            HStack(spacing: 8) {
                MoreMenu(place.title) {
                    if let d { Button(PanelWords.rename) { store.openName("drive", d.id) } }
                    if let r = place.root {
                        Button(SettingsWords.showInFinder) { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: r.path)]) }.disabled(!place.isHere)
                        Button(SettingsWords.removePlaceMenu) { asksToRemove = true }.disabled(isUsed)
                        if isUsed { Text(SettingsWords.placeInUse) }
                    }
                }
                if let d, all.contains(d.id) { HelperSwitch("\(SettingsWords.watch) \(place.title)", value: Watching.isOn(d.id, f?.value)) { on in await store.change("drives.watch", key: "watch/" + place.id) { Watching.setting(d.id, on: on, $0, all: all) } }.help(SettingsWords.watch) }
            }
        }
        .named(d.map { store.naming("drive", $0.id, given: $0.label == nil ? nil : $0.name) }).help(place.root?.path ?? d?.mountPath ?? "")
        .confirmationDialog(SettingsWords.removePlace(place.title), isPresented: $asksToRemove) {
            Button(SettingsWords.removePlaceButton) { Task { if let r = place.root { await store.run(key, "storage-root-remove", ["id": .string(r.id)]) } } }
        } message: { Text(SettingsWords.removePlaceBody) }
    }
}
