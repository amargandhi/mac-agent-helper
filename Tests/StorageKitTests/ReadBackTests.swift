import Darwin
import Foundation
import Testing
@testable import StorageKit

struct ReadBackTests {
    /// A copy still sitting in memory proves nothing about the drive, so opening it to check it must drop what is there.
    @Test func aCopyIsReadBackFromTheDriveNotFromMemory() throws {
        let p = FileManager.default.temporaryDirectory.path + "/" + UUID().uuidString; defer { unlink(p) }
        let out = try File(p, O_RDWR | O_CREAT | O_EXCL); try Data(repeating: 7, count: 3_000_000).withUnsafeBytes { try out.write($0, at: 0) }; try out.settle()
        #expect(inMemory(p) > 0); let back = try File(p, O_RDONLY, noCache: true, ours: true); #expect(inMemory(p) == 0); #expect(try back.info.size == 3_000_000)
    }
    /// Even if it were used on a file that is being written, nothing may go missing.
    @Test func droppingWhatIsInMemoryNeverLosesAWrite() throws {
        let p = FileManager.default.temporaryDirectory.path + "/" + UUID().uuidString; defer { unlink(p) }
        let out = try File(p, O_RDWR | O_CREAT | O_EXCL); var all = Data()
        for i in 0..<400 { let d = Data("line \(i) \(String(repeating: "x", count: i * 7))\n".utf8); all += d; try d.withUnsafeBytes { try out.write($0, at: nil) }; _ = try File(p, O_RDONLY, noCache: true, ours: true) }
        #expect(try Data(contentsOf: URL(fileURLWithPath: p)) == all)
    }
    /// The drive took the bytes and could not write them after all. A drive that does not know the question is no such drive.
    @Test func aWriteThatFailsLaterIsNotPassedOver() { #expect(File.isWritten(0, EIO)); for e in [EIO, ENOSPC, EDQUOT, ESTALE, ETIMEDOUT, ENOMEM] { #expect(!File.isWritten(-1, e)) }; for e in [EINVAL, ENOTSUP] { #expect(File.isWritten(-1, e)) } }
    private func inMemory(_ p: String) -> Int {
        let f = open(p, O_RDONLY); defer { close(f) }; var s = stat(); fstat(f, &s); let n = Int(s.st_size), page = Int(getpagesize())
        guard n > 0, let m = mmap(nil, n, PROT_READ, MAP_SHARED, f, 0), m != MAP_FAILED else { return -1 }; defer { munmap(m, n) }
        var v = [CChar](repeating: 0, count: (n + page - 1) / page); guard mincore(m, n, &v) == 0 else { return -1 }
        return v.filter { $0 & 1 != 0 }.count
    }
    @Test func aCountIsTheSameAsAListAndNeverPartial() throws {
        let fm = FileManager.default, d = fm.temporaryDirectory.appending(path: "storagekit-" + UUID().uuidString); defer { chmod(d.appending(path: "shut").path, 0o700); try? fm.removeItem(at: d) }
        for i in 0..<40 { let f = d.appending(path: "p\(i % 4)/\(i).jsonl"); try fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(count: i).write(to: f) }
        try fm.createSymbolicLink(at: d.appending(path: "link"), withDestinationURL: d.appending(path: "p0"))
        let all = try FS.walk(d.path).filter { $0.e.kind == .file }, n = try FS.total(d.path)
        #expect(n.files == 40 && all.count == 40 && n.bytes == 780 && all.reduce(0) { $0 + $1.e.size } == 780)
        try fm.createDirectory(at: d.appending(path: "shut"), withIntermediateDirectories: false); chmod(d.appending(path: "shut").path, 0)
        #expect(throws: (any Error).self) { try FS.total(d.path) }
    }
}
