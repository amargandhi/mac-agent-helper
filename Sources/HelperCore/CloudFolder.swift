import Foundation

/// Is a folder copied to a cloud company? Whatever is saved there is uploaded.
public enum CloudFolder {
    /// Folder names these companies' own apps use, also with something after it: "Dropbox (Studio)", "OneDrive - Studio".
    private static let names = ["dropbox", "google drive", "googledrive", "onedrive", "icloud drive", "icloud drive (archive)", "box sync", "pcloud drive", "proton drive"]
    /// The folder need not be there yet: then the ones above it are looked at. Links are followed. Only names are read, and what macOS says of each folder, never a file.
    public static func holds(_ path: String) -> Bool {
        let there = existing(path), real = URL(fileURLWithPath: there).resolvingSymlinksInPath().path, rest = path.dropFirst(there.count)
        if [path, real + rest].contains(where: isNamed) { return true }
        var u = URL(fileURLWithPath: real)
        while u.path != "/" { if FileManager.default.isUbiquitousItem(at: u) { return true }; u.deleteLastPathComponent() }      // Desktop and Documents can be in iCloud Drive without the path saying so
        return false
    }
    /// macOS keeps iCloud Drive in one folder of the Library and every other company's in the other.
    public static func isNamed(_ path: String) -> Bool {
        let parts = path.lowercased().split(separator: "/").map(String.init)
        if zip(parts, parts.dropFirst()).contains(where: { $0 == "library" && ["mobile documents", "cloudstorage"].contains($1) }) { return true }
        return parts.contains { p in names.contains { p == $0 || p.hasPrefix($0 + " (") || p.hasPrefix($0 + " - ") } }
    }
    private static func existing(_ path: String) -> String {
        var p = path; while p.count > 1, !FileManager.default.fileExists(atPath: p) { p = (p as NSString).deletingLastPathComponent; if p.isEmpty { return "/" } }
        return p == "/" ? "" : p
    }
}
