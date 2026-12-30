import Foundation

/// Which drives this app may ask anything. The rest are only seen in the list macOS keeps, so they can still be chosen.
public struct DriveWatch: Sendable {
    let choice: JSONValue?, roots: [StorageRoot]
    /// `choice`: the set-up field drives.watch. Nil: nobody has chosen, which is all of them.
    public init(_ choice: JSONValue?, roots: [StorageRoot]) { self.choice = choice; self.roots = roots }
    /// The internal disk is not asked about here: it is always watched. So is a drive that holds chats or copies.
    public func has(_ id: String?, at path: String?) -> Bool {
        guard let w = choice, w != "all" else { return true }
        if roots.contains(where: { r in id != nil && r.driveID == id || path.map { p in r.path == p || r.path.hasPrefix(p.hasSuffix("/") ? p : p + "/") } == true }) { return true }
        if case .array(let ids) = w, let id { return ids.contains(.string(id)) }; return false
    }
}
