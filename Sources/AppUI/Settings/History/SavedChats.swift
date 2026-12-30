import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// The saved copies themselves: how much there is, another place for them, and clearing them. Clearing is a person's own, and what is cleared can be put back for 30 days.
struct SavedChats: View {
    @Bindable var flow: SavedFlow
    @Environment(SettingsStore.self) private var store
    var body: some View {
        let r = store.live["history"], c = r?["counts"], files = Int(c?["items"]?.double ?? 0), bytes = Int64(c?["bytes"]?.double ?? 0), moves = r?["move"].map { $0 != .null } ?? false, isOn = r?["on"]?.bool == true
        if files > 0 || !flow.cleared.isEmpty {
            SettingsCard(SettingsWords.copies) {
                if files > 0 {
                    SettingsLine(Figures.bytes(bytes), SettingsWords.files(files), keys: [SavedFlow.key], icon: { LineSymbol(Part.backups.name) }) {
                        HStack(spacing: 8) {
                            // A move leaves the old copies where they are, and saving goes on at the old place until it is done.
                            Menu(SettingsWords.moveOne) {
                                ForEach(places, id: \.title) { p in Button { flow.move = .init(to: p.value.string ?? "", title: HelperCore.Text.safe(p.title, max: 40)) } label: { Text(HelperCore.Text.safe(p.title, max: 60)); if let n = p.note { Text(HelperCore.Text.safe(DriveWords.note(n), max: 80)) } } }
                                if !places.isEmpty { Divider() }
                                Button(SettingsWords.chooseFolder) { Task { if let u = await FilePicker.folder(message: SettingsWords.chooseFolderMessage, prompt: SettingsWords.useFolder, startingAt: "/Volumes") { flow.move = .init(to: u.path(percentEncoded: false).trimmedSlash, title: HelperCore.Text.safe(u.lastPathComponent, max: 40)) } } }
                            }
                            .fixedSize().disabled(!isOn || moves).help(isOn ? "" : KeptSaid.t("moveNeedsOn") ?? "")
                            Button(SavedWords.clear) { flow.clears = true }.fixedSize().disabled(moves).help(say("Chats.clear.keeps"))
                        }
                    }
                }
                ForEach(flow.cleared) { ClearedLine(c: $0, flow: flow) }
            }
            .sheet(item: $flow.move) { SavedMoveSheet(ask: $0) }
            .sheet(isPresented: $flow.clears) { SavedClearSheet(flow: flow) }
        }
    }
    /// The places the helper offers for saving, without the one in use.
    private var places: [SetupChoice] { let f = store.field("history.place"); return (f?.choices ?? []).filter { $0.value != f?.value } }
}
@MainActor @Observable final class SavedFlow {
    struct Move: Identifiable { var to: String, title: String; var id: String { to } }
    nonisolated static let key = "saved"
    var move: Move?
    var clears = false
    var cleared: [ClearedHistory] = []
    /// While the page can be seen. It is asked by the page and not by the card, which is not there when all is cleared and must come back for what can be put back.
    func watch(_ s: SettingsStore) async { while !Task.isCancelled, s.isWatched || s.model.isPreview { await load(s); if s.model.isPreview { return }; await s.model.here.pause(8) { cleared.contains { $0.state != "held" } } } }
    func load(_ s: SettingsStore) async {
        guard s.model.isWatched || s.model.isPreview, let d = try? await s.answer("history", ["what": "cleared"]).data?["cleared"], let all = try? Wire.decode([ClearedHistory].self, from: d) else { return }
        let new = all.sorted { $0.at > $1.at }; if new != cleared { Motion.run(Motion.move) { cleared = new } }
    }
    func act(_ s: SettingsStore, _ key: String, _ a: [String: JSONValue]) async -> Bool {
        let ok = await s.run(key, "history-set", a, reloads: false) != nil; s.notes[key] = nil
        await s.look("history"); await load(s); return ok
    }
}
/// What was cleared, until when, and its way back.
private struct ClearedLine: View {
    let c: ClearedHistory, flow: SavedFlow
    @Environment(SettingsStore.self) private var store
    @State private var asks = false
    var body: some View {
        let key = "saved/" + c.id
        SettingsLine(c.state == "deleting" ? KeptSaid.t("deleting") ?? SavedWords.recently : SavedWords.recently, detail, keys: [key], icon: { LineSymbol("trash") }) {
            if c.state == "held" {
                HStack(spacing: 8) {
                    MoreMenu(SavedWords.recently) { Button(SavedWords.deleteNow, role: .destructive) { asks = true } }
                    ActButton(SavedWords.putBack, key: key) { _ = await flow.act(store, key, ["action": "put-back", "id": .string(c.id)]) }
                }
            } else { ProgressView().controlSize(.mini) }
        }
        .confirmationDialog(say("Saved.deleteAsk", c.chats), isPresented: $asks) {
            Button(SavedWords.deleteButton, role: .destructive) { Task { _ = await flow.act(store, key, ["action": "delete-now", "id": .string(c.id)]) } }
        } message: { Text([KeptSaid.t("planClearNow"), KeptSaid.t("clearedElsewhere")].compactMap(\.self).joined(separator: "\n")) }
    }
    private var detail: String {
        let what = SettingsWords.join(say("Count.chats", c.chats), Figures.bytes(c.bytes))
        return switch c.state { case "held": SettingsWords.join(what, say("Saved.until", ChatClear.day(c.until))); case "restoring": SettingsWords.join(what, KeptSaid.t("puttingBack")); case "deleting": what; default: SettingsWords.join(what, KeptSaid.t("clearing")) }
    }
}
/// What a move would do, from the helper's own look at both places. Nothing is touched before the button.
struct SavedMoveSheet: View {
    let ask: SavedFlow.Move
    @Environment(SettingsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var plan: KeptMovePlan?
    @State private var failure: Failure?
    var body: some View {
        SheetFrame(say("Saved.move.title", ask.title)) {
            if let plan { ForEach(SavedWords.move(plan), id: \.text) { SavedNote($0) } }
            else if let failure { ProblemNote(failure) } else { WaitLine(SavedWords.moveCounting).padding(.horizontal, -SettingsLook.pad) }
            if let f = store.problems[SavedFlow.key + "/move"] { ProblemNote(f) }
        } buttons: {
            Button(SettingsWords.cancel, role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            ActButton(SavedWords.moveButton, key: SavedFlow.key + "/move", isMain: true) {
                if await store.run(SavedFlow.key + "/move", "history-set", ["action": "move", "to": .string(ask.to)]) != nil { store.clear(SavedFlow.key + "/move"); await store.look("history"); dismiss() }
            }
            .keyboardShortcut(.defaultAction).disabled(plan.map { $0.problem != nil && $0.problem != "cloud" || $0.files == 0 && $0.already == 0 } ?? true)
        }
        .task {
            do { guard let d = try await store.answer("history", ["what": "move", "to": .string(ask.to)]).data else { throw Failure(.failed, SettingsWords.noPlan) }; let p = try Wire.decode(KeptMovePlan.self, from: d); Motion.run(Motion.fade) { plan = p } }
            catch { let f = SettingsStore.failure(error); failure = Failure(f.code, KeptSaid.words(f.message), fix: f.fix) }
        }
        .onDisappear { store.clear(SavedFlow.key + "/move") }
    }
}
/// Which saved chats go: all, or by age and tool. The words under the choices are the helper's own count, and only what they say can be cleared.
struct SavedClearSheet: View {
    let flow: SavedFlow
    @Environment(SettingsStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var choice = ClearChoice()
    @State private var plan: ClearPlan?
    @State private var failure: Failure?
    static let ages = [30, 90, 180, 365]
    private var tools: [Provider] { let k = store.live["history"]?["kinds"]?.items ?? []; return Provider.allCases.filter { p in k.contains { $0["provider"]?.string == p.rawValue && ($0["found"]?.double ?? 0) > 0 } } }
    var body: some View {
        SheetFrame(SavedWords.clearTitle) {
            SettingsCard {
                SettingsLine(say("Saved.clear.age"), icon: { LineSymbol("calendar") }) {
                    Picker(say("Saved.clear.age"), selection: $choice.days) { Text(say("Saved.clear.anyAge")).tag(Int?.none); ForEach(Self.ages, id: \.self) { Text(say("Saved.clear.older", SavedWords.days($0))).tag(Int?.some($0)) } }.labelsHidden().fixedSize()
                }
                if tools.count > 1 {
                    SettingsLine(say("Saved.clear.tool"), icon: { LineSymbol(Part.history.name) }) {
                        Picker(say("Saved.clear.tool"), selection: Binding { choice.tools.first } set: { choice.tools = $0.map { [$0] } ?? [] }) { Text(say("Saved.clear.anyTool")).tag(String?.none); ForEach(tools, id: \.self) { Text($0.title).tag(String?.some($0.rawValue)) } }.labelsHidden().fixedSize()
                    }
                }
                SettingsLine(say("Saved.clear.last"), plan.flatMap(SavedWords.last), level: choice.lastOnes && (plan?.last.files ?? 0) > 0 ? .fast : .calm, icon: { LineSymbol("exclamationmark.circle") }) { Toggle(say("Saved.clear.last"), isOn: $choice.lastOnes).toggleStyle(.checkbox).labelsHidden() }
                SettingsLine(say("Saved.clear.words"), icon: { LineSymbol("magnifyingglass") }) { Toggle(say("Saved.clear.words"), isOn: $choice.words).toggleStyle(.checkbox).labelsHidden() }
            }
            Group {
                if let plan { VStack(alignment: .leading, spacing: 4) { ForEach(SavedWords.clear(plan), id: \.text) { SavedNote($0) } } }
                else if let failure { ProblemNote(failure) } else { WaitLine(say("Saved.clear.counting")).padding(.horizontal, -SettingsLook.pad) }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
            if let f = store.problems[SavedFlow.key] { ProblemNote(Failure(f.code, KeptSaid.words(f.message), fix: f.fix)) }
        } buttons: {
            Button(SettingsWords.cancel, role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            // Return never clears anything.
            Button(role: .destructive) { clear() } label: { Text(say("Saved.clear.button", plan?.goes.chats ?? 0)).foregroundStyle(.red) }.disabled((plan?.goes.files ?? 0) == 0 || store.running.contains(SavedFlow.key))
        }
        .task(id: choice) { await count() }
    }
    private func count() async {
        let c = choice
        do {
            guard let d = try await store.answer("history", ["what": "clear", "choice": Wire.value(c)]).data else { throw Failure(.failed, SettingsWords.noPlan) }
            let p = try Wire.decode(ClearPlan.self, from: d); guard !Task.isCancelled, c == choice else { return }; failure = nil; Motion.run(Motion.fade) { plan = p }
        } catch { guard !Task.isCancelled, c == choice else { return }; let f = SettingsStore.failure(error); plan = nil; failure = Failure(f.code, KeptSaid.words(f.message), fix: f.fix) }
    }
    /// Only the plan that is on the screen can be done: its mark goes with it.
    private func clear() {
        guard let p = plan, p.choice.asks(choice) else { return }
        Task { if await flow.act(store, SavedFlow.key, ["action": "clear", "choice": Wire.value(p.choice), "mark": .string(p.mark)]) { dismiss() } else { await count() } }
    }
}
extension ClearChoice {
    /// The helper fills in the place; all else must be what the person chose.
    func asks(_ c: ClearChoice) -> Bool { var a = self; a.place = c.place; return a == c }
}
private struct SheetFrame<Content: View, Buttons: View>: View {
    let title: String, content: Content, buttons: Buttons
    init(_ title: String, @ViewBuilder content: () -> Content, @ViewBuilder buttons: () -> Buttons) { self.title = title; self.content = content(); self.buttons = buttons() }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            content
            HStack { Spacer(); buttons }.padding(.top, 4)
        }
        .padding(20).frame(width: 500)
    }
}
struct SavedLine: Equatable { var text: String, level = PanelPicture.Level.calm, isMain = false }
private struct SavedNote: View {
    let line: SavedLine
    init(_ l: SavedLine) { line = l }
    var body: some View { if line.isMain { Text(line.text).font(PanelLook.name.weight(.semibold)).monospacedDigit() } else if line.level == .calm { Text(line.text).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true) } else { PanelNoteLine(text: line.text, level: line.level) } }
}
enum SavedWords {
    static let clear = say("Saved.clear"), putBack = say("Saved.putBack"), recently = say("Saved.recently"), deleteNow = say("Saved.deleteNow"), deleteButton = say("Saved.deleteButton"), clearTitle = say("Saved.clear.title"), moveButton = say("Saved.move.button"), moveCounting = say("Saved.move.counting")
    static func days(_ n: Int) -> String { let d = Date(timeIntervalSince1970: 0); var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return (d..<d.addingTimeInterval(Double(n) * 86400)).formatted(Date.ComponentsFormatStyle(style: .wide, locale: Figures.locale, calendar: c, fields: [.day])) }
    static func time(_ s: Double) -> String { Duration.seconds(s < 60 ? max(1, s.rounded(.up)) : (s / 60).rounded(.up) * 60).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 2).locale(Figures.locale)) }
    /// The same lines the helper gives an agent, in the app's language. What stands in the way is the only one with a colour.
    static func move(_ p: KeptMovePlan) -> [SavedLine] {
        let v = ["files": Figures.number(p.files), "size": Figures.bytes(p.bytes), "from": p.fromTitle, "to": p.toTitle, "time": p.seconds.map(time) ?? ChatWords.dash, "macs": p.others.map { HelperCore.Text.safe($0, max: 30) }.joined(separator: ", "), "free": Figures.bytes(p.free ?? 0), "keep": Figures.bytes(p.keepFree)]
        func t(_ k: String, _ n: Int? = nil) -> String? { KeptSaid.t(k, v, count: n) }
        let stop: String? = switch p.problem { case "same": t("moveSame"); case "inside": t("placeInside"); case "away": t("planMoveAway"); case "full": t("planMoveFull"); case "limit": t("planMoveLimit"); case "names": t("moveNames", p.refused); case "cloud": t("planMoveCloud"); default: nil }
        let isOver = ["same", "inside", "away"].contains(p.problem)
        let facts = isOver ? [] : [p.files == 0 ? t("planMoveNone") : p.seconds == nil ? nil : t("planMove", p.files), p.sharesBlocks && p.files > 0 ? t("planMoveShared") : nil, p.already > 0 && p.files > 0 ? t("planMoveAlready", p.already) : nil, p.others.isEmpty ? nil : t("planMoveOthers"), t("planMoveStays")].compactMap(\.self)
        return (stop.map { [SavedLine(text: $0, level: .fast)] } ?? []) + facts.map { SavedLine(text: $0) }
    }
    /// What goes, and that it can come back. The ones that are nowhere else stand on their own line, beside the choice about them.
    static func clear(_ p: ClearPlan) -> [SavedLine] {
        guard p.goes.files > 0 else { return [SavedLine(text: KeptSaid.t("clearNothing") ?? "")] }
        return [SavedLine(text: SettingsWords.join(say("Count.chats", p.goes.chats), Figures.bytes(p.goes.bytes)), isMain: true), SavedLine(text: say("Saved.clear.held", HelperCore.Text.safe(p.title, max: 40))), p.waiting > 0 ? KeptSaid.t("planClearWaiting", count: p.waiting).map { SavedLine(text: $0) } : nil].compactMap(\.self)
    }
    static func last(_ p: ClearPlan) -> String? { p.last.files > 0 ? say("Saved.clear.lastCount", p.last.chats, Figures.bytes(p.last.bytes)) : nil }
}
