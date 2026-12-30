import Darwin
import Foundation
@testable import HelperCore
import Testing

/// Made-up records in a folder of the test's own.
@Suite struct ExportFileTests {
    static func folder() throws -> URL { let u = FileManager.default.temporaryDirectory.appending(path: "export-test-" + UUID().uuidString); for n in ["work", "out"] { try FileManager.default.createDirectory(at: u.appending(path: n), withIntermediateDirectories: true) }; return u }
    static func filled(_ u: URL, _ length: Int = 100) throws -> ExportFile { let e = try ExportFile(.jsonl, in: u.appending(path: "work")); try e.add((0..<20_000).map { n -> JSONValue in .object(["record": .string("end"), "text": .string("line \(n) " + String(repeating: "x", count: length))]) }); return e }
    static func names(_ u: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: u.path)) ?? []).sorted() }

    /// Power can go at any moment, so at no moment may there be less than all of it under its name.
    @Test func anExportIsNeverSeenHalfWritten() throws {
        final class Seen: @unchecked Sendable { let lock = NSLock(); var least = Int64.max, isOver = false, looks = 0 }
        let u = try Self.folder(), out = u.appending(path: "out"), seen = Seen(), end = DispatchSemaphore(value: 0); defer { try? FileManager.default.removeItem(at: u) }; let e = try Self.filled(u, 1500)
        let t = Thread { let p = out.path + "/chats.jsonl"; while !seen.lock.withLock({ seen.isOver }) { var s = stat(); if lstat(p, &s) == 0 { seen.lock.withLock { seen.least = min(seen.least, s.st_size); seen.looks += 1 } } }; end.signal() }; t.start()
        let r = try e.finish("chats", in: out); usleep(20_000); seen.lock.withLock { seen.isOver = true }; end.wait(); #expect(seen.looks > 0 && seen.least == r.bytes, "\(seen.least) of \(r.bytes)")
        #expect(Self.names(out) == ["chats.jsonl"])
    }
    @Test func anExportIsWholePrivateAndReplacesNothing() throws {
        let u = try Self.folder(), out = u.appending(path: "out"); defer { try? FileManager.default.removeItem(at: u) }; try Data("mine".utf8).write(to: out.appending(path: "chats.jsonl")); try FileManager.default.createSymbolicLink(at: out.appending(path: "chats-2.jsonl"), withDestinationURL: u.appending(path: "elsewhere"))
        let r = try Self.filled(u).finish("chats", in: out), d = try Data(contentsOf: r.url); #expect(r.url.lastPathComponent == "chats-3.jsonl" && Int64(d.count) == r.bytes && d.split(separator: 10).count == 20_000)
        #expect(try Data(contentsOf: out.appending(path: "chats.jsonl")) == Data("mine".utf8)); #expect(!FileManager.default.fileExists(atPath: u.appending(path: "elsewhere").path)); var s = stat(); #expect(lstat(r.url.path, &s) == 0 && s.st_mode & 0o777 == 0o600); #expect(Self.names(out).count == 3 && Self.names(u.appending(path: "work")).isEmpty)
    }
}
