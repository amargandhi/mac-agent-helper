import Foundation

/// Replaces a private file whole. Taking the old one's place is the last step that can fail, so after any failure the old file is still there as it was.
public enum WholeFile {
    /// The steps, by name, for tests to break one of.
    enum Step: Sendable, CaseIterable { case make, write, flush, check, rename }
    @TaskLocal static var breaks: Step?
    /// Runs just before each step, for tests to change the file meanwhile.
    @TaskLocal static var before: (@Sendable (Step) -> Void)?

    /// Something else changed the file, or took it away. That version is where it was.
    public struct Changed: Error {}

    /// `replacing`: what the file held when it was last read or saved. Anything else that is there now stays, and this throws `Changed`.
    public static func save(_ d: Data, to u: URL, replacing old: Data? = nil) throws {
        func holds(_ path: String) -> Data? { try? Data(contentsOf: URL(fileURLWithPath: path)) }
        if let old, holds(u.path) != old { throw Changed() }
        func step(_ s: Step, _ f: () throws -> Bool) throws { before?(s); guard breaks != s else { throw POSIXError(.EIO) }; guard try f() else { throw POSIXError(.init(rawValue: errno) ?? .EIO) } }
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        let new = u.path + ".new-" + UUID().uuidString.prefix(8)
        var fd: Int32 = -1, spare = true; defer { if fd >= 0 { close(fd); if spare { unlink(new) } } }
        try step(.make) { fd = open(new, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600); return fd >= 0 && fchmod(fd, 0o600) == 0 }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        try step(.write) { try h.write(contentsOf: d); return true }
        try step(.flush) { try h.synchronize(); return true }
        try step(.check) { try h.seek(toOffset: 0); return try h.readToEnd() ?? Data() == d }
        try step(.rename) {
            guard let old else { return rename(new, u.path) == 0 }
            // The two change places, so whatever was there last is still in hand to be looked at.
            guard renamex_np(new, u.path, UInt32(RENAME_SWAP)) == 0 else {
                if errno == ENOENT { throw Changed() }
                return errno == ENOTSUP && rename(new, u.path) == 0
            }
            if holds(new) == old { return true }
            spare = renamex_np(new, u.path, UInt32(RENAME_SWAP)) == 0 && holds(new) == d; throw Changed()
        }
    }
}
