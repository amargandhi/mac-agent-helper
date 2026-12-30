import Foundation
import HelperCore
import Testing
@testable import ProxyKit

/// macOS network settings made of memory. `saved` and `live` are apart, as they are on a Mac.
private final class Prefs: NetworkPrefs, @unchecked Sendable {
    var saved: [String: NetworkService] = [:], live: [String: AutoProxy] = [:], connected: [String] = [], unreadable: Set<String> = [], refuses = false, crash = "", writes: [String] = [], applies = true
    init(_ s: [NetworkService]) { for x in s { saved[x.id] = x; live[x.id] = x.now; connected.append(x.id) } }
    func active() throws -> [NetworkService] { try connected.map { guard let s = try find($0) else { throw ProxyError.settings }; return s } }
    /// As on a real Mac: a change needs an administrator's yes. `says`: the answer in macOS's own window.
    var locked = false, says = true, asked = 0, isAsked = false
    func all() throws -> [NetworkService] { saved.values.sorted { $0.id < $1.id } }
    func asking() throws -> any NetworkPrefs { asked += 1; guard says else { throw ProxyError.turnedDown }; isAsked = true; return self }
    func find(_ id: String) throws -> NetworkService? { if unreadable.contains(id) { throw ProxyError.settings }; return saved[id] }
    func change(_ id: String, from: AutoProxy, to: AutoProxy) throws {
        if locked, !isAsked { throw ProxyError.turnedDown }; guard !refuses, crash != "before", saved[id]?.now == from else { throw ProxyError.settings }; writes.append(id); saved[id]!.now = to; saved[id]!.busy = to.enabled == 1
        if crash == "between" { throw ProxyError.settings }; try apply()
    }
    func apply() throws { guard applies else { throw ProxyError.settings }; for (k, v) in saved { live[k] = v.now } }
    func inEffect(_ id: String) -> AutoProxy? { live[id] }
    func told() -> AutoProxy { connected.first.flatMap { live[$0] } ?? AutoProxy() }
}
private let old = AutoProxy(url: "http://office.example/old.pac", enabled: 0), none = AutoProxy(), pac = "http://127.0.0.1:5000/proxy.pac"

