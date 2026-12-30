import Foundation
import Testing
import HelperCore
@testable import HelperServer

@Suite struct RevisionTests {
    static func of(_ v: JSONValue) -> String { Revision.of(try! Wire.encoder().encode(v)) }
    @Test func onlyRealChangesCount() {
        func v(_ at: String, _ n: Double) -> JSONValue { .object(["takenAt": .string(at), "macs": .array([.object(["at": .string(at), "load": .number(n)])])]) }
        #expect(Self.of(v("2026-12-26T10:00:01Z", 1)) == Self.of(v("2026-12-26T10:00:58Z", 1)))
        #expect(Self.of(v("2026-12-26T10:00:01Z", 1)) != Self.of(v("2026-12-26T10:01:01Z", 1)))
        #expect(Self.of(v("2026-12-26T10:00:01Z", 1)) != Self.of(v("2026-12-26T10:00:01Z", 2)))
        func other(_ k: String, _ s: String) -> String { Self.of(.object([k: .string(s)])) }
        for k in ["startedAt", "resetsAt", "text", "cat"] { #expect(other(k, "2026-12-26T10:00:01Z") != other(k, "2026-12-26T10:00:58Z"), "\(k)") }
        #expect(other("text", #"{"at":"2026-12-26T10:00:01Z"}"#) != other("text", #"{"at":"2026-12-26T10:00:58Z"}"#))
        #expect(other("at", "ab") != other("at", "ac") && other("at", "") != other("at", "a") && Revision.of(Data()) != Revision.of(Data("{}".utf8)))
    }
    @Test func theFractionOfASecondIsNotAChange() throws {
        func v(_ at: Double, _ n: Int) throws -> String { Revision.of(try Wire.encoder().encode([Reading(n, state: .live, at: Date(timeIntervalSince1970: at), source: "x"), Reading(n, state: .live, at: Date(timeIntervalSince1970: at), source: "y", why: "w")])) }
        let t = 1_800_000_000.0; #expect(try v(t + 0.1, 1) == v(t + 0.8, 1)); #expect(try v(t, 1) == v(t + 0.5, 1)); #expect(try v(t + 0.1, 1) != v(t + 0.1, 2)); #expect(try v(t + 0.1, 1) != v(t + 60.1, 1))
    }
    @Test func aSnapshotIsSentOnceAndThenOnlyWhenItChanges() async throws {
        let r = try await Rig(peer: Rig.app); defer { r.done() }; await r.fill()
        for scope in ["fleet", "me"] {
            func ask(_ since: String) async throws -> Answer { try Answer.read(SocketServer.line(await r.ask("snapshot", ["scope": .string(scope), "since": .string(since)]))) }
            let all = try #require(try await ask("none").data), rev = try #require(all["revision"]?.string)
            if scope == "fleet" { #expect(try Wire.decode(FleetSnapshot.self, from: all).macs.first?.drives.count == 1) } else { #expect(try Wire.decode(MacSnapshot.self, from: all).drives.count == 2) }
            #expect(try await ask(rev).data == .object(["unchanged": true, "revision": .string(rev)]))
            #expect(await r.ask("snapshot", ["scope": .string(scope)]).data?["revision"] == nil)
            r.w.drives += [World.drive("new-\(scope)", "New", .external, free: 9)]; await r.hub.refreshDrives()
            let after = try await ask(rev).data; #expect(after?["unchanged"] == nil && after?["revision"]?.string != rev)
        }
    }
    @Test func aDeadlineStillPassesAndAFastAnswerStillWins() async throws {
        #expect(try await within(5) { 7 } == 7)
        await #expect(throws: DeadlinePassed.self) { try await within(0.05) { try? await Task.sleep(for: .seconds(1)); return 1 } }
    }
    @Test func clocksKeptForTheNextLineSayTheSame() {
        let now = Date(timeIntervalSince1970: 1_774_746_000)      // the night the UK clocks went forward
        for h in stride(from: -400.0, to: 400, by: 7) {
            let d = now.addingTimeInterval(h * 3600), same = Calendar.current.isDate(d, inSameDayAs: now)
            #expect(Say.clock(d, now: now) == Say.fmt(same ? "HH:mm" : abs(h) < 144 ? "EEE HH:mm" : "d MMM HH:mm").string(from: d))
        }
    }
}
