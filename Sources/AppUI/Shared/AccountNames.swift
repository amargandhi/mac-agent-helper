import Foundation
import HelperCore

/// What an account is called on every screen: its owner's label, else the shortest name that tells it apart. Never an address, a Mac, a host or a hash.
enum AccountNames {
    static func short(_ all: [AccountUsage]) -> [String: String] {
        var out: [String: String] = [:]
        for (p, mine) in Dictionary(grouping: all, by: \.provider) {
            let parts = mine.map { Address(Text.safe($0.displayName, max: 320)) }
            for (i, a) in mine.enumerated() {
                guard let me = parts[i] else { out[a.id] = Text.safe(a.displayName, max: 60); continue }
                if mine.count == 1 { out[a.id] = p.title; continue }
                let others = parts.enumerated().filter { $0.offset != i }.compactMap(\.element), labels = Set(mine.indices.filter { parts[$0] == nil }.map { mine[$0].displayName.lowercased() })
                // The first of these that no other account of this provider could be called as well.
                let ways: [(String, (Address) -> Bool)] = (others.isEmpty ? [] : me.words).filter { w in w.count > 2 && !others.contains { $0.words.contains(w) } }.sorted { $0.count > $1.count }.prefix(1).map { w in (Self.title([w]), { $0.words.contains(w) }) }
                    + [(Self.title(me.words), { $0.words == me.words }), (Self.title([me.place]), { $0.place == me.place })] + (me.extra.isEmpty ? [] : [(Self.title(me.words) + " " + me.extra, { $0.extra == me.extra && $0.words == me.words }), (me.extra, { $0.extra == me.extra })])
                let one = ways.first { w in !w.0.isEmpty && !labels.contains(w.0.lowercased()) && !others.contains(where: w.1) }?.0
                out[a.id] = one ?? Self.title(me.words) + " " + me.place
            }
        }
        return out
    }
    /// "sam.home", "example" and what the helper added to tell two of one address apart.
    private struct Address: Equatable {
        var words: [String], place: String, extra: String
        init?(_ s: String) {
            let first = s.prefix { $0 != " " }; guard let at = first.firstIndex(of: "@"), at != first.startIndex else { return nil }
            words = first[..<at].split { ".-_+".contains($0) }.map { $0.lowercased() }; if words.isEmpty { words = [String(first[..<at])] }
            place = first[first.index(after: at)...].split(separator: ".").first.map(String.init) ?? ""
            extra = s.dropFirst(first.count).trimmingCharacters(in: CharacterSet(charactersIn: " ()"))
        }
    }
    private static func title(_ w: [String]) -> String { w.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ") }
}
extension AppModel {
    /// A name changed where it stands, on every Mac at once. Kind is account, mac, drive or project. Empty gives the first name back. False: it could not be kept.
    func rename(_ kind: String, _ id: String, to name: String) async -> Bool {
        guard !pretends("organise", ["action": "name", "kind": .string(kind), "id": .string(id), "name": .string(name)]) else { return true }
        do {
            let a = try await reply(to: request("organise", ["action": "name", "kind": .string(kind), "id": .string(id), "name": .string(name), "why": "Named in the app"]), timeout: AppModel.patience("organise"))
            await refreshAfterChange(); return a.error == nil && a.outcome != .notDone
        } catch { return false }
    }
}
