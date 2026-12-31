import Foundation

/// The same drive as two Macs name it.
///
/// A network share's ID comes from how that Mac mounted it, so one share can be `net:192.0.2.49/Team_Drive` on one Mac and
/// `net:nas-1._smb._tcp.local/Team_Drive` on another. Only for comparing across Macs: on one Mac its own ID stays the only proof
/// that a folder is on the drive that was chosen.
public enum DriveIdentity {
    /// The share name of a network drive ID, in lower case: what comes after its last slash. Nil for any other ID.
    public static func share(_ id: String) -> String? {
        guard id.lowercased().hasPrefix("net:") else { return nil }
        let rest = id.dropFirst(4), name = rest.split(separator: "/").last.map(String.init) ?? ""
        return name.isEmpty || !rest.contains("/") ? nil : name.lowercased()
    }

    /// The drive among another Mac's `drives` that is `id` from this one: the very same ID, or else, for a network share, the only network
    /// drive there with the same share name and the same size (`size`, this Mac's total bytes). Two there with that name, a size that is
    /// not known on either side, or another size, and none is taken for it. Found in review: a share name alone took one server for another.
    public static func sameShare(_ id: String, size: Int64?, in drives: [DriveInfo]) -> DriveInfo? {
        if let d = drives.first(where: { $0.id.lowercased() == id.lowercased() }) { return d }
        guard let s = share(id), let size, size > 0 else { return nil }
        let named = drives.filter { $0.kind == .network && share($0.id) == s && $0.spaceKnown != false && $0.totalBytes == size }
        return named.count == 1 ? named[0] : nil
    }
    /// The same, for a drive this Mac has.
    public static func sameShare(_ d: DriveInfo, in drives: [DriveInfo]) -> DriveInfo? { sameShare(d.id, size: d.spaceKnown == false ? nil : d.totalBytes, in: drives) }
}
