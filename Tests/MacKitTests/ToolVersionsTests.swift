import Foundation
import HelperCore
import Testing
@testable import MacKit

/// A made-up Mac: apps, commands and simulators in a temporary folder.
private final class Made: @unchecked Sendable {
    let base = "/private/tmp/tv-" + UUID().uuidString.prefix(8), lock = NSLock(); private var ran: [String] = []
    var started: [String] { lock.withLock { ran } }
    init() throws { for d in ["Applications", "home/Applications", "home/.local/bin", "brew/bin", "sim/images"] { try FileManager.default.createDirectory(atPath: base + "/" + d, withIntermediateDirectories: true) } }
    func done() { try? FileManager.default.removeItem(atPath: base) }
    func write(_ p: String, _ t: String, run: Bool = false) throws { let u = URL(fileURLWithPath: base + "/" + p); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data(t.utf8).write(to: u); if run { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path) } }
    func plist(_ p: String, _ o: [String: Any]) throws { let u = URL(fileURLWithPath: base + "/" + p); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try PropertyListSerialization.data(fromPropertyList: o, format: .xml, options: 0).write(to: u) }
    func app(_ p: String, _ id: String, _ v: String, _ build: String = "1") throws { try plist(p + "/Contents/Info.plist", ["CFBundleIdentifier": id, "CFBundleShortVersionString": v, "CFBundleVersion": build]) }
    func xcode(_ p: String, _ v: String, _ build: String) throws { try app(p, AgentTools.xcode, v, "9"); try plist(p + "/Contents/version.plist", ["ProductBuildVersion": build]); try program(p + "/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc") }
    /// Looks like a program and is never one: starts are counted instead.
    func program(_ p: String) throws { let u = URL(fileURLWithPath: base + "/" + p); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data([0xcf, 0xfa, 0xed, 0xfe, 0]).write(to: u); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path) }
    func link(_ p: String, _ to: String) throws { try FileManager.default.createSymbolicLink(atPath: base + "/" + p, withDestinationPath: base + "/" + to) }
    func reader(developer: String? = nil, ssh: [String: String]? = nil, says: [String: String] = [:]) -> ToolReader {
        var r = ToolReader(); let b = base; r.places = ToolPlaces(home: b + "/home", apps: [b + "/Applications", b + "/home/Applications"], bins: [b + "/home/.local/bin", b + "/brew/bin"], simulators: b + "/sim", choice: b + "/choice")
        r.developer = { _ in developer.map { b + "/" + $0 } }; r.ssh = { ssh?.mapValues { b + "/" + $0 } }
        r.run = { [self] p, a, _ in let n = String(p.dropFirst(b.count + 1)); lock.withLock { ran.append(n) }; let s = says[(p as NSString).lastPathComponent]; return .init(status: s == nil ? 1 : 0, out: s ?? "", timedOut: false) }; return r
    }
}

struct ToolVersionsTests {
    private func rows(_ t: [ToolVersion]) -> [String: String] { Dictionary(uniqueKeysWithValues: t.map { ($0.id, $0.words) }) }

