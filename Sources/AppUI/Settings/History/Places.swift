import Foundation
import HelperCore

/// Somewhere files can be kept: a connected drive or a folder the owner chose. A drive that is not in the list yet is added when it is first chosen.
struct Place: Identifiable, Equatable {
    var id: String, title: String, kind: StorageRoot.Kind, root: StorageRoot?, drive: DriveInfo?
    /// A network drive can lose a chat that is in use, so it is only ever offered for copies.
    var holdsChats: Bool { kind != .network }
    /// For a chosen place, from what the helper says about it. A folder nobody knows is only a folder.
    static func symbol(_ place: String?, _ note: String?) -> String { place == nil ? "folder.badge.questionmark" : note?.hasPrefix("network") == true ? Symbols.networkDrive : note?.hasPrefix("external") == true ? Symbols.externalDrive : "folder" }
    var isHere: Bool { drive?.mountPath != nil }
    var symbol: String { switch kind { case .local: "folder"; case .external: Symbols.drive(.external, drive?.medium); case .network: Symbols.networkDrive } }

    static func all(_ roots: [StorageRoot], _ drives: [DriveInfo]) -> [Place] {
        // A drive has one name everywhere, the one its owner gave it. A folder on this Mac keeps its own.
        let known = roots.map { r in let d = drives.first { $0.id == r.driveID }; return Place(id: r.id, title: d?.label ?? r.title, kind: r.kind, root: r, drive: d ?? (r.kind == .local ? PlaceMatch.drive(holding: r.path, in: drives) : nil)) }
        let new = drives.filter { d in
            guard d.kind != .internal, let m = d.mountPath else { return false }
            return !roots.contains { $0.driveID == d.id || $0.path == m || $0.path.hasPrefix(m + "/") }
        }
        return known + new.map { Place(id: $0.id, title: $0.label ?? $0.name, kind: $0.kind == .network ? .network : .external, root: nil, drive: $0) }
    }
}
enum PlaceMatch {
    /// The drive with the longest mount path that holds this folder.
    static func drive(holding path: String, in drives: [DriveInfo]) -> DriveInfo? {
        drives.filter { d in d.mountPath.map { $0 == "/" || path == $0 || path.hasPrefix($0 + "/") } ?? false }.max { ($0.mountPath?.count ?? 0) < ($1.mountPath?.count ?? 0) }
    }
    static func kind(of path: String, drive: DriveInfo?) -> StorageRoot.Kind {
        switch drive?.kind { case .network: .network; case .external: .external; default: path.hasPrefix("/Volumes/") ? .external : .local }
    }
}
extension SettingsStore {
    var places: [Place] { Place.all(roots, me?.drives ?? []) }

    /// The folder on a drive, made and tested by the helper the first time.
    func root(for p: Place, key: String) async -> StorageRoot? {
        if let r = p.root { return r }
        guard let d = p.drive, let mount = d.mountPath else { return nil }
        return await add(key, title: p.title, kind: p.kind, drive: d, path: URL(filePath: mount).appending(path: "AgentHelper").path(percentEncoded: false))
    }
    func chooseFolder(key: String) async -> StorageRoot? {
        guard let u = await FilePicker.folder(message: SettingsWords.chooseFolderMessage, prompt: SettingsWords.useFolder, startingAt: "/Volumes") else { return nil }
        let raw = u.path(percentEncoded: false), path = raw.count > 1 && raw.hasSuffix("/") ? String(raw.dropLast()) : raw, drives = me?.drives ?? [], d = PlaceMatch.drive(holding: path, in: drives)
        if let old = roots.first(where: { o in o.path == path && (o.driveID == nil || d == nil || o.driveID!.lowercased() == d!.id.lowercased()) }) { return old }      // or another drive with the same name
        let whole = d?.mountPath == path && d?.kind != .internal   // files never land loose at the top of a drive
        return await add(key, title: d.map { $0.kind == .internal ? u.lastPathComponent : $0.label ?? $0.name } ?? u.lastPathComponent, kind: PlaceMatch.kind(of: path, drive: d), drive: d, path: whole ? path + "/AgentHelper" : path)
    }
    private func add(_ key: String, title: String, kind: StorageRoot.Kind, drive: DriveInfo?, path: String) async -> StorageRoot? {
        var args: [String: JSONValue] = ["title": .string(title), "kind": .string(kind.rawValue), "path": .string(path)]
        if let drive { args["drive_id"] = .string(drive.id) }
        guard let a = await run(key, "storage-root-add", args) else { return nil }
        clear(key); return a.data.flatMap { try? Wire.decode(StorageRoot.self, from: $0) } ?? roots.first { $0.path == path }
    }
}
