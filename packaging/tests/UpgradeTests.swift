import Foundation
import Testing

/// A pretend Mac: one home folder inside the test's own folder, with launchd, open and SSH simulated.
struct Mac {
    static let env = ProcessInfo.processInfo.environment
    static let newName = "Mac Agent Helper", oldName = "Agent Helper"
    static let newApp = URL(fileURLWithPath: env["TEST_APP"]!)
    static func oldApp(_ build: String = "202602010000") -> URL {
        URL(fileURLWithPath: env["TEST_ROOT"]!).appending(path: "old/\(build)/\(oldName).app")
    }
    let home: URL, project: URL
    var apps: URL { home.appending(path: "Applications") }
    /// The two names of the command: the first one, and the one people and agents type.
    var link: URL { home.appending(path: ".local/bin/agentbar") }
    var named: URL { home.appending(path: ".local/bin/MacAgentHelper") }
    var data: URL { home.appending(path: "Library/Application Support/AgentHelper") }
    var previous: URL { data.appending(path: "previous.app") }
    var job: URL { home.appending(path: "Library/LaunchAgents/com.agenthelper.helper.plist") }
    var isRunning: Bool { FileManager.default.fileExists(atPath: home.appending(path: "running").path) }
    func app(_ name: String = newName) -> URL { apps.appending(path: name + ".app") }

