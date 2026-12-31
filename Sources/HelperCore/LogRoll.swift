import Darwin
import Foundation

/// launchd writes the helper's output to two files in Paths.logs and never shortens them.
/// At each start the helper moves one that is over the limit to `.1`, replacing the one before, and goes on writing to a new file under the first name.
/// launchd opens the files for the new process before it runs, so service.sh could only do this when it installs; the helper does it at every start, after a crash too.
public enum LogRoll {
    public static let limit: off_t = 10 * 1024 * 1024
    /// The file and the descriptor launchd gave it, as packaging/service.sh writes the login job.
    public static let logs: [(name: String, fd: Int32)] = [("helper.out.log", STDOUT_FILENO), ("helper.err.log", STDERR_FILENO)]

    /// Call once the helper holds its lock, so no other helper is writing to these.
    public static func atStart(in folder: URL = Paths.logs, limit: off_t = limit) {
        fflush(stdout); fflush(stderr)
        for log in logs { roll(folder.appending(path: log.name), fd: log.fd, limit: limit) }
    }

    /// True if the file was moved. The descriptor is pointed at the new file only when it was writing to the old one: a helper started by hand writes where it was told.
    @discardableResult
    public static func roll(_ file: URL, fd: Int32?, limit: off_t = limit) -> Bool {
        var was = stat()
        guard lstat(file.path, &was) == 0, was.st_mode & S_IFMT == S_IFREG, was.st_size > limit else { return false }
        guard rename(file.path, file.path + ".1") == 0 else { return false }
        var mine = stat()
        guard let fd, fstat(fd, &mine) == 0, mine.st_dev == was.st_dev, mine.st_ino == was.st_ino else { return true }
        let fresh = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, was.st_mode & 0o777)
        guard fresh >= 0 else { return true }       // it goes on writing to .1, as before
        if fresh != fd { dup2(fresh, fd); close(fresh) }
        return true
    }
}
