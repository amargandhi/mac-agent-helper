import Foundation
import HelperCore

extension SetupPicture {
    /// The list of Macs with everything written out: which Mac each one is, and whether its chats are shared.
    /// So a name found by one search never stands for the Mac another search finds, and a person sees what a yes would do.
    func whole(_ v: JSONValue) -> JSONValue {
        guard case .array(let l) = v else { return v }
        return .array(l.map { m in
            let hosts = Router.macs(m["hosts"]).compactMap(\.string), id = m["id"]?.string ?? m.string
            if let p = config.peers.first(where: { $0.id == id }) ?? config.peers.first(where: { !hosts.isEmpty && Set($0.hosts) == Set(hosts) }) {
                guard case .object(var o) = m else { return value(p) }
                o["id"] = .string(p.id); if o["shareChats"] == nil { o["shareChats"] = .bool(sharing.allows(p)) }; return .object(o)
            }
            if case .object = m { return m }
            return found.first { $0.id == id }.map { .object(["id": .string($0.id), "title": .string($0.title), "hosts": .array($0.hosts.map(JSONValue.string))]) } ?? m
        })
    }
}

extension Router {
    /// One change in one line. For the list of Macs, what is different about it.
    static func line(_ p: SetupChange.Part, was: String) -> String {
        guard p.field == "macs.others", case .array(let new)? = p.after, new.allSatisfy({ $0["title"] != nil }) else { return "\(p.field) = \(show(p.field, p.after))\(was)\(show(p.field, p.before))" }
        func name(_ m: JSONValue) -> String { Say.quote(m["title"]?.string ?? m["id"]?.string ?? "", max: 40) }
        func hosts(_ m: JSONValue) -> String { macs(m["hosts"]).compactMap(\.string).map { Text.safe($0, max: 80) }.joined(separator: ", ") }
        func chats(_ m: JSONValue) -> String { m["shareChats"] == true ? "chats shared" : "chats not shared" }
        let old = macs(p.before); var out: [String] = []
        for m in new {
            guard let o = old.first(where: { $0["id"] == m["id"] && m["id"] != nil }) else { out.append("adds \(name(m)) (\(hosts(m))), \(m["shareChats"] == nil ? "chats as they are now, or not shared for a new Mac" : chats(m))"); continue }
            var d: [String] = []; if o["title"] != m["title"] { d.append("called \(name(m))") }; if o["hosts"] != m["hosts"] { d.append("reached at \(hosts(m))\(was)\(hosts(o))") }
            if (o["shareChats"] == true) != (m["shareChats"] == true) { d.append(chats(m) + was + chats(o)) }; if !d.isEmpty { out.append("\(name(o)) \(d.joined(separator: ", "))") }
        }
        out += old.filter { o in !new.contains { $0["id"] == o["id"] } }.map { "takes off \(name($0))" }
        return "macs.others: " + (out.isEmpty ? "another order" : out.joined(separator: "; "))
    }

    /// A folder on a drive that stops replying would hold up every later choice.
    func checkFolder(_ r: StorageRoot) async throws {
        guard let c = s.copies else { return }; let name = Say.quote(r.title, max: 40), f = hub.desk.folders
        guard f.begin(r.id) else { throw Failure(.failed, "\(name) is still being tested. Nothing was changed.", fix: "Check its drive, then try again.", retry: "safe") }
        do { try await within(hub.desk.folderPatience, on: Lanes.look) { defer { f.end(r.id) }; try await c.check(r) } }
        catch is DeadlinePassed { throw Failure(.failed, "\(name) did not reply in time. Nothing was changed.", fix: r.kind == .local ? "Check its drive, then try again." : "macOS may be asking on this Mac's screen whether Mac Agent Helper may use the drive: choose Allow. Then try again.", retry: "safe") }
    }

    // MARK: The id of a folder
    /// An id is never given to another folder, or undoing an older change would send copies to a place nobody chose.
    func freeRootID(_ id: String, _ path: String) async throws -> String {
        guard let was = try await ctx.db.get("root.was." + id), was != Self.tidyPath(path) else { return id }; return id + "-" + Text.shortHash(path)
    }
    func usedRootID(_ r: StorageRoot) async throws { try await ctx.db.set("root.was." + r.id, Self.tidyPath(r.path)) }
    private static func tidyPath(_ p: String) -> String { var p = URL(fileURLWithPath: p).standardizedFileURL.path; while p.count > 1, p.hasSuffix("/") { p.removeLast() }; return p }
}
