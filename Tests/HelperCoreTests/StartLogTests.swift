import Foundation
import Testing
@testable import HelperCore

@Suite struct StartLogTests {
    private func withFile(_ test: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try test(folder.appending(path: "starts"))
    }

    @Test func workSurvivesUnmappingWithoutAnEnd() throws {
        try withFile { file in
            for i in 1...3 {
                let log = StartLog.open(file)
                #expect(log.off.isEmpty)
                log.begin(.chats); log.begin(.chats); log.end(.chats)
                if i == 3 { log.begin(.storage) }
            }
            let fourth = StartLog.open(file)
            #expect(fourth.off == [.chats])
            fourth.begin(.storage); fourth.begin(.vpn)
            let fifth = StartLog.open(file)
            #expect(fifth.off == [.chats, .storage])
            #expect(fifth.turnOn() == [.chats, .storage])
            #expect(fifth.off.isEmpty)
        }
    }

    @Test func noWorkAtTheTime() throws {
        try withFile { file in
            for _ in 1...6 {
                let log = StartLog.open(file)
                #expect(log.off.isEmpty)
                log.begin(.agents); log.end(.agents)
            }
            #expect(StartLog.open(file).off == Set(StartLog.Part.allCases))
        }
    }

    @Test func stopsBreakTheRun() throws {
        try withFile { file in
            for how in [StartLog.End.well, .failed] {
                for _ in 1...2 { StartLog.open(file).begin(.chats) }
                let stopped = StartLog.open(file)
                stopped.begin(.chats); stopped.ended(how)
                for _ in 1...3 {
                    let next = StartLog.open(file)
                    #expect(next.off.isEmpty)
                    next.begin(.chats)
                }
                let log = StartLog.open(file)
                #expect(log.off == [.chats])
                log.begin(.vpn); log.ended(how)
                let reset = StartLog.open(file)
                #expect(reset.off.isEmpty)
                reset.ended(.well)
            }
        }
    }

    @Test func elapsedTimeAndAge() throws {
        try withFile { file in
            let now = Date(timeIntervalSince1970: 5000)
            for _ in 1...3 { StartLog.open(file, now: now).begin(.macs) }
            let long = StartLog.open(file, now: now.addingTimeInterval(3600))
            #expect(long.off.isEmpty)
            long.recordLife(120)
            for _ in 1...2 { StartLog.open(file, now: now.addingTimeInterval(3600)).begin(.macs) }
            #expect(StartLog.open(file, now: now.addingTimeInterval(3600)).off.isEmpty)
            for offset in [30.0, 10, 20] { StartLog.open(file, now: now.addingTimeInterval(offset)).begin(.macs) }
            #expect(StartLog.open(file, now: now.addingTimeInterval(40)).off == [.macs])
            #expect(StartLog.open(file, now: now).off.isEmpty)
        }
    }

    /// A chat that ends the helper is not always read in the first two minutes.
    @Test func closingEveryFewMinutesIsFoundToo() throws {
        for (every, off) in [(400.0, Set([StartLog.Part.chats])), (1300, [])] {
            try withFile { file in
                let now = Date(timeIntervalSince1970: 5000)
                for i in 0..<3 {
                    let log = StartLog.open(file, now: now.addingTimeInterval(Double(i) * every)); #expect(log.off.isEmpty)
                    log.begin(.chats); log.recordLife(120.02)
                }
                #expect(StartLog.open(file, now: now.addingTimeInterval(3 * every)).off == off)
            }
        }
    }

    /// The first two minutes can have a night's sleep in them.
    @Test func aSleepRightAfterTheStartIsNoCrashOnItsOwn() throws {
        try withFile { file in
            let now = Date(timeIntervalSince1970: 50_000); StartLog.open(file, now: now).recordLife(28_800)
            #expect(StartLog.open(file, now: now.addingTimeInterval(28_900)).off.isEmpty); #expect(StartLog.open(file, now: now).off.isEmpty)
        }
    }
    /// A part that ends the helper again when it is tried again goes off at once, not after three more times.
    @Test func aPartThatFailsItsSecondChanceIsOffAgain() throws {
        try withFile { file in
            var now = Date(timeIntervalSince1970: 50_000)
            for _ in 0..<3 { StartLog.open(file, now: now).begin(.chats); now += 30 }
            for _ in 0..<4 { let log = StartLog.open(file, now: now); #expect(log.off == [.chats]); log.recordLife(120); log.turnOn(); log.begin(.chats); now += 915 }
        }
    }

    @Test func tiesAfterWrapping() throws {
        try withFile { file in
            for _ in 1...7 { StartLog.open(file).ended(.well) }
            for _ in 1...3 {
                let log = StartLog.open(file)
                log.begin(.extras); log.begin(.readings)
            }
            #expect(StartLog.open(file).off == [.extras])
        }
    }

    @Test func damagedFileAndMissingFolder() throws {
        try withFile { file in
            for size in [13, 512] {
                try Data(repeating: 255, count: size).write(to: file)
                #expect(StartLog.open(file).off.isEmpty)
                let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                #expect(attributes[.size] as? Int == 512)
                #expect(attributes[.posixPermissions] as? Int == 0o600)
                for _ in 1...3 { StartLog.open(file).begin(.awake) }
                #expect(StartLog.open(file).off == [.awake])
            }
            let memory = StartLog.open(file.appending(path: "starts"))
            memory.begin(.vpn); memory.end(.vpn); memory.ended(.well)
            #expect(memory.off.isEmpty)
        }
    }
}