struct DesktopTests {
    let file = FileManager.default.temporaryDirectory.appending(path: "vpn-desktop-" + UUID().uuidString.prefix(8)).appending(path: "record.json")
    private func desk(_ p: Prefs) -> MacDesktop { MacDesktop(prefs: p, file: file, isolated: false) }
    private var recorded: Bool { FileManager.default.fileExists(atPath: file.path) }
    private func done() { chmod(file.deletingLastPathComponent().path, 0o700); try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

    @Test func onlyAClearServiceChangesAndComesBackExactly() async throws {
        defer { done() }; let office = NetworkService(id: "B", name: "Office", now: .init(url: "http://office.example/p.pac", enabled: 1), busy: true)
        let p = Prefs([.init(id: "A", name: "Wi-Fi", now: old, busy: false), office, .init(id: "C", name: "Manual", now: none, busy: true)]), d = desk(p)
        let r = try await d.install(pac); #expect(r.on == ["Wi-Fi"] && r.left.map(\.service) == ["Office", "Manual"] && p.writes == ["A"] && p.live["A"]?.url == pac)
        #expect(try await d.install(pac).on == ["Wi-Fi"] && p.writes == ["A"])                               // again: nothing more to do
        try await d.restore(); #expect(p.saved["A"]?.now == old && p.live["A"] == old && p.saved["B"]?.now == office.now && !recorded)
    }
    @Test func aNewNetworkAndALaterChoice() async throws {
        defer { done() }; let p = Prefs([.init(id: "A", name: "Wi-Fi", now: none, busy: false), .init(id: "B", name: "Ethernet", now: none, busy: false)]), d = desk(p); p.connected = ["A"]
        #expect(try await d.install(pac).on == ["Wi-Fi"]); p.connected = ["B"]; #expect(try await d.install(pac).on == ["Ethernet"])
        let theirs = AutoProxy(url: "http://new.example/p.pac", enabled: 1); p.saved["B"]!.now = theirs; let r = try await d.install(pac); #expect(r.on.isEmpty && r.left.first?.why.contains("Left unchanged") == true)
        try await d.restore(); #expect(p.saved["A"]?.now == none && p.saved["B"]?.now == theirs)
    }
    /// One connection asks us and the one in use does not: what counts is what macOS tells apps now.
    @Test func theConnectionInUseCounts() async throws {
        defer { done() }; let p = Prefs([.init(id: "B", name: "Office", now: .init(url: "http://office.example/p.pac", enabled: 1), busy: true), .init(id: "A", name: "Wi-Fi", now: none, busy: false)]), d = desk(p)
        #expect(try await d.install(pac).on == ["Wi-Fi"]); #expect(d.isTold(pac) == false); p.connected = ["A", "B"]; #expect(d.isTold(pac) == true); #expect(d.isTold(pac + "?1") == false)
        var copy = d; copy.isolated = true; #expect(copy.isTold(pac) == nil); #expect(MacNetworkPrefs().told() != AutoProxy(url: pac, enabled: 1)); try await d.restore()       // this Mac's own, only read
    }
    @Test func aRenamedServiceIsStillTheSameOne() async throws {
        defer { done() }; let p = Prefs([.init(id: "A", name: "Office", now: none, busy: false)]), d = desk(p); _ = try await d.install(pac)
        p.saved["A"]!.name = "Old office"; p.saved["B"] = .init(id: "B", name: "Office", now: none, busy: false); try await d.restore(); #expect(p.writes == ["A", "A"] && p.saved["A"]?.now == none)
    }
    @Test func aCrashAtEachStep() async throws {
        for step in ["before", "between"] {
            defer { done() }; let p = Prefs([.init(id: "A", name: "Wi-Fi", now: old, busy: false)]), d = desk(p); p.crash = step
            #expect(try await d.install(pac).on.isEmpty); #expect(recorded == (step == "between") || step == "before"); p.crash = ""; try await d.restore(); #expect(p.saved["A"]?.now == old && p.live["A"] == old && !recorded, "\(step)")
        }
        // Put back on disk but not applied: the second step is done again, and until it works the record stays.
        defer { done() }; let p = Prefs([.init(id: "A", name: "Wi-Fi", now: old, busy: false)]), d = desk(p); _ = try await d.install(pac); p.saved["A"]!.now = old; p.applies = false
        await #expect(throws: Failure.self) { try await d.restore() }; #expect(recorded && p.live["A"]?.url == pac); p.applies = true; try await d.restore(); #expect(p.live["A"] == old && !recorded)
    }
    @Test func deletedUnreadableAndRefused() async throws {
        defer { done() }; let p = Prefs(["A", "B", "C"].map { .init(id: $0, name: $0, now: none, busy: false) }), d = desk(p); _ = try await d.install(pac)
        p.saved["A"] = nil; p.unreadable = ["B"]; let e = await #expect(throws: Failure.self) { try await d.restore() }; #expect(e?.message.contains("B") == true && p.saved["C"]?.now == none && recorded)     // C is back, A is gone, B waits
        p.unreadable = []; p.refuses = true; await #expect(throws: Failure.self) { try await d.restore() }; p.refuses = false; try await d.restore(); #expect(p.saved["B"]?.now == none && !recorded)
        // Refused from the start: nothing is claimed and nothing is recorded as ours.
        let q = Prefs([.init(id: "A", name: "Wi-Fi", now: none, busy: false)]); q.refuses = true; let r = try await desk(q).install(pac); #expect(r.on.isEmpty && r.left.first?.why.hasPrefix("Needs permission") == true && q.saved["A"]?.now == none)
        q.unreadable = ["A"]; #expect(try await desk(q).install(pac).left.first?.why.hasPrefix("Couldn’t check") == true)
    }
    @Test func aRecordThatCannotBeReadIsNotAnEmptyOne() async throws {
        defer { done() }; let p = Prefs([.init(id: "A", name: "Wi-Fi", now: none, busy: false)]), d = desk(p); _ = try await d.install(pac); let folder = file.deletingLastPathComponent().path
        chmod(folder, 0); await #expect(throws: Failure.self) { try await d.restore() }; chmod(folder, 0o700)
        let good = try Data(contentsOf: file); try Data("{".utf8).write(to: file); chmod(file.path, 0o600); await #expect(throws: Failure.self) { try await d.restore() }; #expect(recorded && p.live["A"]?.url == pac)
        try good.write(to: file); chmod(file.path, 0o600); try await d.restore(); #expect(p.live["A"] == none)
    }
    /// From one of our files to the next without a moment on the old setting, whatever is refused on the way.
    @Test func aNewFileReplacesOursDirectly() async throws {
        defer { done() }; let p = Prefs([.init(id: "A", name: "Wi-Fi", now: old, busy: false)]), d = desk(p), next = "http://127.0.0.1:6000/proxy.pac?b", third = "http://127.0.0.1:7000/proxy.pac?c"; _ = try await d.install(pac); #expect(try await d.install(next).on == ["Wi-Fi"] && p.writes == ["A", "A"] && p.live["A"]?.url == next)
        p.refuses = true; let r = try await d.install(third); #expect(r.on.isEmpty && r.left.first?.why.hasPrefix("Needs permission") == true && p.live["A"]?.url == next)       // still ours, and still known to be
        p.refuses = false; #expect(try await d.install(third).on == ["Wi-Fi"]); p.refuses = true; _ = try await d.install(pac); p.refuses = false; try await d.restore(); #expect(p.live["A"] == old && !recorded)
    }
    /// One question for every network, the one that is away too, and one for the way back.
    @Test func oneQuestionForAll() async throws {
        defer { done() }; let p = Prefs([.init(id: "A", name: "Wi-Fi", now: old, busy: false), .init(id: "B", name: "Ethernet", now: none, busy: false)]), d = desk(p); p.connected = ["A"]; p.locked = true
        #expect(try await d.install(pac).left.first?.why.hasPrefix("Needs permission") == true && p.asked == 0 && p.writes.isEmpty)       // on its own it never asks
        p.says = false; await #expect(throws: ProxyError.self) { try await d.install(pac, ask: true) }; #expect(p.writes.isEmpty && p.live["A"] == old); p.says = true; p.asked = 0
        #expect(try await d.install(pac, ask: true).on == ["Wi-Fi", "Ethernet"] && p.asked == 1); p.isAsked = false; #expect(try await d.install(pac, ask: true).on.count == 2 && p.asked == 1); p.connected = ["B"]; #expect(try await d.install(pac).on == ["Ethernet"])
        do { try await d.restore(); Issue.record("not refused") } catch ProxyError.turnedDown {}; #expect(recorded && p.live["A"]?.url == pac)
        let may = try await d.asked(for: nil); #expect(p.asked == 2); try await may.restore(ask: true); #expect(p.asked == 2 && p.saved["A"]?.now == old && p.saved["B"]?.now == none && !recorded)
    }
}
