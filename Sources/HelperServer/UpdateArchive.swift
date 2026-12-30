import Darwin
import Foundation
import HelperCore

/// Both a fresh extraction and a cached copy must pass the same walk before the plist can be read.
struct UpdateBundle: Sendable {
    let url: URL

    init(in folder: URL) throws {
        guard RealUpdateHands.directory(folder), let all = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
              all.count == 1, let name = all.first, name.hasSuffix(".app") else { throw UpdateTrouble(.signature) }
        url = folder.appending(path: name, directoryHint: .isDirectory)
        try RealUpdateHands.checkTree(url)
    }
}

extension RealUpdateHands {
    private static func relativePath(_ path: Substring) -> Bool {
        guard !path.isEmpty, path.first != "/", !path.contains(Character("\\")) else { return false }
        return !path.split(separator: Character("/")).contains { $0 == ".." }
    }

    func unpack(_ zip: URL, to folder: URL) async throws -> UpdateBundle {
        let fm = FileManager.default
        guard Self.directory(folder), (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true else { throw UpdateTrouble(.other) }
        // Require a complete ZIP directory. Refuse absolute paths before an extractor can silently strip the leading slash.
        let list = await Shell.run("/usr/bin/unzip", ["-Z1", zip.path], timeout: 30, most: 4_000_000)
        let names: [Substring] = list.out.split(separator: "\n")
        guard list.ok, !names.isEmpty, names.allSatisfy(Self.relativePath) else { throw UpdateTrouble(.signature) }

        // macOS bsdtar refuses entries through symlinks and parent paths. Never use -P. Keep the first file at each path.
        let r = await Shell.run("/usr/bin/tar", ["-xkf", zip.path, "-C", folder.path], timeout: 300, most: 1_000_000)
        guard r.ok else { throw UpdateTrouble(r.err.contains("No space left") ? .space : .signature) }
        return try UpdateBundle(in: folder)
    }

    static func directory(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
    }
    /// Only Sparkle needs links, and the command, whose present name is a second name of the program beside it. Each hop of Sparkle's stays below its own folder.
    fileprivate static func checkTree(_ app: URL) throws {
        guard directory(app) else { throw UpdateTrouble(.signature) }
        let fm = FileManager.default, framework = app.path + "/Contents/Frameworks/Sparkle.framework/", second = app.path + "/Contents/MacOS/" + CommandName.now
        var todo = [app.path]
        while let folder = todo.popLast() {
            guard let names = try? fm.contentsOfDirectory(atPath: folder) else { throw UpdateTrouble(.signature) }
            for name in names {
                let path = folder + "/" + name
                var st = stat()
                guard lstat(path, &st) == 0 else { throw UpdateTrouble(.signature) }
                switch st.st_mode & S_IFMT {
                case S_IFDIR: todo.append(path)
                case S_IFREG where st.st_nlink == 1: break
                case S_IFLNK where path.hasPrefix(framework):
                    guard let to = try? fm.destinationOfSymbolicLink(atPath: path), relativePath(to[...]) else { throw UpdateTrouble(.signature) }
                case S_IFLNK where path == second: guard (try? fm.destinationOfSymbolicLink(atPath: path)) == CommandName.earlier else { throw UpdateTrouble(.signature) }
                default: throw UpdateTrouble(.signature)
                }
            }
        }
    }
}
