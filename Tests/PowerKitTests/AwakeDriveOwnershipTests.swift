import Foundation
import Testing
import Synchronization
@testable import PowerKit

@Suite struct AwakeDriveOwnershipTests {
    private struct Fixture {
        let home = FileManager.default.temporaryDirectory.appending(path: "drive-ownership-\(UUID())")
        var root: URL { home.appending(path: "mount") }
        var file: URL { root.appending(path: AwakeDrives.file) }
        var markers: AwakeDriveMarker { AwakeDriveMarker(records: home.appending(path: "receipts")) }
        init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        func dispose() { try? FileManager.default.removeItem(at: home) }
        func reject(_ bytes: Data) throws {
            #expect(markers.touch(root.path)?.contains("not ours") == true)
            markers.clear(root.path)
            #expect(try Data(contentsOf: file) == bytes)
        }
    }

    @Test func neverClaimsAnEmptyFileOrAConvincingMessage() throws {
        let d = try Fixture(); defer { d.dispose() }
        for bytes in [Data(), Data("mine".utf8), Data((AwakeDrives.mark + "1800000000\n").utf8),
                      Data((AwakeDrives.mark + "12345678-ABCD-ABCD-A\n").utf8)] {
            try bytes.write(to: d.file)
            try d.reject(bytes)
        }
    }

    @Test func missingRecordStorageLeavesNoNewEmptyFile() throws {
        let d = try Fixture(); defer { d.dispose() }
        let owner = Data("mine".utf8)
        try owner.write(to: d.markers.records)
        #expect(d.markers.touch(d.root.path) != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: d.root.path).isEmpty)
        #expect(try Data(contentsOf: d.markers.records) == owner)
    }

    @Test func collisionReportsOnlyTheDriveUnavailable() async throws {
        let d = try Fixture(); defer { d.dispose() }
        try Data().write(to: d.file)
        let drives = AwakeDrives(touch: { d.markers.touch($0) }, clear: { d.markers.clear($0) })
        drives.keep(["D": d.root.path])
        defer { drives.keep([:]) }
        for _ in 0..<200 where drives.state("D")?.state == .waiting { try await Task.sleep(for: .milliseconds(10)) }
        #expect(drives.state("D")?.state == .unavailable)
        #expect(drives.state("D")?.note?.contains("not ours") == true)
        #expect(try Data(contentsOf: d.file).isEmpty)
    }

    @Test func restartNeedsTheSameReceiptAndTheSameFile() throws {
        let d = try Fixture(); defer { d.dispose() }
        try #require(d.markers.touch(d.root.path) == nil)
        let bytes = try Data(contentsOf: d.file)
        #expect(bytes.count < 80)
        let stranger = AwakeDriveMarker(records: d.home.appending(path: "other"))
        #expect(stranger.touch(d.root.path) != nil)
        stranger.clear(d.root.path)
        #expect(try Data(contentsOf: d.file) == bytes)
        #expect(d.markers.touch(d.root.path) == nil)
        try FileManager.default.moveItem(at: d.file, to: d.home.appending(path: "original"))
        try bytes.write(to: d.file)
        try d.reject(bytes)
    }

    @Test func editedSuffixAndLinksBlockReuseAndCleanup() throws {
        let d = try Fixture(); defer { d.dispose() }
        try #require(d.markers.touch(d.root.path) == nil)
        let original = try Data(contentsOf: d.file)
        var edited = original
        edited[edited.count - 2] = 33
        let handle = try FileHandle(forWritingTo: d.file)
        try handle.write(contentsOf: edited)
        try d.reject(edited)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: original)
        try handle.close()
        try #require(d.markers.touch(d.root.path) == nil)
        let other = d.home.appending(path: "other")
        try FileManager.default.linkItem(at: d.file, to: other)
        try d.reject(original)
        try FileManager.default.removeItem(at: other)
        try FileManager.default.moveItem(at: d.file, to: other)
        try FileManager.default.createSymbolicLink(at: d.file, withDestinationURL: other)
        try d.reject(original)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: d.file.path) == other.path)
    }

    @Test func wrongVolumeAndReplacedDirectoryAreLeftAlone() throws {
        let d = try Fixture(); defer { d.dispose() }
        let wrong = UUID().uuidString
        #expect(d.markers.touch(d.root.path, drive: wrong) != nil)
        #expect(!FileManager.default.fileExists(atPath: d.file.path))
        try #require(d.markers.touch(d.root.path) == nil)
        d.markers.clear(d.root.path, drive: wrong)
        let bytes = try Data(contentsOf: d.file)
        let old = d.home.appending(path: "old")
        try FileManager.default.moveItem(at: d.root, to: old)
        try FileManager.default.createDirectory(at: d.root, withIntermediateDirectories: false)
        try FileManager.default.moveItem(at: old.appending(path: AwakeDrives.file), to: d.file)
        try d.reject(bytes)
    }

    @Test func aRestartCanRemoveAVerifiedMarker() throws {
        let d = try Fixture(); defer { d.dispose() }
        try #require(d.markers.touch(d.root.path) == nil)
        d.markers.clear(d.root.path)
        #expect(try FileManager.default.contentsOfDirectory(atPath: d.root.path).isEmpty)
    }

    @Test func aLateCleanupCannotRemoveTheNextHoldsMarker() async throws {
        let d = try Fixture(); defer { d.dispose() }
        let started = Mutex(false), gate = DispatchSemaphore(value: 0)
        let drives = AwakeDrives(touch: { d.markers.touch($0) }, clear: { path in
            started.withLock { $0 = true }
            _ = gate.wait(timeout: .now() + 5)
            d.markers.clear(path)
        })
        let path = d.root.path
        drives.keep(["D": path])
        try await waitForOn(drives)
        drives.keep([:])
        for _ in 0..<200 where !started.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        try #require(started.withLock { $0 })
        drives.keep(["D": path])
        #expect(drives.state("D")?.state == .waiting)
        gate.signal()
        try await waitForOn(drives)
        #expect(FileManager.default.fileExists(atPath: d.file.path))
        gate.signal()
        drives.keep([:])
        for _ in 0..<200 where FileManager.default.fileExists(atPath: d.file.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!FileManager.default.fileExists(atPath: d.file.path))
    }

    private func waitForOn(_ drives: AwakeDrives) async throws {
        for _ in 0..<200 where drives.state("D")?.state != .on { try await Task.sleep(for: .milliseconds(10)) }
        try #require(drives.state("D")?.state == .on)
    }
}
