import SwiftUI
import HelperCore

/// The saved copies of some chats, before a person says yes to clearing them. The helper made the plan, and only this plan can be done.
struct ChatClear: Equatable {
    var chats: Int, plan: ClearPlan
    var words: String {
        let p = plan, v = ["files": Figures.number(p.goes.files), "place": Text.safe(p.title, max: 40), "size": Figures.bytes(p.goes.bytes), "from": Self.day(p.from), "to": Self.day(p.to)]
        return [KeptSaid.t("planClear", v, count: p.goes.chats), p.last.files > 0 ? KeptSaid.t("planClearLastToo", ["size": Figures.bytes(p.last.bytes)], count: p.last.chats) : nil, KeptSaid.t("planClearHeld", v), say("Chats.clear.keeps")].compactMap(\.self).joined(separator: "\n")
    }
    /// It goes to Recently deleted in one step, and other copies of it are left.
    func canComeBack(_ place: CopyPlace?) -> Bool { plan.last.files == 0 && place?.connected == true && place?.id == plan.place }
    static func day(_ d: Date?) -> String { d.map { $0.formatted(Date.FormatStyle(locale: Figures.locale).day().month(.abbreviated).year()) } ?? ChatWords.dash }
}
/// What went to Recently deleted, with its way back.
struct ChatCleared: Equatable { var id: String, words: String, isHeld: Bool
    init(_ c: ClearedHistory) { id = c.id; isHeld = c.state == "held"
        // On a drive that is away it is done when the drive is back.
        words = KeptSaid.t(isHeld ? "clearedHeld" : "clearedLater", ["place": Text.safe(c.title, max: 40), "date": ChatClear.day(c.until)], count: isHeld ? c.chats : nil) ?? "" } }

extension ChatStore {
    /// Only this Mac's own chats, and only when something is saved at all.
    func canClear(_ ids: Set<String>) -> Bool { !ids.isEmpty && (dash.reads.copies?.value?.counts.versions ?? 0) > 0 && ids.allSatisfy { known($0).map { $0.mac == nil || $0.mac == names.me } ?? false } }
    /// Clears at once what one click puts back, as a review goes and as the Finder moves something to the Bin. It asks first where that click would come too late: the last copy there is, and a drive that is away.
    func askToClear(_ ids: Set<String>) {
        dash.actions.clear("project"); let own = Set(ids.compactMap { known($0) }.map { $0.chat ?? $0.run }).sorted(); guard !own.isEmpty, !dash.model.pretends("history", ["what": "clear"]) else { return }
        later { [self] in
            do {
                var c = ClearChoice(); c.chats = own; var p = try await plan(c)
                // The last copy there is goes only when it is said so, and the question says it.
                if p.last.files > 0 { c.lastOnes = true; p = try await plan(c) }
                guard p.goes.files > 0 else { return dash.actions.say(say("Chats.clear.none"), beside: "project") }
                let all = ChatClear(chats: own.count, plan: p); if all.canComeBack(dash.reads.copies?.value?.place) { clear(all) } else { clearing = all }
            } catch { dash.actions.say(KeptSaid.words(AppModel.words(error)), beside: "project") }
        }
    }
    private func plan(_ c: ClearChoice) async throws -> ClearPlan {
        guard let d = try await dash.model.ask("history", ["what": "clear", "choice": Wire.value(c)]).data else { throw Failure(.failed, DashWords.noReadingsSent) }; return try Wire.decode(ClearPlan.self, from: d)
    }
    func clear(_ c: ChatClear) {
        clearing = nil; guard !dash.model.pretends("history-set", ["action": "clear"]) else { return }
        keep(["action": "clear", "choice": Wire.value(c.plan.choice), "mark": .string(c.plan.mark)]) { [self] d in moved = nil; cleared = (try? Wire.decode(ClearedHistory.self, from: d)).map(ChatCleared.init) }
    }
    func undoClear() { guard let c = cleared else { return }; cleared = nil; guard !dash.model.pretends("history-set", ["action": "put-back"]) else { return }; keep(["action": "put-back", "id": .string(c.id)]) { _ in } }
    private func keep(_ a: [String: JSONValue], then done: @escaping @MainActor (JSONValue) -> Void) {
        later { [self] in
            do { let r = try await dash.model.ask("history-set", a); if let d = r.data { done(d) } else { dash.actions.say(KeptSaid.words(r.text), beside: "project") } } catch { dash.actions.say(KeptSaid.words(AppModel.words(error)), beside: "project") }
            await dash.reads.loadCopies(); draw()
        }
    }
}
extension View {
    /// The question before saved copies go.
    func asksToClear(_ chats: ChatStore) -> some View {
        confirmationDialog(say("Chats.clear.ask", chats.clearing?.chats ?? 1), isPresented: Binding { chats.clearing != nil } set: { if !$0 { chats.clearing = nil } }, presenting: chats.clearing) { c in
            Button(say("Chats.clear.yes"), role: .destructive) { chats.clear(c) }
        } message: { Text($0.words) }
    }
}
