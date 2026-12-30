import Darwin
import Foundation

/// Which checkout a program works in.
public enum WorkFolder {
    /// The folder a program is in now. nil when it has ended or is another user's.
    public static func of(_ pid: Int32) -> String? {
        var v = proc_vnodepathinfo(); let n = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, n) == n else { return nil }
        let p = withUnsafeBytes(of: &v.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }; return p.isEmpty ? nil : p
    }
    /// The nearest folder from here up that holds `.git`. `linked`: a worktree, where `.git` is a file.
    public static func checkout(_ cwd: String, home: String = NSHomeDirectory()) -> (folder: URL, linked: Bool, id: Checkout?)? {
        guard cwd != "/", cwd != home, mayLook(cwd, home: home) else { return nil }
        var u = URL(fileURLWithPath: cwd).standardizedFileURL
        while u.path.count > 1, u.path != home {
            // Itself, and never where it leads: a link can lead to a guarded folder or a drive that is gone.
            var g = stat()
            if lstat(u.appending(path: ".git").path, &g) == 0 {
                let kind = g.st_mode & S_IFMT; var s = stat(); return (u, kind != S_IFDIR && kind != S_IFLNK, stat(u.path, &s) == 0 ? Checkout(device: s.st_dev, file: UInt64(s.st_ino)) : nil)
            }
            u.deleteLastPathComponent()
        }
        return nil
    }
    /// What the `.git` of a worktree says. Whoever made the folder chose what stands there: only an ordinary small file is read, no link is followed, and a pipe is never waited for.
    public static func gitFile(_ top: String) -> String? {
        let fd = open(top + "/.git", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC); guard fd >= 0 else { return nil }; defer { close(fd) }
        var s = stat(); guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, (1...4096).contains(s.st_size) else { return nil }
        var b = [UInt8](repeating: 0, count: 4096); let n = read(fd, &b, b.count); return n > 0 ? String(validating: b.prefix(n), as: UTF8.self) : nil
    }
    /// Looking inside these places could make macOS ask the owner a question, or hang on a lost network drive.
    public static func mayLook(_ path: String, home: String) -> Bool {
        !["/Volumes/", "/Network/", home + "/Desktop", home + "/Documents", home + "/Downloads", home + "/Library/Mobile Documents", home + "/Library/CloudStorage"].contains { path.hasPrefix($0) }
    }
}
