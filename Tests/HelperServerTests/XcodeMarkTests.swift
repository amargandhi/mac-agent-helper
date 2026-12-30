import Foundation
import Testing
@testable import HelperServer
import HelperCore

struct XcodeMarkTests {
    // Over a minute old, so that a question is not answered from them.
    private let xcode = CanCheck("xcode", "xcode", "Xcode", .yes, "Selected.", at: Date().addingTimeInterval(-100), from: "helper")
    private let drive = CanCheck("drives", "NAS", "NAS", .no, "Not answering.", at: Date().addingTimeInterval(-100), from: "helper")

    @Test func aDayOfTenMinuteBeats() throws {
        let start = ContinuousClock.now, both = [xcode, drive]
        var last: CanWatch.HeldXcode?, whole = 0, drives = 0
        for beat in 0..<144 {
            let now = start + .seconds(beat * 600)
            let answer: [CanCheck]
            if let last, last.matches("same", now: now, every: 600, hour: 3600) {
                answer = last.checks + [drive]
            } else {
                whole += 1; answer = both
                last = CanWatch.HeldXcode(both, mark: "same", finished: now + .seconds(1))
            }
            drives += answer.filter { $0.topic == "drives" }.count
            #expect(answer.map(\.topic) == ["xcode", "drives"])
        }
        #expect(whole == 24); #expect(drives == 144)
        let good = try #require(CanWatch.HeldXcode(both, mark: "same", finished: start))
        #expect(good.matches("same", now: start + .seconds(3299), every: 600, hour: 3600))
        #expect(good.matches("same", now: start + .seconds(3300), every: 600, hour: 3600) == false)
        #expect(good.matches(nil, now: start, every: 600, hour: 3600) == false)
        #expect(CanWatch.HeldXcode(both, mark: nil, finished: start) == nil)
        #expect(CanWatch.HeldXcode([drive], mark: "same", finished: start) == nil)
    }

    @Test func everyBeatHasBothTopicsAndAskingChecksAgain() async throws {
        let r = try await Rig(); defer { r.done() }; await r.fill()
        let hub = r.hub, all = Counter(), drives = Counter(), both = [xcode, drive]
        await hub.works.use(all: { all.add(); return both }, drives: {
            let previous = await hub.can
            #expect(previous?.map(\.topic) == ["xcode", "drives"])
            drives.add()
            return [CanCheck("drives", "NAS", "NAS", .yes, "Round \(drives.count)", from: "helper")]
        }, mark: { "same" })
        let loop = Task { await hub.works.keepFresh(hub, every: 0.2) }; defer { loop.cancel() }
        #expect(try await soon { drives.count >= 3 })
        loop.cancel(); await loop.value
        let latest = try #require(await hub.can)
        #expect(all.count == 1); #expect(latest.map(\.id) == both.map(\.id))
        let first = try #require(latest.first), last = try #require(latest.last)
        #expect(first.at > xcode.at && first.at <= last.at)
        #expect(first.answer == .yes && last.why == "Round \(drives.count)")
        let answer = await r.ask("can")
        #expect(answer.error == nil); #expect(all.count == 2); #expect(await hub.can == both)
    }

    @Test func aChangeDuringTheProbeAndEachFaultForceTheNextWholeCheck() async throws {
        let r = try await Rig(); defer { r.done() }
        let hub = r.hub, all = Counter(), drives = Counter(), both = [xcode, drive]
        await hub.works.use(all: {
            all.add()
            let answer: CanCheck.Answer = all.count == 2 ? .no : all.count == 3 ? .unknown : .yes
            return both + [CanCheck("xcode", "licence", "Licence", answer, "Checked.")]
        }, drives: { drives.add(); return [both[1]] }, mark: { all.count == 0 ? "before" : "after" })
        let loop = Task { await hub.works.keepFresh(hub, every: 0.1) }; defer { loop.cancel() }
        #expect(try await soon { drives.count > 0 })
        loop.cancel(); await loop.value
        #expect(all.count == 4); #expect(await hub.can?.map(\.topic) == ["xcode", "xcode", "drives"])
    }

    @Test func aQuestionWaitsForDrivesEvenWhenTheyFail() async throws {
        let r = try await Rig(); defer { r.done() }
        let hub = r.hub, all = Counter(), drives = Counter(), both = [xcode, drive]
        let (wait, release) = AsyncStream.makeStream(of: Void.self); defer { release.finish() }
        await hub.works.use(all: {
            all.add()
            if all.count == 1 { return both }
            #expect(await hub.can == both)
            return [both[0], .none("drives", "Drives", "None.")]
        }, drives: {
            drives.add(); for await _ in wait {}
            return nil
        }, mark: { "same" })
        let loop = Task { await hub.works.keepFresh(hub, every: 0.1) }; defer { loop.cancel() }
        try #require(try await soon { drives.count > 0 })
        // The question times out, but the whole check it asked for still has to finish.
        #expect(await hub.works.recent(hub, wait: 0.1) == both)
        #expect(all.count == 1)
        loop.cancel(); release.finish(); await loop.value
        #expect(try await soon { await hub.can?.last?.isNone == true })
        #expect(all.count == 2 && drives.count == 1)
    }

