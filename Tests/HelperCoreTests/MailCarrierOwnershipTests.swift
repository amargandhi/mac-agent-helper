import Foundation
import Synchronization
import Testing
@testable import HelperCore

struct MailCarrierOwnershipTests {
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: "mail-ownership-" + UUID().uuidString)
        let mine = String(repeating: "a", count: 24) + ".note"
        let next = MailPlace.mark + Data(repeating: 2, count: 1024 - MailPlace.mark.count)
        let old = MailPlace.mark + Data(repeating: 1, count: 1024 - MailPlace.mark.count)
        var base: URL { root.appending(path: "base") }
        var drive: URL { root.appending(path: "Drive") }
        var place: MailPlace { MailPlace(base) }
        var target: URL { drive.appending(path: MailCarrier.folderName).appending(path: mine) }
        var result: MailCarried? { place.load(MailCarried.self, place.carried) }

        init() throws {
            try place.prepare()
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try next.write(to: place.out(mine))
            try place.save(MailErrand(on: true, mine: mine, others: [], drop: []), to: place.errand)
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        func carrier(isEvicted: @escaping @Sendable (UInt32) -> Bool = { _ in false },
                     download: @escaping @Sendable (URL) throws -> Void = { _ in Issue.record("Unexpected download") }) -> MailCarrier {
            MailCarrier(base: base, drive: drive, hasDrive: { true }, isEvicted: isEvicted, download: download)
        }
    }

    // Either already evicted or evicted between the initial lookup and the coordinated access.
    @Test(arguments: [1, 2])
    func waitsForDownloadThenChecksOwnership(evictedAt: Int) throws {
        let f = try Fixture(), checks = Mutex(0), requests = Mutex<[URL]>([])
        let unrelated = Data(repeating: 7, count: 1024)
        try unrelated.write(to: f.target)
        let c = f.carrier(isEvicted: { _ in checks.withLock { $0 += 1; return $0 == evictedAt } },
                          download: { url in requests.withLock { $0.append(url) } })
        defer { c.stop() }
        c.carryNow()
        #expect(requests.withLock { $0 } == [f.target])
        #expect(f.result?.state == .failed && f.result?.wrote == nil)
        #expect(try Data(contentsOf: f.target) == unrelated)

        c.carryNow()
        #expect(f.result?.state == .failed && f.result?.wrote == nil)
        #expect(try Data(contentsOf: f.target) == unrelated)

        try f.old.write(to: f.target)
        c.carryNow()
        #expect(f.result?.state == .ok && f.result?.wrote != nil)
        #expect(try Data(contentsOf: f.target) == f.next)
    }

    @Test func aRefusedDownloadDoesNotAdvanceTheLastWrite() throws {
        let f = try Fixture(), evicted = Mutex(false)
        let c = f.carrier(isEvicted: { _ in evicted.withLock { $0 } }, download: { _ in throw POSIXError(.EACCES) })
        defer { c.stop() }
        c.carryNow()
        let first = try #require(f.result?.wrote)
        try f.old.write(to: f.place.out(f.mine))
        evicted.withLock { $0 = true }
        c.carryNow()
        #expect(f.result?.state == .notAllowed && f.result?.wrote == first)
        #expect(try Data(contentsOf: f.target) == f.next)
        evicted.withLock { $0 = false }
        c.carryNow()
        #expect(f.result?.state == .ok)
        #expect(try Data(contentsOf: f.target) == f.old)
    }

    @Test func unreadableNoteStaysUntilAccessReturns() throws {
        let f = try Fixture(), c = f.carrier()
        defer { c.stop() }
        try f.old.write(to: f.target)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: f.target.path)
        c.carryNow()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.target.path)
        #expect(f.result?.state == .notAllowed && f.result?.wrote == nil)
        #expect(try Data(contentsOf: f.target) == f.old)
        c.carryNow()
        #expect(try Data(contentsOf: f.target) == f.next)
    }

    @Test func markerAloneAndOversizedRecordsStay() throws {
        let f = try Fixture(), c = f.carrier()
        defer { c.stop() }
        for data in [MailPlace.mark, f.old + Data(count: MailPlace.most)] {
            try data.write(to: f.target)
            c.carryNow()
            #expect(f.result?.state == .failed && f.result?.wrote == nil)
            #expect(try Data(contentsOf: f.target) == data)
        }
    }

    @Test func linkToMarkedFileStays() throws {
        let f = try Fixture(), c = f.carrier()
        defer { c.stop() }
        let owner = f.root.appending(path: "owner")
        try f.old.write(to: owner)
        try FileManager.default.createSymbolicLink(at: f.target, withDestinationURL: owner)
        c.carryNow()
        #expect(f.result?.state == .failed && f.result?.wrote == nil)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.target.path) == owner.path)
        #expect(try Data(contentsOf: owner) == f.old)
    }

    @Test func differentMarkedFileAtTheSameNameStays() throws {
        let f = try Fixture(), swapped = Mutex(false)
        let target = f.target, other = MailPlace.mark + Data(repeating: 3, count: 1024 - MailPlace.mark.count)
        try f.old.write(to: target)
        let c = f.carrier(isEvicted: { _ in
            swapped.withLock { changed in
                if !changed { changed = (try? other.write(to: target, options: .atomic)) != nil }
            }
            return false
        })
        defer { c.stop() }
        c.carryNow()
        #expect(swapped.withLock { $0 })
        #expect(f.result?.state == .failed && f.result?.wrote == nil)
        #expect(try Data(contentsOf: target) == other)
    }

    @Test func newNoteIsCreatedAndAnUnrelatedReplacementIsNeverReportedRemoved() throws {
        let f = try Fixture(), c = f.carrier()
        defer { c.stop() }
        c.carryNow()
        #expect(try Data(contentsOf: f.target) == f.next)
        let unrelated = Data(repeating: 7, count: 1024)
        try unrelated.write(to: f.target, options: .atomic)
        try f.place.save(MailErrand(on: false, mine: nil, others: [], drop: [f.mine]), to: f.place.errand)
        c.carryNow()
        #expect(f.result?.state == .failed && f.result?.dropped == [])
        #expect(try Data(contentsOf: f.target) == unrelated)
    }

    @Test func switchingOffCancelsPendingReplacement() throws {
        let f = try Fixture(), requests = Mutex(0)
        try f.old.write(to: f.target)
        let c = f.carrier(isEvicted: { _ in true }, download: { _ in requests.withLock { $0 += 1 } })
        defer { c.stop() }
        c.carryNow()
        try f.place.save(MailErrand(on: false, mine: nil, others: [], drop: []), to: f.place.errand)
        c.carryNow()
        #expect(requests.withLock { $0 } == 1)
        #expect(try Data(contentsOf: f.target) == f.old)
        #expect(f.result?.wrote == nil)
    }
}
