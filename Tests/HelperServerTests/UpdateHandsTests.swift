import CryptoKit
import Foundation
import Testing
import HelperCore
@testable import HelperServer

struct UpdateHandsTests {
    private let item = UpdateItem(build: "12", version: "1.2", url: "https://example.invalid/app.zip", length: 1, signature: "")
    private let team = "EXAMPLE123"
    private func source(_ key: Curve25519.Signing.PrivateKey = .init(), local: Bool = false) throws -> UpdateSource {
        let info = ["SUFeedURL": local ? "http://127.0.0.1/feed" : "https://example.invalid/feed",
                    "SUPublicEDKey": key.publicKey.rawRepresentation.base64EncodedString()]
        return try #require(UpdateSource(info))
    }

    private struct Files {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        var app: URL { base.appending(path: "Example.app") }
        var zip: URL { base.appending(path: "example.zip") }
        func directory(_ name: String) throws -> URL {
            let u = base.appending(path: name)
            try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            return u
        }
        func remove() { try? FileManager.default.removeItem(at: base) }
        func bundle(id: String = "com.agenthelper.app", build: String = "12", version: String = "1.2") throws {
            _ = try directory("Example.app/Contents/MacOS")
            let info = ["CFBundleIdentifier": id, "CFBundleVersion": build, "CFBundleShortVersionString": version,
                        "CFBundleExecutable": "AgentHelperApp", "CFBundlePackageType": "APPL", "CFBundleInfoDictionaryVersion": "6.0"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appending(path: "Contents/Info.plist"))
        }
        func pack() async throws {
            let r = await Shell.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, zip.path])
            try #require(r.ok)
        }
    }

    @Test func onlyTheExactSignedDownloadPasses() async throws {
        let f = Files(); defer { f.remove() }
        try f.bundle(); try await f.pack()
        let key = Curve25519.Signing.PrivateKey(), s = try source(key), data = try Data(contentsOf: f.zip)
        var i = item
        i.length = Int64(data.count); i.signature = try key.signature(for: data).base64EncodedString()
        try RealUpdateHands.checkDownload(f.zip, i, s)
        let other = try source()
        #expect(throws: UpdateTrouble(.signature)) { try RealUpdateHands.checkDownload(f.zip, i, other) }
        try Data(data.dropLast()).write(to: f.zip)
        #expect(throws: UpdateTrouble(.cutOff)) { try RealUpdateHands.checkDownload(f.zip, i, s) }
        try (data + Data([0])).write(to: f.zip)
        #expect(throws: UpdateTrouble(.feed)) { try RealUpdateHands.checkDownload(f.zip, i, s) }
        var changed = data; changed[0] ^= 1; try changed.write(to: f.zip)
        #expect(throws: UpdateTrouble(.signature)) { try RealUpdateHands.checkDownload(f.zip, i, s) }
    }

    @Test func bothKeysMustVerifyTheSameZipBeforeExtraction() async throws {
        let f = Files(); defer { f.remove() }
        try f.bundle(); try await f.pack()
        let zip = try Data(contentsOf: f.zip)
        let ed = Curve25519.Signing.PrivateKey(), pq = try MLDSA65.PrivateKey()
        let info = ["SUFeedURL": "https://example.invalid/feed", "SUPublicEDKey": ed.publicKey.rawRepresentation.base64EncodedString(),
                    "AgentHelperMLDSA65PublicKey": pq.publicKey.rawRepresentation.base64EncodedString()]
        let pinned = try #require(UpdateSource(info))
        var good = item
        good.length = Int64(zip.count)
        good.signature = try ed.signature(for: zip).base64EncodedString()
        good.mlDSA65Signature = try pq.signature(for: zip).base64EncodedString()
        try RealUpdateHands.checkDownload(f.zip, good, pinned)
        var bad = good
        bad.signature = try Curve25519.Signing.PrivateKey().signature(for: zip).base64EncodedString()
        #expect(throws: UpdateTrouble(.signature)) { try RealUpdateHands.checkDownload(f.zip, bad, pinned) }
        bad = good
        let other = try MLDSA65.PrivateKey().signature(for: zip).base64EncodedString()
        let different = try pq.signature(for: zip + Data([0])).base64EncodedString()
        for wrong: String? in [nil, "", "%", "AA==", other, different] {
            bad.mlDSA65Signature = wrong
            #expect(!Updates.same(good, bad))
            #expect(throws: UpdateTrouble(.signature)) { try RealUpdateHands.checkDownload(f.zip, bad, pinned) }
        }
        // The previous version's persisted ready state is not proof of a dual check.
        let old = Updates(base: f.base, info: info.filter { $0.key != "AgentHelperMLDSA65PublicKey" })
        let saved = good
        try await old.change { $0.ready = saved }
        let next = Updates(base: f.base, info: info)
        let state = await next.state
        #expect(state.ready == nil)
    }

    @Test func extractionKeepsSparkleLinksButRefusesAnEscapeOrAnIncompleteZip() async throws {
        let f = Files(), hands = RealUpdateHands(); defer { f.remove() }
        try f.bundle()
        let versions = "Example.app/Contents/Frameworks/Sparkle.framework/Versions"
        _ = try f.directory(versions + "/B")
        let current = f.base.appending(path: versions + "/Current"), fm = FileManager.default
        try fm.createSymbolicLink(atPath: current.path, withDestinationPath: "B")
        try await f.pack()
        let good = try f.directory("good"), app = try await hands.unpack(f.zip, to: good)
        #expect(app.url.lastPathComponent == "Example.app")
        #expect(try fm.destinationOfSymbolicLink(atPath: good.appending(path: versions + "/Current").path) == "B")
        // The command's second name may be there too, and leads nowhere but to the program beside it.
        let bin = app.url.appending(path: "Contents/MacOS"), named = bin.appending(path: "MacAgentHelper").path
        try fm.createSymbolicLink(atPath: named, withDestinationPath: "agentbar"); _ = try UpdateBundle(in: good)
        for wrong in ["./agentbar", "agent-helperd", "../MacOS/agentbar", "/usr/bin/true", bin.appending(path: "agentbar").path] {
            try fm.removeItem(atPath: named); try fm.createSymbolicLink(atPath: named, withDestinationPath: wrong); #expect(throws: UpdateTrouble(.signature), "\(wrong)") { try UpdateBundle(in: good) }
        }
        try fm.removeItem(atPath: named); let other = bin.appending(path: "MacAgentHelper2").path
        try fm.createSymbolicLink(atPath: other, withDestinationPath: "agentbar"); #expect(throws: UpdateTrouble(.signature)) { try UpdateBundle(in: good) }; try fm.removeItem(atPath: other)
        // Reopening a cached copy must catch a link added since the first walk.
        try fm.createSymbolicLink(atPath: app.url.appending(path: "added").path, withDestinationPath: "../outside")
        #expect(throws: UpdateTrouble(.signature)) { try UpdateBundle(in: good) }

        let zip = try Data(contentsOf: f.zip)
        try Data(zip.dropLast(22)).write(to: f.zip)
        await #expect(throws: UpdateTrouble(.signature)) { try await hands.unpack(f.zip, to: f.directory("short")) }
        // Change the same-length name in both the directory and the local headers. Even the outside path is inside this fixture.
        var outside = zip
        let original = Data("Example.app/".utf8), replacement = Data("../move.app/".utf8)
        while let range = outside.range(of: original) { outside.replaceSubrange(range, with: replacement) }
        try #require(outside != zip)
        try outside.write(to: f.zip)
        let place = try f.directory("path")
        await #expect(throws: UpdateTrouble(.signature)) { try await hands.unpack(f.zip, to: place) }
        #expect(try fm.contentsOfDirectory(atPath: place.path).isEmpty)
        #expect(!fm.fileExists(atPath: f.base.appending(path: "move.app").path))

        try fm.removeItem(at: current)
        try fm.createSymbolicLink(atPath: current.path, withDestinationPath: "../../../../../move.app")
        try fm.removeItem(at: f.zip)
        try await f.pack()
        await #expect(throws: UpdateTrouble(.signature)) { try await hands.unpack(f.zip, to: f.directory("link")) }
    }

    @Test func aRealSignatureMustHoldAndBelongToTheTeam() async throws {
        let f = Files(), s = try source(); defer { f.remove() }
        try f.bundle()
        // Only the executable bytes, never run. All changes are to the disposable copies.
        let stub = try Data(contentsOf: URL(fileURLWithPath: "/usr/bin/true"))
        func sign(_ args: [String]) async throws {
            let r = await Shell.run("/usr/bin/codesign", args)
            try #require(r.ok)
        }
        for name in ["agent-helperd", "agentbar", "AgentHelperApp"] {
            let part = f.app.appending(path: "Contents/MacOS/" + name)
            try stub.write(to: part)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: part.path)
            if name == "AgentHelperApp" { try await sign(["--remove-signature", part.path]) }
            else { try await sign(["--force", "--sign", "-", "--timestamp=none", "--identifier", "test." + name, part.path]) }
        }
        let resource = try f.directory("Example.app/Contents/Resources").appending(path: "sample.txt")
        try Data("before".utf8).write(to: resource)
        await #expect(throws: UpdateTrouble(.signature)) { try await RealUpdateHands.checkApp(UpdateBundle(in: f.base), item, s, team: team) }
        try await sign(["--sign", "-", "--timestamp=none", f.app.path])
        try await f.pack()
        let copy = try await RealUpdateHands().unpack(f.zip, to: f.directory("unpacked"))
        // The identity and seal survive extraction. An ad hoc signature still has no Apple signing team.
        await #expect(throws: UpdateTrouble(.team)) { try await RealUpdateHands.checkApp(copy, item, s, team: team) }
        try Data("after".utf8).write(to: copy.url.appending(path: "Contents/Resources/sample.txt"))
        await #expect(throws: UpdateTrouble(.signature)) { try await RealUpdateHands.checkApp(copy, item, s, team: team) }
    }

    @Test func aGoodCommandResultCannotExcuseTheWrongBundleOrAnUnknownTeam() async throws {
        let f = Files(), s = try source(); defer { f.remove() }
        let yes: RealUpdateHands.CodeSign = { _ in
            Issue.record("The plist and team must be checked before running codesign.")
            return (0, false)
        }
        for (id, build, version) in [("com.example.other", "12", "1.2"), ("com.agenthelper.app", "11", "1.2"), ("com.agenthelper.app", "12", "1.1")] {
            try f.bundle(id: id, build: build, version: version)
            await #expect(throws: UpdateTrouble(.signature)) { try await RealUpdateHands.checkApp(UpdateBundle(in: f.base), item, s, team: team, codesign: yes) }
        }
        try f.bundle()
        for bad in [nil, "", "bad team"] as [String?] {
            await #expect(throws: UpdateTrouble(.team)) { try await RealUpdateHands.checkApp(UpdateBundle(in: f.base), item, s, team: bad, codesign: yes) }
        }
    }

    @Test func bundleVersionsThatDifferOnlyAfterTheTwentiethCharacterAreDistinct() async throws {
        let f = Files(), s = try source(); defer { f.remove() }
        var release = item
        release.version = "1234567890.1234567890.1"
        try f.bundle(version: release.version)
        let yes: RealUpdateHands.CodeSign = { _ in (0, false) }
        try await RealUpdateHands.checkApp(UpdateBundle(in: f.base), release, s, team: team, codesign: yes)
        try f.bundle(version: "1234567890.1234567890.2")
        await #expect(throws: UpdateTrouble(.signature)) {
            try await RealUpdateHands.checkApp(UpdateBundle(in: f.base), release, s, team: team, codesign: yes)
        }
    }

    @Test func onlyAClearYesForEveryPartAndAppleCounts() async throws {
        let f = Files(), s = try source(); defer { f.remove() }
        try f.bundle()
        let strict = ["--verify", "--strict"], by = "-R=anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        let id = strict + ["--deep", "-R=identifier \"com.agenthelper.app\"", f.app.path]
        let parts = [f.app] + ["agent-helperd", "agentbar", "AgentHelperApp"].map { f.app.appending(path: "Contents/MacOS/" + $0) }
        var checks = parts.map { strict + [by, $0.path] }
        let apple = strict + ["--deep", "-R=anchor apple generic and notarized", f.app.path]
        func check(_ source: UpdateSource, refuse: [String]?, status: Int32 = 1, timedOut: Bool = false) async throws {
            try await RealUpdateHands.checkApp(UpdateBundle(in: f.base), item, source, team: team) { args in
                #expect(args == id || checks.contains(args) || (!source.isTest && args == apple))
                if let refuse, args == refuse { return (status, timedOut) }
                return (0, false)
            }
        }
        try await check(s, refuse: nil)
        // The present name of the command, where the app has one, has to be theirs too.
        let named = f.app.appending(path: "Contents/MacOS/MacAgentHelper"), itself = strict + [by, named.path]
        checks.append(itself); try await check(s, refuse: itself)
        try FileManager.default.createSymbolicLink(atPath: named.path, withDestinationPath: "agentbar")
        try await check(s, refuse: nil)
        await #expect(throws: UpdateTrouble(.signature)) { try await check(s, refuse: id) }
        for part in checks { await #expect(throws: UpdateTrouble(.team)) { try await check(s, refuse: part) } }
        let failures: [Int32] = [-1, 1, 2, 127]
        for status in failures { await #expect(throws: UpdateTrouble(.notChecked)) { try await check(s, refuse: apple, status: status) } }
        await #expect(throws: UpdateTrouble(.notChecked)) { try await check(s, refuse: apple, status: 0, timedOut: true) }
        let local = try source(local: true)
        try await check(local, refuse: apple)
        await #expect(throws: UpdateTrouble(.team)) { try await check(local, refuse: checks[0]) }
    }
}