    @Test func aWholeCheckOfUnderAMinuteAgoAnswersAgain() async throws {
        let r = try await Rig(); defer { r.done() }; let all = Counter()
        await r.hub.works.use(all: { all.add(); return [CanCheck("xcode", "xcode", "Xcode", .yes, "Selected.", from: "helper")] }, drives: { [] }, mark: { "same" })
        for _ in 0..<3 { #expect(await r.hub.works.recent(r.hub, wait: 5)?.count == 1) }
        #expect(all.count == 1)
    }

    @Test func aDrivesOnlyReplyNeedsNoXcodeLine() throws {
        let line = String(decoding: try Wire.encoder().encode(drive), as: UTF8.self)
        let checks = CanWatch.read(line + "\ndone drives\n", topics: ["drives"])
        #expect(checks?.map(\.id) == [drive.id])
        #expect(CanWatch.read(line, topics: ["drives"]) == nil)
    }

    @Test func theMarkFollowsTheInstallationAndIgnoresRewrites() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true); defer { try? fm.removeItem(at: root) }
        func file(_ path: String) -> URL { URL(fileURLWithPath: root.path + path, isDirectory: false) }
        func folder(_ path: String) throws { try fm.createDirectory(at: file(path), withIntermediateDirectories: true) }
        func write(_ path: String, _ text: String) throws {
            try fm.createDirectory(at: file(path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file(path), options: .atomic)
        }
        func date(_ path: String) throws { try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 123456789)], ofItemAtPath: file(path).path) }
        func mark() throws -> String { try #require(XcodeMark.now(root: root.path)) }
        func changes(_ edit: () throws -> Void) throws {
            let old = try mark(); try edit(); let new = try mark(); #expect(old != new)
        }
        let empty = try mark(); #expect(try mark() == empty)
        let app = "/Applications/Xcode.app/Contents", other = "/Tools/Chosen.app/Contents"
        let licence = "/Library/Preferences/com.apple.dt.Xcode.plist", receipts = "/private/var/db/receipts"
        let sim = "/Library/Developer/CoreSimulator", list = sim + "/Images/images.plist"
        try folder(app + "/Developer"); try folder(other + "/Developer")
        try folder(receipts); try date(receipts); try write(licence, "accepted"); try write(list, "one")
        let first = try mark(); #expect(first != empty)
        try write(list, "one"); try date(list); #expect(try mark() == first)
        try changes { try write(list, "two") }
        // What macOS writes: the same systems in another order, with another time, are the same.
        func systems(_ all: [(String, Int)], at: Double) throws {
            let images = all.map { ["uuid": $0.0, "state": $0.1, "lastStateChangeAt": Date(timeIntervalSince1970: at), "runtimeInfo": ["build": "24A1", "bundleIdentifier": "iOS-" + $0.0]] as [String: Any] }
            try PropertyListSerialization.data(fromPropertyList: ["images": images], format: .binary, options: 0).write(to: file(list), options: .atomic)
        }
        try changes { try systems([("a", 5), ("b", 5)], at: 1) }
        let two = try mark(); try systems([("b", 5), ("a", 5)], at: 2); #expect(try mark() == two)
        try changes { try systems([("a", 5), ("b", 4)], at: 2) }; try changes { try systems([("a", 5)], at: 2) }
        try changes { try date(licence) }
        try changes { try write(app + "/version.plist", "27") }
        try changes { try write(app + "/version.plist", "28") }
        try changes { try write(app + "/Info.plist", "28") }
        try changes { try folder("/Applications/Xcode-beta.app") }
        try changes { try write(receipts + "/new.bom", "receipt") }
        try changes { try folder("/Library/Apple/System/Library/Receipts") }
        let frameworks = "/Library/Developer/PrivateFrameworks"
        try changes { try folder(frameworks) }
        let simulatorVersion = frameworks + "/CoreSimulator.framework/Versions/A/Resources/version.plist"
        try write(simulatorVersion, "one"); try changes { try date(simulatorVersion) }
        try changes { try folder(sim + "/Profiles/Runtimes/Test.simruntime") }
        try changes { try folder(XcodeMark.home(NSHomeDirectory()) + sim + "/Profiles/Runtimes/Test.simruntime") }
        let bundle = sim + "/Cryptex/Images/bundle/Test"
        try changes { try folder(bundle) }; try changes { try date(bundle) }

        let link = file("/var/db/xcode_select_link").path
        try folder("/var/db")
        func select(_ target: String) throws { try fm.createSymbolicLink(atPath: link, withDestinationPath: target) }
        try changes { try select(app + "/Developer") }
        try changes { try fm.removeItem(atPath: link); try select(other + "/Developer") }
        try changes { try write(other + "/version.plist", "29") }
        try changes { try write(other + "/Info.plist", "29") }
        try fm.createSymbolicLink(atPath: file("/Tools/Link.app").path, withDestinationPath: "/Volumes/X")
        for target in ["/Volumes/X", "/Network/X", "relative", "/Tools/Link.app/Contents/Developer"] {
            try fm.removeItem(atPath: link); try select(target)
            #expect(XcodeMark.now(root: root.path) == nil)
        }
        try fm.removeItem(atPath: link)
        try fm.createSymbolicLink(atPath: file("/Applications/Xcode-link.app").path, withDestinationPath: "/Volumes/X")
        #expect(XcodeMark.now(root: root.path) == nil)
    }
}
