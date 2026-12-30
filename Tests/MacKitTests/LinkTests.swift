import CoreWLAN
import Foundation
import Synchronization
import Testing
import HelperCore
import Network
@testable import MacKit

struct LinkTests {
    private final class Air: @unchecked Sendable { private let lock = NSLock(); private var n = 0; var asked: Int { lock.withLock { n } }; func ask() -> (dBm: Int, mbps: Double)? { lock.withLock { n += 1 }; return (-40, 900) } }

    @Test func theWayOutIsNamedFromWhatMacOSSays() {
        func look(_ t: String?, _ h: String? = nil, wifi: Bool = false, costly: Bool = false, _ bits: UInt64? = nil) -> LinkLook { .of(type: t, hardware: h, wifi: wifi, costly: costly, bits: bits) }
        #expect(look("Ethernet", "USB 10/100/1G/2.5G LAN", 2_500_000_000) == LinkLook(kind: .ethernet, linkMbps: 2500)); #expect(look("IEEE80211", "Wi-Fi", wifi: true, 561_600_000) == LinkLook(kind: .wifi, wireless: true))
        #expect(look("Bridge", "Thunderbolt Bridge").kind == .thunderbolt && look("Ethernet", "Thunderbolt 1").kind == .thunderbolt); #expect(look("Ethernet", "Thunderbolt 2", 4_294_967_295).linkMbps == nil, "a full counter is no speed")
        #expect(look("IEEE80211", wifi: true, costly: true) == LinkLook(kind: .hotspot, wireless: true)); #expect(look("Ethernet", "iPhone USB", costly: true) == LinkLook(kind: .hotspot)); #expect(look(nil).kind == .unknown && look("Ethernet", nil, 100).linkMbps == nil)
        let c = LinkLook(kind: .wifi, wireless: true).connection(nil); #expect(c == Connection(.wifi), "no reading of the air is not a weak signal")
    }
    /// Seen on 28 December 2026: the Wi-Fi service of macOS did not answer, and a speed test waited on it until the helper ended.
    @Test func wiFiThatDoesNotAnswerIsNotWaitedFor() {
        let gate = DispatchSemaphore(value: 0), asked = Mutex(0); defer { gate.signal() }
        let air = LateAnswer<LinkWatcher.Air>(most: 0.1) { asked.withLock { $0 += 1 }; gate.wait(); return .init(dBm: -50, mbps: 800) }, t = Date()
        #expect(air.now() == nil && air.now() == nil && Date().timeIntervalSince(t) < 5); #expect(asked.withLock { $0 } == 1, "never asked twice at once")
        gate.signal(); let end = Date() + 10; while air.now() == nil, Date() < end { usleep(10_000); gate.signal() }; #expect(air.now()?.dBm == -50)
    }
    /// Events only: between two of them nothing is asked, and a rate that moves tells nobody.
    @Test func followersHearOfChangesAndNothingElse() async throws {
        let air = Air(), w = LinkWatcher(settle: 0, air: { air.ask() }); #expect(w.current == nil)
        w.tell(LinkLook(kind: .wifi, wireless: true), (-40, 1200)); var i = w.changes().makeAsyncIterator()
        #expect(await i.next() == Connection(.wifi, linkMbps: 1200, signal: .strong), "it begins with how it is")
        w.felt(-42, 286); w.felt(-80, 60); #expect(await i.next() == Connection(.wifi, linkMbps: 60, signal: .weak), "the rate alone is no change")
        w.tell(LinkLook(kind: .ethernet, linkMbps: 1000), nil); #expect(await i.next() == Connection(.ethernet, linkMbps: 1000))
        w.felt(-30, 1200); w.tell(LinkLook(kind: .none), nil); #expect(await i.next() == Connection(.none), "the Wi-Fi of a Mac on a cable says nothing about its connection")
        #expect(w.current == Connection(.none) && air.asked == 0)
    }
    /// macOS's Wi-Fi client keeps no hold of its listener. Seen on 28 December 2026: an event that was on its way when the listener had gone ended the whole program.
    @Test func anEventForAWatcherThatHasGoneIsNoCrash() async throws {
        var w: LinkWatcher? = LinkWatcher(settle: 0, air: { nil }); w?.tell(LinkLook(kind: .wifi, wireless: true), nil)
        let end = Date() + 10; while w?.client == nil, Date() < end { try await Task.sleep(for: .milliseconds(10)) }
        let client = try #require(w?.client); weak let gone = w; w = nil
        while gone != nil, Date() < end { try await Task.sleep(for: .milliseconds(10)) }; #expect(gone == nil)
        let listener = try #require(client.delegate as? CWEventDelegate); listener.linkQualityDidChangeForWiFiInterface?(withName: "en0", rssi: -50, transmitRate: 800); listener.linkDidChangeForWiFiInterface?(withName: "en0")
    }
    /// The Wi-Fi service of macOS can go silent for hours. The kind of connection is known all the same, and the signal once it answers.
    @Test func aWiFiServiceThatDoesNotAnswerHoldsNothingUp() async throws {
        let gate = DispatchSemaphore(value: 0), p = NWPathMonitor(), w = LinkWatcher(settle: 0, look: { _ in LinkLook(kind: .wifi, wireless: true) }, air: { gate.wait(); return (-40, 900) }); defer { p.cancel() }
        var i = w.changes().makeAsyncIterator(); let at = Date(); w.path(p.currentPath); #expect(await i.next() == Connection(.wifi), "no reading of the air yet"); #expect(Date().timeIntervalSince(at) < 5)
        let two = Date(); w.path(p.currentPath); w.tell(LinkLook(kind: .ethernet, linkMbps: 1000), nil); #expect(await i.next() == Connection(.ethernet, linkMbps: 1000)); #expect(Date().timeIntervalSince(two) < 0.9, "only the first question waits")
        w.tell(LinkLook(kind: .wifi, wireless: true), nil); #expect(await i.next() == Connection(.wifi)); gate.signal(); #expect(await i.next() == Connection(.wifi, linkMbps: 900, signal: .strong)); gate.signal()
    }
}

