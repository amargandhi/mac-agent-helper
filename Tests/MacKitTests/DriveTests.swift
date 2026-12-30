import Foundation
import Testing
import HelperCore
@testable import MacKit

struct DriveTests {
    func m(_ from: String, _ path: String, _ type: String = "apfs", hidden: Bool = false) -> Mount { Mount(from: from, path: path, type: type, hidden: hidden, total: 1_000_000_000_000, free: 412_000_000_000) }

    @Test func networkNamesDropTheUser() {
        #expect(DriveReader.networkID(m("//someone@192.0.2.49/NAS_Drive", "/Volumes/NAS_Drive", "smbfs")) == "net:192.0.2.49/NAS_Drive")
        #expect(DriveReader.networkID(m("//a@NAS-2.local:445/My%20Share", "/Volumes/My Share", "smbfs")) == "net:nas-2.local/My Share")
        #expect(DriveReader.networkID(m("nas:/export/media", "/Volumes/media", "nfs")) == "net:nas/export/media")
        #expect(DriveReader.networkID(m("/dev/disk7s1", "/Volumes/Work SSD")) == nil)
    }
    /// Tests travel with the source. A login beside the address of somebody's home network is a real one: 192.0.2.x and plain names are for examples.
    @Test func noTestNamesALoginOnARealNetwork() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent(), login = try Regex(#"[A-Za-z0-9._%-]+@(10|127|169\.254|172\.(1[6-9]|2[0-9]|3[01])|192\.168|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7]))\.[0-9]+"#)
        var read = 0
        for case let f as URL in try #require(FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil)) where f.pathExtension == "swift" { read += 1; #expect(try String(contentsOf: f, encoding: .utf8).firstMatch(of: login) == nil, "\(f.lastPathComponent)") }
        #expect(read > 20)
    }
    @Test func keepsRealDrivesOnlyAndAppliesLabels() {
        let mounts = [
            m("/dev/disk3s1s1", "/"), m("/dev/disk3s5", "/System/Volumes/Data", hidden: true), m("/dev/disk7s1", "/Volumes/Work SSD"), m("/dev/disk3s3", "/Volumes/Recovery", hidden: true),
            m("/dev/disk20s1", "/Volumes/Some Installer"), m("/dev/disk9s1", "/Volumes/Backups of Mac"), m("/dev/disk5s1", "/private/var/run/sim", hidden: true),
            m("//a@nas/Share", "/Volumes/Share", "smbfs"), m("//a@nas/Share", "/Volumes/Share-1", "smbfs"), m("//a@nas/TimeMachine_A", "/Volumes/.timemachine/nas/TimeMachine_A", "smbfs"),
        ]
        let facts: [String: VolumeFacts] = [
            "/dev/disk3s5": .init(uuid: "DATA", name: "Macintosh HD - Data", isInternal: true, isImage: false), "/dev/disk7s1": .init(uuid: "SSD", name: "Work SSD", isInternal: false, isImage: false),
            "/dev/disk20s1": .init(uuid: "IMG", name: "Some Installer", isInternal: false, isImage: true), "/dev/disk9s1": .init(uuid: "TM", name: "Backups of Mac", isInternal: false, isImage: false),
        ]
        let d = DriveReader.drives(mounts, labels: ["SSD": .init(label: "Builds\nand scratch", purpose: "builds", keepFreeGB: 100, by: "owner")], defaultFloorGB: 15) { facts[$0] }
        #expect(d.map(\.id) == ["DATA", "SSD", "net:nas/Share"]); #expect(d.map(\.kind) == [.internal, .external, .network])
        #expect(d[0].name == "Macintosh HD"); #expect(d[1].label == "Builds and scratch"); #expect(d[1].spareBytes == 312_000_000_000); #expect(d[2].spareBytes == 397_000_000_000)
    }
    @Test func aSecondInternalDiskIsNeverTakenForTheStartupDisk() {
        let all = [m("/dev/disk3s1s1", "/"), m("/dev/disk3s5", "/System/Volumes/Data", hidden: true), m("/dev/disk8s1", "/Volumes/Archive")]
        let facts: [String: VolumeFacts] = ["/dev/disk3s1s1": .init(uuid: "SYS", name: "Main", isInternal: true, isImage: false), "/dev/disk3s5": .init(uuid: "DATA", name: "Data", isInternal: true, isImage: false), "/dev/disk8s1": .init(uuid: "ARC", name: "Archive", isInternal: true, isImage: false)]
        func read(_ x: [Mount]) -> [DriveInfo] { DriveReader.drives(x, labels: [:], defaultFloorGB: 15) { facts[$0] } }
        for x in [all, all.reversed()] { let d = read(x); #expect(d.map(\.name) == ["Archive", "Main"] && d.startupDisk?.id == "DATA") }
        #expect(read([all[0], all[2]]).startupDisk == nil); #expect((read(all) + read(all)).startupDisk == nil, "two at once is not certain")
    }
    @Test func freshFiguresWinAndFailuresAreUnknown() async {
        var data = m("/dev/disk3s5", "/System/Volumes/Data", hidden: true); data.free = 60_000_000_000; let share = m("//a@nas/Share", "/Volumes/Share", "smbfs")
        let facts: (String) -> VolumeFacts? = { _ in .init(uuid: "D", name: "Main", isInternal: true, isImage: false) }
        func read(_ ask: @escaping @Sendable (Mount) -> Mount?) async -> [DriveInfo] { DriveReader.drives(await SpaceProbe(ask: ask).refresh([data, share], timeout: 0.3), labels: [:], defaultFloorGB: 15, facts: facts) }
        let ok = await read { var x = $0; x.free = 8_000_000_000; return x }; #expect(ok.map(\.spareBytes) == [-7_000_000_000, -7_000_000_000] && ok.allSatisfy { $0.spaceKnown == nil })
        for bad in [{ _ in nil }, { var x = $0; x.from = "//a@nas/Other"; return x }, { var x = $0; x.total = 0; return x }, { Thread.sleep(forTimeInterval: 1); return $0 }] as [@Sendable (Mount) -> Mount?] {
            let d = await read(bad); #expect(d.count == 2 && d.allSatisfy { $0.spaceKnown == false && $0.knownFree == nil && $0.knownSpare == nil }, "still listed, not disconnected")
        }
        // While one is stuck, later looks do not start another, and it is well again after its answer.
        let n = Counter(), p = SpaceProbe { n.add(); if n.value == 1 { Thread.sleep(forTimeInterval: 0.6) }; return $0 }
        for _ in 0..<2 { #expect(await p.refresh([share], timeout: 0.1)[0].known == false) }; #expect(n.value == 1)
        try? await Task.sleep(for: .seconds(1)); #expect(await p.refresh([share], timeout: 1)[0].known)
        var twice = share; twice.path = "/Volumes/Share-1"; twice.known = false; #expect(DriveReader.drives([twice, share], labels: [:], defaultFloorGB: 15, facts: facts).map(\.mountPath) == ["/Volumes/Share"], "the one that answers counts")
        var none = share; none.total = 0; #expect(DriveReader.drives([none], labels: [:], defaultFloorGB: 15, facts: facts).first?.spaceKnown == false)
        #expect(SpaceProbe.now(DriveReader.mounts()!.first { $0.path == "/System/Volumes/Data" }!)?.total ?? 0 > 0)
    }
    /// All drives share one thread, so those behind a drive that hangs were never asked. They must not stay unknown until it answers.
    @Test func aDriveThatHangsDoesNotHideTheOthersForGood() async {
        let bad = m("//a@nas/Share", "/Volumes/Share", "smbfs"), good = m("/dev/disk8s1", "/Volumes/Archive"), hold = DispatchSemaphore(value: 0), n = Counter()
        let p = SpaceProbe { if $0.path == bad.path { n.add(); hold.wait() }; return $0 }
        #expect(await p.refresh([bad, good], timeout: 0.1).allSatisfy { !$0.known })
        for _ in 0..<2 { let d = await p.refresh([bad, good], timeout: 5); #expect(!d[0].known && d[1].known) }
        #expect(n.value == 1, "the one that hangs is not asked again"); hold.signal()
    }
    @Test func aFailedOrFullListIsNotNoDrives() {
        func list(_ first: Int32, _ got: [Int32]) -> Int? { var i = 0; return DriveReader.mounts { p, _, _ in if p == nil { return first }; defer { i += 1 }; return got[min(i, got.count - 1)] }?.count }
        #expect(list(-1, [1]) == nil && list(3, [-1]) == nil && list(3, [11, 22]) == nil); #expect(list(3, [3]) == 3 && list(3, [11, 12]) == 12)
    }
    @Test func theDiskServiceIsAskedOnce() {
        var b = VolumeBook(), asked = 0; let t = Date(), one = [m("/dev/disk7s1", "/Volumes/A")]
        func ask(_ ms: [Mount], _ now: Date) { b.note(ms, now: now); _ = b.of("/dev/disk7s1") { _ in asked += 1; return .init(uuid: "x", name: "A", isInternal: false, isImage: false) } }
        ask(one, t); ask(one, t.addingTimeInterval(15)); #expect(asked == 1); ask([m("/dev/disk7s1", "/Volumes/B")], t.addingTimeInterval(30)); #expect(asked == 2); ask([m("/dev/disk7s1", "/Volumes/B")], t.addingTimeInterval(400)); #expect(asked == 3)
    }
    @Test func aStuckReadIsGivenUpOn() async {
        let t = Date(); let v = await withDeadline(0.2) { Thread.sleep(forTimeInterval: 2); return 1 }
        #expect(v == nil); #expect(Date().timeIntervalSince(t) < 1.5)
        #expect(await withDeadline(5) { 7 } == 7)
    }
    @Test func onlyOneStuckReaderAtATime() async {
        // Stuck until it is let go, so a busy Mac changes nothing here.
        let g = FileGate(), n = Counter(), stuck = DispatchSemaphore(value: 0)
        #expect(await g.run(0.1) { n.add(); stuck.wait(); return 1 } == nil)
        #expect(await g.run(1) { n.add(); return 2 } == nil); #expect(n.value <= 1)
        stuck.signal(); var next: Int?
        for _ in 0..<200 where next == nil { try? await Task.sleep(for: .milliseconds(20)); next = await g.run(1) { 3 } }
        #expect(next == 3 && n.value == 1)
    }
    final class Counter: @unchecked Sendable { private let l = NSLock(); private var n = 0; func add() { l.withLock { n += 1 } }; var value: Int { l.withLock { n } } }
    @Test func refusalsAreGroupedAndQuietChecksSkipped() {
        func req(_ id: String, _ pre: String, _ v: Int) -> String {
            let p = "2026-12-26 17:42:03.472 Df tccd[430:1] [com.apple.TCC:access] "
            return "\(p)AUTHREQ_CTX: msgID=\(id), function=f, service=kTCCServiceSystemPolicyNetworkVolumes, preflight=\(pre), query=1\n\(p)AUTHREQ_SUBJECT: msgID=\(id), subject=com.openai.codex,\n\(p)AUTHREQ_RESULT: msgID=\(id), authValue=\(v), authReason=5, error=(null),\n"
        }
        let e = Refusals.parse(req("1.1", "no", 0) + req("1.2", "no", 0) + req("1.3", "yes", 0) + req("1.4", "no", 2), mac: "pro")
        #expect(e.count == 1); #expect(e.first?.text == "macOS refused com.openai.codex: network drives (2 times)")
    }

    @Test func countersThatGoRoundStillGiveAFigure() {
        let near = UInt32.max - 10
        #expect(HostReader.percent(from: [[near, 0, near, 0], [0, 0, 0, 0]], to: [[near &+ 50, 0, near &+ 50, 0], [0, 0, 100, 0]]) == 25)
        #expect(HostReader.percent(from: [[1, 1, 1, 1]], to: [[1, 1, 3, 1]]) == nil)   // too close together, not 0 %
        #expect(HostReader.percent(from: [[0, 0, 0, 0]], to: [[50, 0, 50, 0], [50, 0, 50, 0]]) == nil)   // not the same cores
    }
    /// Seen in macOS's own list, never asked: a drive nobody watches stays in the list so it can be chosen.
    @Test func aDriveNobodyWatchesIsNotAsked() {
        func m(_ from: String, _ path: String, _ type: String) -> Mount { Mount(from: from, path: path, type: type, hidden: false, total: 100, free: 50, readOnly: false) }
        let data = m("/dev/disk3s5", "/System/Volumes/Data", "apfs"), nas = m("//me@unas/films", "/Volumes/films", "smbfs"), ssd = m("/dev/disk4s1", "/Volumes/Work", "apfs"), two = m("/dev/disk5s1", "/Volumes/Work 2", "apfs"), inside = m("/dev/disk3s9", "/Volumes/More", "apfs")
        func facts(_ d: String) -> VolumeFacts? { ["/dev/disk4s1": VolumeFacts(uuid: "S1", name: "Work", isInternal: false, isImage: false), "/dev/disk5s1": VolumeFacts(uuid: "S2", name: "Work 2", isInternal: false, isImage: false), "/dev/disk3s9": VolumeFacts(uuid: "I", name: "More", isInternal: true, isImage: false)][d] }
        func asked(_ v: JSONValue?, _ roots: [StorageRoot] = []) -> [String] { [data, nas, ssd, two, inside].filter { DriveReader.mayAsk($0, DriveWatch(v, roots: roots), facts) }.map(\.path) }
        let own = ["/System/Volumes/Data", "/Volumes/More"]
        #expect(asked("none").sorted() == own); #expect(asked(.array([])).sorted() == own); #expect(asked(nil).count == 5 && asked("all").count == 5)
        #expect(Set(asked(.array(["S1"]))) == Set(own + ["/Volumes/Work"])); #expect(Set(asked(.array(["net:unas/films"]))) == Set(own + ["/Volumes/films"]))
        // A place in use is always asked, by its drive or by its path, and its neighbour is not.
        #expect(Set(asked("none", [StorageRoot(id: "a", title: "A", kind: .external, driveID: nil, path: "/Volumes/Work/History")])) == Set(own + ["/Volumes/Work"]))
        #expect(Set(asked("none", [StorageRoot(id: "a", title: "A", kind: .network, driveID: "net:unas/films", path: "/elsewhere")])) == Set(own + ["/Volumes/films"]))
    }
    @Test func aRefusedShareIsLeftAloneForAWhile() {
        let p = "/Volumes/" + UUID().uuidString, t = Date(); #expect(!ShareProbe.wasRefused(p)); ShareProbe.refuse(p, at: t)
        #expect(ShareProbe.wasRefused(p, now: t.addingTimeInterval(60)) && !ShareProbe.wasRefused(p, now: t.addingTimeInterval(601)) && !ShareProbe.wasRefused(p, now: t.addingTimeInterval(-60)))
    }
}
