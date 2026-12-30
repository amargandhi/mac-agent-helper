import Darwin
import Foundation
import HelperCore
import Synchronization

/// One helper per data folder. The kernel lets go of the lock when the process ends, however it ends.
public enum HelperLock {
    /// The open file that holds it, or nil when another helper has it. Anything else in the way is an error, never "already running".
    ///
    /// `wait`: a helper that ends while it starts a program leaves the lock with that program until it runs, some thousandths of a second, longer on a
    /// busy Mac. The next helper would stop there as the second one, and macOS starts it again only after ten seconds.
    public static func take(_ url: URL, wait: TimeInterval = 0) throws -> Int32? {
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            let e = errno; var s = stat()
            if e == EISDIR || lstat(url.path, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR { throw Failure(.failed, "A folder is in the place of its lock file: \(url.path). Move that folder somewhere else, then open Mac Agent Helper again.") }
            throw Failure(.failed, "Its lock file \(url.path) could not be opened: \(String(cString: strerror(e))). Check that you may write in that folder.")
        }
        let end = DispatchTime.now().uptimeNanoseconds + UInt64(max(0, wait) * 1e9)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let e = errno; if e == EINTR { continue }; if e == EWOULDBLOCK, DispatchTime.now().uptimeNanoseconds < end { usleep(20_000); continue }
            close(fd); if e == EWOULDBLOCK { return nil }
            throw Failure(.failed, "Its lock file \(url.path) could not be locked: \(String(cString: strerror(e))).")
        }
        if url.path == Paths.base.appending(path: "helper.lock").path { let own = OwnFolder(url.path, fd); mine.withLock { $0 = own } }
        return fd
    }
    private static let mine = Mutex<OwnFolder?>(nil)
    /// The folder this helper works in. nil in a program that took no lock there.
    static var own: OwnFolder? { mine.withLock { $0 } }
}

/// Whether the data folder is still the one this helper began with. When somebody clears it, or puts another in its place, the helper would go on for ever in files that
/// no command and no app can reach, and macOS starts no other beside one that runs. It ends then, and the next one makes what is missing.
///
/// Only what is certain counts, three looks in a row: the lock file has lost its last name, or something else stands where it was. A drive that is away, a folder that
/// was only moved, and a question that ends in an error say nothing.
struct OwnFolder: Sendable {
    enum Look: Sendable { case same, lost, unknown }
    private let path: String, lock: Int32, folder: UsedFile?
    private var lost = 0
    static let looks = 3

    private struct UsedFile: Sendable, Equatable {
        let device: dev_t, number: ino_t, names: nlink_t
        init(_ s: stat) { device = s.st_dev; number = s.st_ino; names = s.st_nlink }
        static func == (a: Self, b: Self) -> Bool { a.device == b.device && a.number == b.number }
    }
    /// `lock`: the open file that holds the lock. It must stay open.
    init(_ path: String, _ lock: Int32) { self.path = path; self.lock = lock; folder = Self.at((path as NSString).deletingLastPathComponent).file }
    /// Links are followed, as when the lock was taken.
    private static func at(_ path: String) -> (file: UsedFile?, isGone: Bool) { var s = stat(); return stat(path, &s) == 0 ? (UsedFile(s), false) : (nil, errno == ENOENT) }

    /// Asks the drive, which may never answer.
    func ask() -> Look {
        var s = stat(); guard fstat(lock, &s) == 0 else { return .unknown }; let held = UsedFile(s), now = Self.at(path)
        if let file = now.file { return file == held ? .same : .lost }
        guard now.isGone else { return .unknown }; if held.names == 0 { return .lost }
        // It has a name elsewhere: moved, or on a drive that has another name now. Lost only when another folder is in the place of its own.
        guard let folder, let there = Self.at((path as NSString).deletingLastPathComponent).file else { return .unknown }
        return there == folder ? .unknown : .lost
    }
    /// True when so many looks one after the other said that it is lost.
    mutating func note(_ look: Look) -> Bool { lost = look == .lost ? lost + 1 : 0; return lost >= Self.looks }
}