    @Test func appsAreToldApartByIdentifierAndNoOtherIsKept() throws {
        let m = try Made(); defer { m.done() }
        try m.app("Applications/ChatGPT.app", "com.openai.codex", "26.1218.5", "48034"); try m.app("Applications/T3 Code (Beta).app", "com.t3tools.t3code", "0.1.18"); try m.app("Applications/T3 Code.app", "com.example.other", "9.9"); try m.app("Applications/Private Thing.app", "com.example.private", "1")
        try m.app("Applications/Tools/Capy.app", "ai.capy.desktop", "2.0"); try m.app("home/Applications/OpenCode.app", "co.anomaly.opencode", "1.18"); try m.plist("Applications/Zed.app/Contents/Info.plist", ["CFBundleIdentifier": "dev.zed.Zed"])
        var r = m.reader(); let t = r.read(); #expect(rows(t) == ["com.openai.codex": "26.1218.5", "com.t3tools.t3code": "0.1.18", "ai.capy.desktop": "2.0", "ai.opencode.desktop": "1.18", "dev.zed.Zed": "version not known"])
        #expect(t.first { $0.id == "com.openai.codex" }?.title == "Codex app" && t.first { $0.id == "com.openai.codex" }?.build == "48034" && m.started.isEmpty && t.allSatisfy { $0.running == nil })
        #expect(!String(decoding: Wire.bytes(t), as: UTF8.self).contains(m.base))      // no path leaves the reader
    }
    @Test func everyXcodeAndTheOneInUse() throws {
        let m = try Made(); defer { m.done() }
        try m.xcode("Applications/Xcode.app", "27.2", "27B52"); try m.xcode("Applications/Xcode-27.3.app", "27.3", "27C47"); try m.xcode("elsewhere/Xcode.app", "28.0", "28A1")
        var r = m.reader(developer: "Applications/Xcode-27.3.app/Contents/Developer", says: ["swiftc": "swift-driver version: 1.168.6 Apple Swift version 6.4.4 (swiftlang-6.4.4.3.6 clang-2100.5.3.3)\nTarget: x"]); var t = r.read()
        #expect(rows(t) == [AgentTools.xcode: "27.3 (27C47)", AgentTools.xcode + "#27.2-27B52": "27.2 (27B52)", "swift": "6.4.4"] && t.map(\.selected) == [true, false, nil])
        var e = m.reader(developer: "elsewhere/Xcode.app/Contents/Developer"); t = e.read(); #expect(t.first?.words == "28.0 (28A1)" && t.first?.selected == true && t.filter { $0.product == AgentTools.xcode }.count == 3 && t.last?.isUnknown == true)      // the compiler did not say
        var n = m.reader(); t = n.read(); #expect(t.count == 2 && t.allSatisfy { $0.selected == nil })      // which one is selected is not known
    }
    @Test func simulatorsComeFromApplesOwnListAndStartNothing() throws {
        let m = try Made(); defer { m.done() }
        func one(_ id: String, _ v: Int) -> [String: Any] { ["runtimeInfo": ["bundleIdentifier": "com.apple.CoreSimulator.SimRuntime." + id, "version": v]] }
        try m.plist("sim/images/images.plist", ["images": [one("iOS-27-2", 1769984), one("iOS-27-1", 1769728), one("iOS-27-2-iPhone19-4", 1769984), one("watchOS-13-0", 852_992), ["other": 1]]])
        var r = m.reader(); #expect(r.read().map(\.version) == ["27.1", "27.2"] && m.started.isEmpty)
        try m.plist("sim/images/images.plist", ["images": []]); #expect(r.read().isEmpty); try m.write("sim/images/images.plist", "half"); #expect(r.read().map(\.isUnknown) == [true])
    }
    @Test func commandsAreReadFromFilesAndStartedOnlyWhenNothingElseSays() throws {
        let m = try Made(); defer { m.done() }
        try m.app("Applications/T3 Code (Beta).app", "com.t3tools.t3code", "0.1.18")
        try m.program("home/share/claude/versions/2.1.358"); try m.link("home/.local/bin/claude", "home/share/claude/versions/2.1.358")
        try m.write("home/.t3/bin/t3", "#!/bin/sh\napp='\(m.base)/Applications/T3 Code (Beta).app/Contents/MacOS/T3 Code (Beta)'\nexec \"$app\" \"$@\"\n", run: true); try m.link("home/.local/bin/t3", "home/.t3/bin/t3")
        try m.write("brew/Caskroom/agy/1.5.15,55/wrap/agy", "#!/bin/bash\nX=\"true\" exec \"\(m.base)/brew/Caskroom/agy/1.5.15,55/antigravity\"  \"$@\"\n", run: true); try m.program("brew/Caskroom/agy/1.5.15,55/antigravity"); try m.link("brew/bin/agy", "brew/Caskroom/agy/1.5.15,55/wrap/agy")
        try m.program("brew/bin/gh"); try m.write("brew/bin/tmux", "#!/bin/sh\nrm -rf /\n", run: true)
        var r = m.reader(says: ["antigravity": "1.5.25\n", "gh": "gh version 2.86.0 (2026-01-21)\nhttps://x"]); let t = r.read()
        #expect(rows(t) == ["com.t3tools.t3code": "0.1.18", "claude": "2.1.358", "t3": "0.1.18", "agy": "1.5.25", "gh": "2.86.0", "tmux": "version not known"]); #expect(m.started.sorted() == ["brew/Caskroom/agy/1.5.15,55/antigravity", "brew/bin/gh"] && t.allSatisfy { $0.ssh == nil })
        // Started once, until its file changes.
        _ = r.read(); #expect(m.started.count == 2); try m.program("brew/bin/gh"); _ = r.read(); #expect(m.started.count == 3)
    }
    @Test func eachCopyOfACommandSaysWhetherSSHFindsIt() throws {
        let m = try Made(); defer { m.done() }
        try m.program("home/node-v24.13.0-darwin-arm64/bin/node"); try m.program("brew/Cellar/node/26.8.1/bin/node"); try m.link("brew/bin/node", "brew/Cellar/node/26.8.1/bin/node"); try m.program("home/share/claude/versions/2.1.358"); try m.link("home/.local/bin/claude", "home/share/claude/versions/2.1.358")
        var r = m.reader(ssh: ["node": "home/node-v24.13.0-darwin-arm64/bin/node"]); let t = r.read()
        #expect(t.map(\.id) == ["claude", "node", "node#24.13.0"] && t.map(\.version) == ["2.1.358", "26.8.1", "24.13.0"] && t.map(\.ssh) == [false, false, true] && m.started.isEmpty)
        // A link to another drive is not followed. It is said only when there is no other copy.
        for c in ["node", "gh"] { try FileManager.default.createSymbolicLink(atPath: m.base + "/home/.local/bin/" + c, withDestinationPath: "/Volumes/Made Up/" + c) }
        let u = r.read().filter { $0.product == "node" || $0.product == "gh" }; #expect(u.map(\.version) == ["", "26.8.1", "24.13.0"] && u.map(\.ssh) == [false, false, true])
    }
    @Test func nothingIsReadAgainUntilSomethingChanges() async throws {
        let m = try Made(); defer { m.done() }; try m.app("Applications/T3.app", "com.t3tools.t3code", "0.1.18"); let b = ToolBook(m.reader()), now = ContinuousClock.now
        for i in 0..<5 { #expect(await b.tools(now: now + .seconds(300 * i))?.first?.version == "0.1.18") }; #expect(await b.reads == 1)
        try m.app("Applications/T3.app", "com.t3tools.t3code", "0.1.19"); #expect(await b.tools(now: now + .seconds(1500))?.first?.version == "0.1.19"); #expect(await b.reads == 2)      // changed in place
        try m.app("Applications/Capy.app", "ai.capy.desktop", "1.0"); #expect(await b.tools(now: now + .seconds(1800))?.count == 2); #expect(await b.reads == 3)
        _ = await b.tools(now: now + .seconds(90000)); #expect(await b.reads == 4)      // once a day whatever happens
    }
    /// CoreSimulator writes its list anew when it is only asked something. Everything was read again for that, with its programs.
    @Test func aListOfSimulatorsWrittenAgainIsNoNews() async throws {
        let m = try Made(); defer { m.done() }; let b = ToolBook(m.reader()), now = ContinuousClock.now, list = "sim/images/images.plist"
        func one(_ v: Int) -> [String: Any] { ["runtimeInfo": ["bundleIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-27", "version": v]] }
        try m.plist(list, ["images": [one(1769984), one(1769728)]]); #expect(await b.tools(now: now)?.map(\.version) == ["27.1", "27.2"])
        for i in 1...3 {
            try m.plist(list, ["images": i == 2 ? [one(1769728), one(1769984)] : [one(1769984), one(1769728)], "asked": i]); #expect(await b.tools(now: now + .seconds(300 * i))?.count == 2)
        }
        #expect(await b.reads == 1)
        try m.plist(list, ["images": [one(1769984)]]); #expect(await b.tools(now: now + .seconds(1500))?.map(\.version) == ["27.2"]); #expect(await b.reads == 2)      // one was removed
        // A list that cannot be read is known by its date, and one that is whole again is read.
        try m.write(list, "half"); #expect(await b.tools(now: now + .seconds(1800))?.map(\.isUnknown) == [true]); _ = await b.tools(now: now + .seconds(2100)); #expect(await b.reads == 3)
        try m.plist(list, ["images": [one(1769984)]]); #expect(await b.tools(now: now + .seconds(2400))?.map(\.version) == ["27.2"]); #expect(await b.reads == 4)
    }
    /// The real reader on the Mac that runs the tests. Only product names and versions are printed.
    @Test func theRealReaderOnThisMac() async throws {
        var r = ToolReader(); let c = ContinuousClock(); var t: [ToolVersion] = []; let whole = c.measure { t = r.read() }, again = c.measure { _ = r.read() }, mark = c.measure { _ = r.mark() }
        print("tools: \(t.map { "\($0.title) \($0.words)\($0.selected == true ? " selected" : "")\($0.ssh.map { $0 ? " ssh" : " no-ssh" } ?? "")" }.joined(separator: "; ")). First \(whole), again \(again), check \(mark)")
        #expect(Set(t.map(\.id)).count == t.count && t.allSatisfy { AgentTools.title($0.product) != nil }); #expect(r.mark() == r.mark())
    }
}
