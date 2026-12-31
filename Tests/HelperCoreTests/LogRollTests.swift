import Darwin
import Foundation
import Testing
@testable import HelperCore

/// launchd's two logs are moved aside at start once they pass 10 MB, and the helper writes on in a new file.
@Suite struct LogRollTests {
    private func folder() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appending(path: "logroll-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); return d
    }
    private func sized(_ u: URL, _ n: off_t) throws { FileManager.default.createFile(atPath: u.path, contents: nil, attributes: [.posixPermissions: 0o644]); #expect(truncate(u.path, n) == 0) }
    private func size(_ u: URL) -> off_t? { var st = stat(); return stat(u.path, &st) == 0 ? st.st_size : nil }

    @Test func overTenMegabytesGoesToDotOneReplacingTheOldOne() throws {
        let d = try folder(); defer { try? FileManager.default.removeItem(at: d) }
        let out = d.appending(path: "helper.out.log"), err = d.appending(path: "helper.err.log")
        try sized(out, LogRoll.limit + 1); try sized(err, LogRoll.limit); try Data("old".utf8).write(to: d.appending(path: "helper.out.log.1"))
        #expect(LogRoll.roll(out, fd: nil)); #expect(!LogRoll.roll(err, fd: nil))
        #expect(size(d.appending(path: "helper.out.log.1")) == LogRoll.limit + 1 && size(out) == nil)
        #expect(size(err) == LogRoll.limit && size(d.appending(path: "helper.err.log.1")) == nil)
        #expect(!LogRoll.roll(d.appending(path: "missing.log"), fd: nil))
    }

    /// The descriptor launchd gave the helper now writes to the new file under the old name.
    @Test func theOpenDescriptorFollowsToTheNewFile() throws {
        let d = try folder(); defer { try? FileManager.default.removeItem(at: d) }
        let log = d.appending(path: "helper.err.log"); try Data(repeating: 65, count: 200).write(to: log)
        let fd = open(log.path, O_WRONLY | O_APPEND); #expect(fd >= 0); defer { close(fd) }
        #expect(LogRoll.roll(log, fd: fd, limit: 100))
        #expect(write(fd, "new\n", 4) == 4)
        #expect(try String(contentsOf: log, encoding: .utf8) == "new\n")
        #expect(size(d.appending(path: "helper.err.log.1")) == 200)
        var st = stat(); #expect(stat(log.path, &st) == 0 && st.st_mode & 0o777 == 0o644)
    }

    /// Started by hand, the helper writes where it was told; the old log is still moved aside.
    @Test func aDescriptorElsewhereIsLeftAlone() throws {
        let d = try folder(); defer { try? FileManager.default.removeItem(at: d) }
        let log = d.appending(path: "helper.out.log"), other = d.appending(path: "terminal"); try Data(repeating: 65, count: 200).write(to: log); try Data().write(to: other)
        let fd = open(other.path, O_WRONLY | O_APPEND); #expect(fd >= 0); defer { close(fd) }
        #expect(LogRoll.roll(log, fd: fd, limit: 100))
        #expect(write(fd, "x", 1) == 1)
        #expect(size(other) == 1 && size(log) == nil && size(d.appending(path: "helper.out.log.1")) == 200)
    }

    /// A link in the logs folder is not followed.
    @Test func aLinkIsNotMoved() throws {
        let d = try folder(); defer { try? FileManager.default.removeItem(at: d) }
        let target = d.appending(path: "elsewhere"), log = d.appending(path: "helper.out.log"); try sized(target, 200)
        try FileManager.default.createSymbolicLink(at: log, withDestinationURL: target)
        #expect(!LogRoll.roll(log, fd: nil, limit: 100)); #expect(size(target) == 200)
    }
}
