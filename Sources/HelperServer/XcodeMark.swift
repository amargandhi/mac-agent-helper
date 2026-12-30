import CryptoKit
import Darwin
import Foundation
import HelperCore

/// What could change a good Xcode answer between checks. If in doubt, leave it to the worker.
struct XcodeMark {
    private let base: String
    private struct Unsafe: Error {}

    static func now(root: String = "/") -> String? {
        try? XcodeMark(base: root == "/" ? "" : root).read()
    }

    /// Foundation leaves the /private out of a home below /private/tmp or /private/var, and what is left begins with one of the links of macOS itself.
    static func home(_ said: String) -> String { ["/tmp/", "/var/"].contains(where: said.hasPrefix) ? "/private" + said : said }

    /// The simulator systems that were put in by hand, for the whole Mac and for this person.
    static func runtimeFolders(_ said: String = NSHomeDirectory()) -> [String] { ["", home(said)].map { $0 + "/Library/Developer/CoreSimulator/Profiles/Runtimes" } }

    /// Even asking about a file inside a link can hang on a drive. Look at each step before the next.
    private func facts(_ path: String) throws -> stat? {
        guard path.hasPrefix("/") else { throw Unsafe() }
        var p = "", s = stat()
        for name in path.split(separator: "/") where name != "." {
            p += "/" + String(name)
            guard name != "..", !["/volumes", "/network", "/system/volumes/data/volumes", "/system/volumes/data/network"].contains(p.lowercased()) else { throw Unsafe() }
            guard lstat(base + p, &s) == 0 else {
                if errno == ENOENT || errno == ENOTDIR { return nil }
                throw Unsafe()
            }
            guard s.st_mode & S_IFMT != S_IFLNK else { throw Unsafe() }
        }
        return s
    }

    private func names(_ path: String) throws -> [String] {
        guard try facts(path) != nil else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: base + path).sorted()
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// simctl rewrites this list even when the systems installed are exactly the same, and its fields then come in another order.
    /// So only what says which system it is and whether it is ready counts. A list in another form counts byte for byte.
    private func images(_ path: String) throws -> String {
        guard let s = try facts(path) else { return "-" }
        let limit = 1_000_000
        guard s.st_mode & S_IFMT == S_IFREG, s.st_size <= limit else { throw Unsafe() }
        let fd = open(base + path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Unsafe() }; defer { close(fd) }
        let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: limit) ?? Data()
        guard data.count == s.st_size else { throw Unsafe() }
        guard let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], let all = list["images"] as? [[String: Any]] else { return digest(data) }
        let lines = all.map { i -> String? in
            guard let id = i["uuid"] as? String, let state = i["state"] as? Int, let r = i["runtimeInfo"] as? [String: Any], let build = r["build"] as? String else { return nil }
            return [id, "\(state)", build, r["bundleIdentifier"] as? String ?? "-"].joined(separator: " ")
        }
        return lines.contains(nil) ? digest(data) : digest(Data(lines.compactMap { $0 }.sorted().joined(separator: "\n").utf8))
    }

    private func read() throws -> String {
        var parts: [String] = []
        func record(_ path: String) throws {
            parts.append(path)
            guard let s = try facts(path) else { parts.append("-"); return }
            parts.append("\(s.st_ino) \(s.st_size)")
            parts.append("\(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec)")
        }

        // On the startup disk /var is itself a link to /private/var.
        let db = base.isEmpty ? "/private/var/db" : "/var/db", link = db + "/xcode_select_link"
        let standard = "/Applications/Xcode.app/Contents/Developer", developer: String
        _ = try facts(db)
        switch SafePath.look(base + link) {
        case .link(let target):
            parts += [link, target]
            developer = !base.isEmpty && target.hasPrefix(base + "/") ? String(target.dropFirst(base.count)) : target
        case .missing:
            parts += [link, "-"]
            developer = try facts(standard) == nil ? "/Library/Developer/CommandLineTools" : standard
        case .other, .denied: throw Unsafe()
        }
        let present = try facts(developer) != nil
        parts += ["developer", developer, present ? "present" : "-"]
        let parent = "/" + developer.split(separator: "/").dropLast().joined(separator: "/")
        var folders: Set<String> = [parent]
        for name in try names("/Applications") where name.hasPrefix("Xcode") && name.hasSuffix(".app") {
            let app = "/Applications/" + name
            parts.append(app); folders.insert(app + "/Contents")
        }
        for folder in folders.sorted() {
            try record(folder + "/version.plist"); try record(folder + "/Info.plist")
        }
        let frameworks = "/Library/Developer/PrivateFrameworks"
        for path in ["/Library/Preferences/com.apple.dt.Xcode.plist", frameworks,
                     frameworks + "/CoreSimulator.framework/Versions/A/Resources/version.plist",
                     "/private/var/db/receipts", "/Library/Apple/System/Library/Receipts"] { try record(path) }

        let simulator = "/Library/Developer/CoreSimulator", list = simulator + "/Images/images.plist"
        parts += [list, try images(list)]
        for path in Self.runtimeFolders() {
            parts.append(path); parts += try names(path)
        }
        let bundle = simulator + "/Cryptex/Images/bundle"
        for name in try names(bundle) {
            // A bundle may itself be a link. Its own date is enough.
            var s = stat()
            guard lstat(base + bundle + "/" + name, &s) == 0 else { throw Unsafe() }
            parts += [bundle + "/" + name, "\(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec)"]
        }
        // shortHash folds case. Keep changes of case in names and link targets visible.
        return Text.shortHash(digest(Data(parts.joined(separator: "\0").utf8)))
    }
}
