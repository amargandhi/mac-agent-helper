import Darwin
import Foundation
import Testing
@testable import HelperCore

@Suite struct PlainFileTests {
    private func folder() throws -> URL { let u = FileManager.default.temporaryDirectory.appending(path: "plain-\(UUID().uuidString)"); try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }

    @Test func itIsWholeAndOnlyForItsOwner() throws {
        let f = try folder(); defer { try? FileManager.default.removeItem(at: f) }; let u = f.appending(path: "a")
        for d in [Data(repeating: 7, count: 300_000), Data("short".utf8), Data()] {
            try PlainFile.write(d, to: u.path); #expect(try Data(contentsOf: u) == d)
            var s = stat(); #expect(lstat(u.path, &s) == 0 && s.st_mode & 0o777 == 0o600)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.path) == ["a"], "nothing is left beside it")
    }
    @Test func aLinkIsNotFollowedAndAMissingFolderIsSaid() throws {
        let f = try folder(); defer { try? FileManager.default.removeItem(at: f) }; let real = f.appending(path: "real"), link = f.appending(path: "link")
        try Data("kept".utf8).write(to: real); try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        #expect(throws: POSIXError.self) { try PlainFile.write(Data("new".utf8), to: link.path) }; #expect(try Data(contentsOf: real) == Data("kept".utf8))
        #expect(throws: POSIXError.self) { try PlainFile.write(Data("new".utf8), to: f.appending(path: "none/a").path) }
    }
}
