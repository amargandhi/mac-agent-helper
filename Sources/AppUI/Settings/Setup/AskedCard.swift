import SwiftUI
import HelperCore
import struct SwiftUI.Text

extension SetupReport {
    /// Choices an agent may not make itself, waiting for one yes. Everything else about a request is history.
    var waiting: SetupRequest? { asked.flatMap { $0.isOpen ? $0 : nil } }
    /// Stop or Try again, for the set-up on the screen only. By the time of the click it may be over and another one running.
    static func about(_ action: String, _ p: SetupProgress?, _ asked: SetupRequest? = nil) -> [String: JSONValue] {
        var a: [String: JSONValue] = ["action": .string(action)]
        if let asked { a["agent"] = .string(asked.by); a["run"] = asked.run.map(JSONValue.string); a["id"] = .string(asked.id) }
        if let p, asked == nil || asked?.by == p.agent && asked?.run == p.run { a["agent"] = .string(p.agent); a["run"] = p.run.map(JSONValue.string); a["started_at"] = Wire.value(p.startedAt) }
        return a
    }
}
/// What an agent asks for, each choice as it is and as it would be. The yes covers exactly this list, and the agent's level stays the same.
struct AskedCard: View {
    @Environment(SettingsStore.self) private var store
    static let key = "asked"
    var body: some View {
        if let a = store.report?.waiting {
            SettingsCard(a.from != nil || ["unknown", "owner", ""].contains(a.by) ? SetupWord.unnamedAsks(a.fields.count) : SettingsWords.asksFor(SettingsWords.agent(a.by), a.fields.count), note: SettingsWords.note(same: (a.same ?? []).map { store.field($0.field)?.title ?? HelperCore.Text.safe($0.field, max: 40) })) {
                ForEach(a.fields, id: \.field) { p in
                    let f = store.field(p.field), now = FieldWords.exact(p.before, f), new = FieldWords.exact(p.after, f)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(f?.title ?? HelperCore.Text.safe(p.field, max: 40))
                        if let d = FieldWords.difference(p.before, p.after) { ForEach(d, id: \.self) { Text($0) } } else { Text(Beside.after(SettingsWords.nowIs, now)).foregroundStyle(PanelLook.quiet); Text(Beside.after(SettingsWords.wouldBe, new)) }
                    }
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, SettingsLook.pad).padding(.vertical, 8).accessibilityElement(children: .combine)
                }
                // An agent may only ask for this. The yes given here means the same as the one in Settings, so it says the same.
                if a.sharesMore { SharingWarning().padding(.horizontal, SettingsLook.pad).padding(.vertical, 8) }
                if let p = store.problems[Self.key] { ProblemNote(p.code == .notMet ? Failure(.notMet, SettingsWords.changedElsewhere) : p).padding(.horizontal, SettingsLook.pad).padding(.bottom, 6) }
                HStack(spacing: 10) {
                    Spacer(); RowButton(SettingsWords.cancel) { Task { await store.answer(a, "decline") } }
                    ActButton(SettingsWords.applyChoices, key: Self.key, isMain: true) { await store.answer(a, "approve") }
                }
                .disabled(a.state == .saving || store.running.contains(Self.key)).padding(.horizontal, SettingsLook.pad).padding(.top, 10).padding(.bottom, 10)
            }
        }
    }
}
extension SetupRequest {
    /// It turns sharing chats on, or names a Mac to share with that was not named before.
    var sharesMore: Bool {
        fields.contains { f in
            if f.field == SettingsStore.sharing { return f.after == true && f.before != true }
            guard f.field == SettingsStore.others else { return false }
            func with(_ v: JSONValue?) -> Set<String> { Set((v?.items ?? []).filter { $0["shareChats"]?.bool == true }.map { $0["id"]?.string ?? $0["title"]?.string ?? "" }) }
            return !with(f.after).isSubset(of: with(f.before))
        }
    }
}
extension SettingsStore {
    /// The answer names the list on screen, so it never counts for one that changed since. Then the new one is shown.
    func answer(_ a: SetupRequest, _ word: String) async {
        let r = await run(AskedCard.key, "setup-set", ["action": .string(word), "id": .string(a.id)])
        if r == nil { if !model.isPreview { await loadReport() } }
        else if r!.outcome == .partial { fail(AskedCard.key, Failure(.failed, HelperCore.Text.safe(r!.text, max: 300))) }
    }
}
extension FieldWords {
    /// What changes in a list of Macs, one Mac on each line. nil for anything that is not such a list.
    static func difference(_ a: JSONValue?, _ b: JSONValue?) -> [String]? {
        guard case .array(let new) = b, let old = a.map({ v -> [JSONValue]? in if case .array(let x) = v { x } else { v == .null ? [] : nil } }) ?? [], !(old + new).isEmpty, (old + new).allSatisfy({ if case .object = $0 { true } else { false } }) else { return nil }
        func id(_ v: JSONValue) -> String { v["id"]?.string ?? v["title"]?.string ?? "" }
        var out: [String] = []
        for m in new {
            guard let was = old.first(where: { id($0) == id(m) }) else { out.append(SettingsWords.adds(exact(m, nil))); continue }
            if was != m { out.append(SettingsWords.changes(exact(was, nil), exact(m, nil))) }
        }
        out += old.filter { o in !new.contains { id($0) == id(o) } }.map { SettingsWords.removes(exact($0, nil)) }
        return out.isEmpty ? nil : out
    }
    /// All of a value, for a person who is asked to say yes to it.
    static func exact(_ v: JSONValue?, _ f: SetupField?) -> String {
        func one(_ v: JSONValue) -> String {
            if let t = f?.choices?.first(where: { $0.value == v })?.title { return HelperCore.Text.safe(t, max: 80) }
            guard case .object(let o) = v else { return v.string.map { SettingsWords.quote($0, max: 30) } ?? value(v, nil) ?? SettingsWords.none }
            if let t = o["title"]?.string { return SettingsWords.join(SettingsWords.quote(t, max: 40), o["hosts"].map { $0.items.compactMap(\.string).map { HelperCore.Text.safe($0, max: 60) }.joined(separator: ", ") }, o["shareChats"]?.bool.map { $0 ? SettingsWords.copiesOn : SettingsWords.copiesOff }) }
            return SettingsWords.list(o.sorted { $0.key < $1.key }.map { "\(HelperCore.Text.safe($0.key, max: 60)): \(one($0.value))" })
        }
        return switch v {
        case nil, .null: SettingsWords.none
        case .array(let a): a.isEmpty ? SettingsWords.none : a.map(one).joined(separator: ", ")
        case .number, .bool: value(v!, f) ?? SettingsWords.none
        case .string(let s): f?.choices?.contains { $0.value == v } == true ? one(v!) : SettingsWords.quote(s, max: 300)
        case .object: one(v!)
        }
    }
}