    init(homePrefix: String = "mac-") throws {
        let root = URL(fileURLWithPath: try #require(Self.env["TEST_ROOT"]))
        home = root.appending(path: homePrefix + UUID().uuidString)
        project = root.appending(path: "Example project")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    /// Tests that run for every step make hundreds of these. Each clears its own, so they never fill the disk.
    func clear() { try? FileManager.default.removeItem(at: home) }

    /// Returns false when the run was cut off by STOP_AT.
    @discardableResult
    func script(_ path: String, _ args: [String] = [], env: [String: String] = [:], succeeds: Bool = true) throws -> Bool {
        let (status, output) = try run(path, args, env: env)
        guard let status else { return false }
        try #require((status == 0) == succeeds, "\(output)")
        return true
    }

    /// The exit status, or nil when the run was cut off, and everything it said.
    func run(_ path: String, _ args: [String] = [], env: [String: String] = [:]) throws -> (status: Int32?, output: String) {
        let action = Process()
        action.executableURL = URL(fileURLWithPath: "/bin/zsh")
        action.arguments = ["-f", project.appending(path: path).path] + args
        action.environment = ["HOME": home.path, "TEST_ROOT": home.deletingLastPathComponent().path,
                              "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"].merging(env) { _, new in new }
        let output = Pipe()
        action.standardOutput = output
        action.standardError = output
        try action.run()
        let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        action.waitUntilExit()
        return (env["STOP_AT"] != nil && action.terminationReason == .uncaughtSignal ? nil : action.terminationStatus, result)
    }

    @discardableResult
    func deploy(_ app: URL, env: [String: String] = [:], succeeds: Bool = true) throws -> Bool {
        try script("packaging/deploy.sh", [app.path, "no"], env: env, succeeds: succeeds)
    }

    /// The version before the command had a second name, as its own installer left it.
    func deployFromBefore(_ app: URL = oldApp()) throws {
        try deploy(app)
        try FileManager.default.removeItem(at: named)
    }
    /// What the command says under this name.
    func ask(_ command: URL, _ words: [String] = ["show"]) throws -> Int32 {
        let p = Process(); p.executableURL = command; p.arguments = words
        p.environment = ["HOME": home.path, "TEST_ROOT": home.deletingLastPathComponent().path]
        try p.run(); p.waitUntilExit(); return p.terminationStatus
    }

    func events() throws -> [String] {
        try String(contentsOf: home.appending(path: "events"), encoding: .utf8).components(separatedBy: "\n").filter { !$0.isEmpty }
    }

    func info(_ app: URL, _ key: String) throws -> String {
        let data = try Data(contentsOf: app.appending(path: "Contents/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        return try #require(plist?[key] as? String)
    }

    /// One app, under the name it was built with, running, with the job and the command pointing at it and nothing left over.
    @discardableResult
    func settled(in folder: String = "Applications") throws -> String {
        let place = home.appending(path: folder)
        let found = try FileManager.default.contentsOfDirectory(atPath: place.path)
        try #require(found.count == 1, "\(found)")
        let app = place.appending(path: found[0]), name = try info(app, "CFBundleName")
        #expect(found[0] == name + ".app")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == app.appending(path: "Contents/MacOS/agentbar").path)
        #expect(FileManager.default.isExecutableFile(atPath: link.path))
        // An earlier version that was put back may have only the first name.
        let second = try? FileManager.default.destinationOfSymbolicLink(atPath: named.path)
        #expect(second == app.appending(path: "Contents/MacOS/agentbar").path || second == nil && name == Self.oldName, "\(second ?? "none")")
        let agent = try PropertyListSerialization.propertyList(from: Data(contentsOf: job), format: nil) as? [String: Any]
        #expect(agent?["ProgramArguments"] as? [String] == [app.appending(path: "Contents/MacOS/agent-helperd").path])
        #expect(isRunning)
        let kept = try FileManager.default.contentsOfDirectory(atPath: data.path)
        #expect(!kept.contains { $0.hasPrefix(".saved-copy") }, "\(kept)")
        return name
    }

    /// Starts the installed menu app for real. It waits to be told to quit.
    func openMenu(_ app: URL, _ manner: String = "") throws -> Process {
        let menu = Process()
        menu.executableURL = app.appending(path: "Contents/MacOS/AgentHelperApp")
        menu.arguments = ["stay", manner]
        try menu.run()
        return menu
    }
}

struct UpgradeTests {
    private let files = FileManager.default

    @Test func upgradeThenGoBackAndForward() throws {
        let mac = try Mac()
        try mac.deploy(Mac.oldApp())
        #expect(try mac.settled() == Mac.oldName)
        let marker = mac.data.appending(path: "keep")
        try Data([42]).write(to: marker)

        try mac.script("tools/install.sh")
        #expect(try mac.settled() == Mac.newName)
        #expect(try mac.info(mac.previous, "CFBundleVersion") == "202602010000")
        // The same build again must not push out the copy to go back to.
        try mac.script("tools/install.sh")
        #expect(try mac.info(mac.previous, "CFBundleVersion") == "202602010000")

        try mac.deploy(mac.previous)
        #expect(try mac.settled() == Mac.oldName)
        #expect(try mac.info(mac.previous, "CFBundleName") == Mac.newName)
        try mac.deploy(mac.previous)
        #expect(try mac.settled() == Mac.newName)
        #expect(try mac.info(mac.previous, "CFBundleName") == Mac.oldName)
        #expect(try Data(contentsOf: marker) == Data([42]))
    }

    private func stop(_ mac: Mac) throws -> Int? {
        (try PropertyListSerialization.propertyList(from: Data(contentsOf: mac.job), format: nil) as? [String: Any])?["ExitTimeOut"] as? Int
    }

    /// The version before asked macOS for no longer stop. Its job is ours all the same, or it could never be updated.
    @Test func aJobFromBeforeTheLongerStopIsUpdated() throws {
        let mac = try Mac(); defer { mac.clear() }
        try mac.deploy(Mac.oldApp())
        let cut = Process(); cut.executableURL = URL(fileURLWithPath: "/usr/bin/plutil"); cut.arguments = ["-remove", "ExitTimeOut", mac.job.path]
        try cut.run(); cut.waitUntilExit(); #expect(try stop(mac) == nil)
        try mac.script("tools/install.sh")
        #expect(try mac.settled() == Mac.newName && stop(mac) == 20)
    }

    /// Going back to a version whose own installer does not know the longer stop gives it the job it knows.
    @Test func anOlderVersionGetsTheJobItKnows() throws {
        let mac = try Mac(); defer { mac.clear() }
        let old = mac.home.appending(path: "older/\(Mac.newName).app"), inside = old.appending(path: "Contents/Resources/install/service.sh")
        try files.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true); try files.copyItem(at: Mac.newApp, to: old)
        try Data(String(contentsOf: inside, encoding: .utf8).replacingOccurrences(of: "ExitTimeOut", with: "SomethingElse").utf8).write(to: inside)
        for a in [["/usr/bin/plutil", "-replace", "CFBundleVersion", "-string", "202603010000", old.appending(path: "Contents/Info.plist").path], ["/usr/bin/codesign", "--force", "--options", "runtime", "--timestamp=none", "--sign", "-", old.path]] {
            let p = Process(); p.executableURL = URL(fileURLWithPath: a[0]); p.arguments = Array(a.dropFirst()); try p.run(); p.waitUntilExit(); try #require(p.terminationStatus == 0)
        }
        try mac.script("tools/install.sh"); #expect(try stop(mac) == 20)
        try mac.deploy(old, succeeds: false); #expect(try stop(mac) == 20)          // not by accident
        try mac.script("packaging/deploy.sh", [old.path, "no", "--replace-newer"]); #expect(try stop(mac) == nil)
        try mac.script("tools/install.sh"); #expect(try mac.settled() == Mac.newName && stop(mac) == 20)
    }

    @Test func failedUpgradeRestoresTheOldName() throws {
        let mac = try Mac()
        try mac.deployFromBefore()
        let job = try Data(contentsOf: mac.job)
        try mac.deploy(Mac.newApp, env: ["NO_REPLY": Mac.newName], succeeds: false)
        #expect(try mac.settled() == Mac.oldName)
        #expect(try Data(contentsOf: mac.job) == job)
        #expect(!files.fileExists(atPath: mac.previous.path))
        #expect(throws: (any Error).self) { try files.destinationOfSymbolicLink(atPath: mac.named.path) }
    }

    // MARK: The two names of the command

    @Test func aFreshInstallHasBothNames() throws {
        let mac = try Mac(); defer { mac.clear() }
        try mac.deploy(Mac.newApp); try mac.settled()
        for command in [mac.link, mac.named, mac.app().appending(path: "Contents/MacOS/MacAgentHelper")] { #expect(try mac.ask(command) == 0) }
        #expect(try mac.events().suffix(3) == ["show", "show", "show"])
        try mac.script("tools/uninstall.sh")
        #expect(try files.contentsOfDirectory(atPath: mac.link.deletingLastPathComponent().path).isEmpty)
    }

    @Test func anUpdateFromTheFirstNameHasBoth() throws {
        let mac = try Mac(); defer { mac.clear() }
        try mac.deployFromBefore(); #expect(try mac.settled() == Mac.oldName)
        try mac.deploy(Mac.newApp); #expect(try mac.settled() == Mac.newName)
        for command in [mac.link, mac.named] { #expect(try mac.ask(command) == 0) }
        // Going back to a version from before keeps both: they lead to a program that every version has.
        try mac.deploy(mac.previous); #expect(try mac.settled() == Mac.oldName)
        for command in [mac.link, mac.named] { #expect(try mac.ask(command) == 0) }
        // An older remover knows one name only. What it leaves leads nowhere, is ours, and does not stand in the way.
        try mac.script("tools/uninstall.sh")
        try files.createSymbolicLink(atPath: mac.named.path, withDestinationPath: mac.app(Mac.oldName).appending(path: "Contents/MacOS/agentbar").path)
        try mac.deploy(Mac.newApp); #expect(try mac.settled() == Mac.newName)
    }

    /// A program or a link of somebody else under either name stops an install, an update and a removal, and stays as it was.
    @Test(arguments: ["agentbar", "MacAgentHelper"], [false, true]) func aForeignCommandStays(_ name: String, _ isLink: Bool) throws {
        let theirs = Data("not ours".utf8), elsewhere = "/Elsewhere/Mac Agent Helper.app/Contents/MacOS/\(name)"
        for installed in [false, true] {
            let mac = try Mac(); defer { mac.clear() }
            if installed { try mac.deployFromBefore() }
            let place = mac.home.appending(path: ".local/bin/" + name)
            try files.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true); try? files.removeItem(at: place)
            if isLink { try files.createSymbolicLink(atPath: place.path, withDestinationPath: elsewhere) } else { try theirs.write(to: place) }
            for (script, words) in [("packaging/deploy.sh", [Mac.newApp.path, "no"]), ("tools/uninstall.sh", ["--force"])] {
                let (status, output) = try mac.run(script, words)
                #expect(status != 0 && output.contains("Another command uses ~/.local/bin/\(name). Set it aside first."), "\(output)")
                #expect(isLink ? try files.destinationOfSymbolicLink(atPath: place.path) == elsewhere : try Data(contentsOf: place) == theirs)
                #expect(mac.isRunning == installed && files.fileExists(atPath: mac.app(Mac.oldName).path) == installed && !files.fileExists(atPath: mac.app().path))
            }
        }
    }

    static let lastStep = 62
    /// Cuts the upgrade off before every step in turn. A second try that fails must leave a working copy, and a good one must finish.
    @Test(arguments: 1...lastStep) func interruptedUpgrade(at step: Int) throws {
        let mac = try Mac()
        defer { mac.clear() }
        try mac.deployFromBefore()
        try files.copyItem(at: Mac.oldApp("202601010000"), to: mac.previous)
        let menu = try mac.openMenu(mac.app(Mac.oldName))
        defer { if menu.isRunning { menu.terminate() } }

        let finished = try mac.deploy(Mac.newApp, env: ["STOP_AT": "\(step)"])
        if step == 1 { #expect(!finished) }
        if step == Self.lastStep { #expect(finished, "Raise lastStep. The upgrade has more steps now.") }

        try mac.deploy(Mac.newApp, env: ["NO_REPLY": Mac.newName], succeeds: false)
        if try mac.settled() == Mac.oldName {
            #expect(try mac.info(mac.previous, "CFBundleVersion") == "202601010000")
        }
        try mac.deploy(Mac.newApp)
        #expect(try mac.settled() == Mac.newName)
        #expect(try mac.info(mac.previous, "CFBundleVersion") == "202602010000")
        #expect(!menu.isRunning)
        #expect(try mac.events().contains("open"))
    }

    /// Putting things back can be cut off too.
    @Test(arguments: 1...34) func interruptedRecovery(at step: Int) throws {
        let mac = try Mac()
        defer { mac.clear() }
        if step % 2 == 0 { try mac.deployFromBefore() } else { try mac.deploy(Mac.oldApp()) }
        try #require(try !mac.deploy(Mac.newApp, env: ["STOP_AT": "reply"]))        // everything has moved, nothing is confirmed
        #expect(files.fileExists(atPath: mac.app().path) && !files.fileExists(atPath: mac.app(Mac.oldName).path))
        try mac.deploy(Mac.newApp, env: ["STOP_AT": "\(step)"])
        try mac.deploy(Mac.newApp)
        #expect(try mac.settled() == Mac.newName)
        #expect(try mac.info(mac.previous, "CFBundleName") == Mac.oldName)
    }

    @Test(arguments: 1...lastStep) func interruptedFirstInstall(at step: Int) throws {
        let mac = try Mac()
        defer { mac.clear() }
        try mac.deploy(Mac.newApp, env: ["STOP_AT": "\(step)"])
        try mac.deploy(Mac.newApp)
        #expect(try mac.settled() == Mac.newName)
    }

    @Test func onlyTheInstalledMenuIsClosed() throws {
        let mac = try Mac()
        try mac.deploy(Mac.oldApp())
        let mine = try mac.openMenu(mac.app(Mac.oldName)), other = try mac.openMenu(Mac.newApp)
        defer { for menu in [mine, other] where menu.isRunning { menu.terminate() } }
        try mac.deploy(Mac.newApp)
        #expect(!mine.isRunning)
        #expect(other.isRunning)
        #expect(try mac.events().last == "open")
    }

    @Test(arguments: [Mac.oldName, Mac.newName]) func removeEitherName(_ name: String) throws {
        let mac = try Mac()
        try mac.deploy(name == Mac.oldName ? Mac.oldApp() : Mac.newApp)
        #expect(try mac.settled() == name)
        try mac.script("tools/uninstall.sh")
        #expect(try files.contentsOfDirectory(atPath: mac.apps.path).isEmpty)
        #expect(!files.fileExists(atPath: mac.job.path))
        for name in [mac.link, mac.named] { #expect(throws: (any Error).self) { try files.destinationOfSymbolicLink(atPath: name.path) } }
        #expect(!mac.isRunning)
        #expect(files.fileExists(atPath: mac.data.path))
    }

    @Test func refuseTwoCopies() throws {
        for folder in ["Applications", "Shared"] {
            let mac = try Mac()
            try mac.deploy(Mac.oldApp())
            let second = mac.home.appending(path: "\(folder)/\(Mac.newName).app")
            try files.createDirectory(at: second.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: Mac.newApp, to: second)
            let before = try mac.events()
            try mac.deploy(Mac.newApp, succeeds: false)
            try mac.script("tools/uninstall.sh", ["--force"], succeeds: false)
            #expect(files.fileExists(atPath: second.path) && files.fileExists(atPath: mac.app(Mac.oldName).path))
            #expect(try mac.events() == before)
        }
    }

    @Test(arguments: [Mac.oldName, Mac.newName]) func refuseForeignApp(_ name: String) throws {
        let mac = try Mac(), contents = mac.app(name).appending(path: "Contents")
        try files.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.other"], format: .xml, options: 0)
        try info.write(to: contents.appending(path: "Info.plist"))
        try mac.deploy(Mac.newApp, succeeds: false)
        try mac.script("tools/uninstall.sh", ["--force"], succeeds: false)
        #expect(try Data(contentsOf: contents.appending(path: "Info.plist")) == info)
        #expect(try files.contentsOfDirectory(atPath: mac.apps.path) == [name + ".app"])
    }

    @Test func refuseLinkToAnotherFolder() throws {
        let mac = try Mac(), other = "/Elsewhere/\(Mac.oldName).app/Contents/MacOS/agentbar"
        try files.createDirectory(at: mac.link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createSymbolicLink(atPath: mac.link.path, withDestinationPath: other)
        try mac.deploy(Mac.newApp, succeeds: false)
        #expect(try files.destinationOfSymbolicLink(atPath: mac.link.path) == other)
        #expect(!files.fileExists(atPath: mac.job.path))
    }

    /// Macs are updated one at a time. Both must answer through the same command meanwhile.
    @Test func oneMacNewAndOneOld() throws {
        let updated = try Mac(), waiting = try Mac()
        for mac in [updated, waiting] {
            try files.createDirectory(at: mac.home.appending(path: "Shared"), withIntermediateDirectories: true)
            try mac.deploy(Mac.oldApp())
        }
        try updated.script("tools/install.sh", ["--on", "test-mac"])
        #expect(try updated.settled(in: "Shared") == Mac.newName)
        #expect(try waiting.settled(in: "Shared") == Mac.oldName)
        for mac in [updated, waiting] {
            let ask = Process()
            ask.executableURL = mac.link
            ask.arguments = ["show"]
            ask.environment = ["HOME": mac.home.path, "TEST_ROOT": mac.home.deletingLastPathComponent().path]
            try ask.run()
            ask.waitUntilExit()
            #expect(ask.terminationStatus == 0)
            #expect(try mac.events().last == "show")
        }
    }
}
