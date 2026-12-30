import Foundation
import Testing
import HelperCore
@testable import HelperServer

struct UnknownStoreSizeTests {
    private let counted = Date(timeIntervalSince1970: 1_800_000_000)
    private let tried = Date(timeIntervalSince1970: 1_800_000_600)

    private func status(known: Bool?, bytes: Int64 = 0, message: String = "") -> StoreStatus {
        let spec = StoreSpec(id: "synthetic", tool: .codex, title: "Chats", path: "/synthetic")
        return StoreStatus(spec: spec, phase: .original, rootID: nil, resolvedPath: spec.path,
                           bytes: bytes, files: bytes > 0 ? 1 : 0, keptOriginal: nil, progress: nil,
                           health: .ok, message: message, sizeKnown: known)
    }

    @Test func firstFailureAndEmptyFolderAreDifferentOnTheWire() throws {
        var missing = status(known: false, message: "Could not read the folder.")
        missing.countAttempt = tried
        let unknown = try Wire.decode(StoreStatus.self, from: Wire.value(missing))
        #expect(unknown.sizeKnown == false)
        #expect(unknown.countedAt == nil)
        #expect(unknown.countAttempt == tried)
        let line = Say.store(unknown, prefix: "Mini · ")
        #expect(line.contains("Mini · Chats, size unknown"))
        #expect(line.contains(Text.bytes(0)) == false)
        #expect(line.contains("Could not read the folder."))

        var empty = status(known: true)
        empty.countedAt = counted
        empty.countAttempt = counted
        let zero = try Wire.decode(StoreStatus.self, from: Wire.value(empty))
        #expect(zero.isUncounted == false)
        #expect(Say.store(zero, prefix: "").contains(Text.bytes(0)))
    }

    @Test func failedRefreshKeepsTheLastMeasuredSizeAndBothDates() throws {
        var retained = status(known: true, bytes: 12_000_000, message: "Size check failed. Last counted yesterday.")
        retained.countedAt = counted
        retained.countAttempt = tried
        let data = try Wire.encoder().encode(retained)
        let reading = try Wire.decoder().decode(StoreStatus.self, from: data)
        #expect(reading == retained)
        let line = Say.store(reading, prefix: "")
        #expect(line.contains(Text.bytes(retained.bytes)))
        #expect(line.contains("Last counted yesterday."))

        struct OldReader: Decodable { let bytes: Int64, files: Int, message: String }
        let old = try Wire.decoder().decode(OldReader.self, from: data)
        #expect(old.bytes == retained.bytes)
        #expect(old.files == retained.files)
        #expect(old.message == retained.message)
    }

    @Test func olderHelpersUseTheMarkerUnlessTheFlagIsPresent() throws {
        let marker = "On a drive. Its size has not been counted yet."
        let wire = Wire.value(status(known: nil, message: marker))
        #expect(wire["sizeKnown"] == nil)
        #expect(wire["countedAt"] == nil)
        #expect(wire["countAttempt"] == nil)
        var old = try Wire.decode(StoreStatus.self, from: wire)
        #expect(old.isUncounted)
        #expect(Say.store(old, prefix: "").contains(Text.bytes(0)) == false)
        old.sizeKnown = true
        #expect(old.isUncounted == false)
        #expect(status(known: nil, message: "In its original place.").isUncounted == false)
        #expect(status(known: nil, bytes: 8_000_000, message: "The previous size is unconfirmed.").isUncounted)
    }

    @Test func totalsExcludeUnconfirmedBytesAndRespectMeasuredZero() throws {
        let unknown = status(known: false, bytes: 12_000_000)
        let measured = status(known: true, bytes: 4_000_000)
        let empty = status(known: true)
        #expect(Say.store(unknown, prefix: "").contains(Text.bytes(unknown.bytes)) == false)
        #expect(StoreStatus.countedSize(of: [unknown]) == nil)
        let partial = try #require(StoreStatus.countedSize(of: [unknown, measured]))
        #expect(partial.bytes == measured.bytes)
        #expect(partial.complete == false)
        let zero = try #require(StoreStatus.countedSize(of: [empty]))
        #expect(zero.bytes == 0)
        #expect(zero.complete)
        #expect(StoreStatus.countedSize(of: [measured, status(known: true, bytes: .max)]) == nil)
    }
}