struct DriveSpeedTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "mackit-speed-\(UUID().uuidString)", directoryHint: .isDirectory)
    private func files(_ u: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: u.path)) ?? []).sorted() }

    @Test func aTestKeepsToItsSizeAndLeavesNothing() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: folder) }
        try Data("mine".utf8).write(to: folder.appending(path: "notes.txt")); let ours = folder.appending(path: "AgentHelper", directoryHint: .isDirectory)
        let f = try DriveTest.run(folder: ours, bytes: 17_000_000, seconds: 20); #expect(f.usedBytes == 2 * 16_777_216, "whole pieces, never more than was said"); #expect((f.up ?? 0) > 0 && (f.down ?? 0) > 0)
        #expect(files(folder) == ["notes.txt"], "a folder made for the test goes with it")
        _ = try DriveTest.run(folder: folder, bytes: 8_000_000, seconds: 20); #expect(files(folder) == ["notes.txt"]); #expect(try String(contentsOf: folder.appending(path: "notes.txt"), encoding: .utf8) == "mine")
        let clock = Mutex(0.0), short = try DriveTest.run(folder: folder, bytes: 1_000_000_000, seconds: 2) { clock.withLock { $0 += 0.5; return $0 } }; #expect(short.usedBytes < 40_000_000, "it stops when the time is up")
    }
    @Test func aStoppedTestLeavesNoFile() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: folder) }; let ours = folder.appending(path: "AgentHelper", directoryHint: .isDirectory), stop = SpeedStop(), n = Mutex(0)
        #expect(throws: CancellationError.self) { try DriveTest.run(folder: ours, bytes: 1_000_000_000, seconds: 20, stop: stop) { if n.withLock({ $0 += 1; return $0 }) == 4 { stop.stop() }; return 0 } }; #expect(files(folder).isEmpty)
        let late = SpeedStop(), m = Mutex(0); #expect(throws: CancellationError.self) { try DriveTest.run(folder: ours, bytes: 8_388_608, seconds: 20, stop: late) { if m.withLock({ $0 += 1; return $0 }) == 5 { late.stop() }; return 0 } }; #expect(files(folder).isEmpty, "also while it reads back")
    }
    /// A helper that ends in the middle must not leave a gigabyte behind.
    @Test func theTestFileHasNoNameWhileItIsUsed() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: folder) }
        var s = statfs(); guard statfs(folder.path, &s) == 0, withUnsafeBytes(of: s.f_fstypename, { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }) == "apfs" else { return }
        let ours = folder.appending(path: "AgentHelper", directoryHint: .isDirectory), seen = Mutex<Set<String>>([]), at = folder.path
        let f = try DriveTest.run(folder: ours, bytes: 17_000_000, seconds: 20) { seen.withLock { $0.formUnion((try? FileManager.default.subpathsOfDirectory(atPath: at)) ?? ["?"]) }; return Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }
        #expect(f.usedBytes == 2 * 16_777_216 && seen.withLock { $0 }.isEmpty, "\(seen.withLock { $0 })")
    }
    @Test func onlyOurOwnOldTestFilesAreCleared() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: folder) }
        let old = DriveTest.prefix + UUID().uuidString.lowercased() + ".tmp", new = DriveTest.prefix + UUID().uuidString.lowercased() + ".tmp", theirs = DriveTest.prefix + "results.tmp"
        for n in [old, new, theirs] { try Data("x".utf8).write(to: folder.appending(path: n)) }
        for n in [old, theirs] { try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: folder.appending(path: n).path) }
        DriveTest.clear(folder); #expect(files(folder) == [new, theirs].sorted())
    }
    @Test func aLinkOrAMissingDriveIsRefused() throws {
        try FileManager.default.createDirectory(at: folder.appending(path: "real"), withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "AgentHelper"), withDestinationURL: folder.appending(path: "real"))
        #expect(throws: Failure.self) { try DriveTest.run(folder: folder.appending(path: "AgentHelper"), bytes: 8_000_000, seconds: 1) }; #expect(files(folder.appending(path: "real")).isEmpty)
        let gone = #expect(throws: Failure.self) { try DriveTest.run(folder: folder.appending(path: "away/AgentHelper"), bytes: 8_000_000, seconds: 1) }; #expect(gone?.code == .notFound); #expect(files(folder) == ["AgentHelper", "real"])
    }
    @Test func theInternetTestIsReadAsMacOSWritesIt() throws {
        let f = try InternetTest.read(#"{"base_rtt":111.72,"dl_throughput":540874496,"ul_throughput":178843872,"dl_bytes_transferred":679794674,"ul_bytes_transferred":195166206,"responsiveness":317.5,"interface_name":"utun9"}"#)
        #expect(f.figures == SpeedFigures(down: 67_609_312, up: 22_355_484, roundTripMs: 111.72, usedBytes: 874_960_880) && f.port == "utun9"); #expect(InternetTest.words.contains("-s"), "with both ways at once the upload comes out far too low")
        for bad in ["", "Error", #"{"error_code":-1009}"#, #"{"dl_throughput":0,"ul_throughput":0}"#] { #expect(throws: Failure.self, "\(bad)") { try InternetTest.read(bad) } }
    }
}
