import Foundation
import Testing
@testable import MacKit

/// Work that an ordinary look at the agents does, counted.
struct LookCostTests {
    @Test func aChatThatIsNowhereIsLookedForLessAndLess() throws {
        let fm = FileManager.default, dir = fm.temporaryDirectory.appending(path: "place-\(UUID().uuidString)"); defer { try? fm.removeItem(at: dir) }
        for i in 0..<20 { try fm.createDirectory(at: dir.appending(path: "p\(i)"), withIntermediateDirectories: true) }
        let looks = ChatLooks(), start = Date(); func ask(_ s: Double) -> String? { looks.place(of: "s", in: dir.path, now: start.addingTimeInterval(s)) }
        // Every quarter of a minute for an hour, as while an agent runs that has not written yet.
        for i in 0..<240 { #expect(ask(Double(i) * 15) == nil) }; #expect((8...11).contains(looks.searches), "\(looks.searches)")
        try Data().write(to: dir.appending(path: "p7/s.jsonl")); #expect(ask(3600 + 600)?.hasSuffix("/p7") == true); let n = looks.searches
        for i in 0..<20 { _ = ask(4215 + Double(i) * 15) }; #expect(looks.searches == n)
        // A chat that is somewhere already is found by the first look.
        try Data().write(to: dir.appending(path: "p3/t.jsonl")); #expect(looks.place(of: "t", in: dir.path, now: start)?.hasSuffix("/p3") == true)
    }
    /// Claude opened in a folder with a long name, and the first message half an hour later.
    @Test func aSessionThatBeginsToWorkIsLookedForAtOnce() throws {
        let fm = FileManager.default, dir = fm.temporaryDirectory.appending(path: "told-\(UUID().uuidString)"); defer { try? fm.removeItem(at: dir) }; try fm.createDirectory(at: dir.appending(path: "short"), withIntermediateDirectories: true)
        let looks = ChatLooks(), start = Date(), opened = start.addingTimeInterval(-5); func ask(_ s: Double, _ told: Date) -> String? { looks.place(of: "s", in: dir.path, told: told, now: start.addingTimeInterval(s)) }
        for i in 0..<120 { #expect(ask(Double(i) * 15, opened) == nil) }; #expect(looks.searches < 9, "\(looks.searches)")
        // It says that it works a moment before its chat is there.
        let works = start.addingTimeInterval(1795); #expect(ask(1800, works) == nil); try Data().write(to: dir.appending(path: "short/s.jsonl"))
        let found = (1...8).first { ask(1800 + Double($0) * 15, works) != nil }; #expect(found.map { $0 <= 4 } == true, "found after \((found ?? 99) * 15) s")
    }
}
