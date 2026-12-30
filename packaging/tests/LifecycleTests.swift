import Foundation
import Testing

@Suite(.serialized)
struct LifecycleTests {
    private let mac: Mac
    private let files = FileManager.default
    private var home: URL { mac.home }
    private var link: URL { mac.link }
    private var app: URL { mac.app() }
    private var data: URL { mac.data }
    private var job: URL { mac.job }

    init() throws { mac = try Mac() }

    private func script(_ name: String, _ args: [String] = [], env: [String: String] = [:],
                        succeeds: Bool = true) throws {
        try mac.script("tools/\(name).sh", args, env: env, succeeds: succeeds)
    }

    private let ask = "--json snapshot me"
    private func events() throws -> [String] { try mac.events() }

    @Test func reinstallAndRemove() throws {
        try script("install")
        #expect(try files.destinationOfSymbolicLink(atPath: link.path) == app.appending(path: "Contents/MacOS/agentbar").path)
        let marker = data.appending(path: "keep")
        try Data([42]).write(to: marker)
        try script("install")       // the same healthy build again: one question, and nothing is restarted or opened
        #expect(!files.fileExists(atPath: data.appending(path: "previous.app").path))
        try script("uninstall")
        #expect(try events() == ["bootstrap", ask, "open setup", ask, ask, "vpn off", "bootout"])
        for file in [app, job, link, mac.named] { #expect(!files.fileExists(atPath: file.path)) }
        #expect(try Data(contentsOf: marker) == Data([42]))
        try script("uninstall")
    }

    @Test func remoteIsQuietUnlessAskedToOpen() throws {
        try files.createDirectory(at: home.appending(path: "Shared"), withIntermediateDirectories: true)
        try script("install", ["--on", "test-mac"])
        #expect(try events() == ["bootstrap", ask])
        #expect(try files.destinationOfSymbolicLink(atPath: link.path).contains("/Shared/Mac Agent Helper.app/"))
        try script("install", ["--open", "--on", "test-mac"])
        #expect(try events() == ["bootstrap", ask, ask, "open"])
        #expect(!files.fileExists(atPath: home.appending(path: "incoming").path))
    }

    @Test func failedFirstStartLeavesNoJob() throws {
        try script("install", env: ["NO_REPLY": "1"], succeeds: false)
        #expect(Array(NSOrderedSet(array: try events())) as? [String] == ["bootstrap", ask, "bootout"])
        #expect(!files.fileExists(atPath: job.path))
        #expect(!files.fileExists(atPath: app.path))
        #expect(throws: (any Error).self) { try files.destinationOfSymbolicLink(atPath: link.path) }
    }

    @Test func failedUpdateRestoresService() throws {
        try mac.deploy(Mac.oldApp())
        let old = try Data(contentsOf: job)
        try mac.script("tools/install.sh", env: ["NO_REPLY_AT": "2"], succeeds: false)
        #expect(try Data(contentsOf: job) == old)
        #expect(files.fileExists(atPath: link.path))
        #expect(try events().filter { $0 != ask } == ["bootstrap", "bootout", "bootstrap", "bootout", "bootstrap"])
        #expect(try events().suffix(3) == ["bootout", "bootstrap", ask])      // the earlier helper has to answer too
    }

    @Test func refuseUnsafeRemoval() throws {
        try script("install")
        for env in [["STORES": #"[{"phase":"original"},{"phase":"away","rootID":"external"}]"#],
                    ["STORES": #"[{"phase":"original","rootID":"external"}]"#],
                    ["STORES": "null"], ["STORES": "invalid"], ["FRESHNESS": "last_known"]] {
            try script("uninstall", env: env, succeeds: false)
        }
        #expect(try !events().contains("vpn off"))
        try script("uninstall", ["--force"], env: ["STORES": #"[{"phase":"switched"}]"#])
        #expect(try events().suffix(2) == ["vpn off", "bootout"])
    }

    /// The command's own status and its hint about an unconfirmed request have to reach the owner.
    @Test(arguments: [5, 6]) func vpnFailureLeavesServiceRunning(_ code: Int32) throws {
        try script("install")
        let (status, output) = try mac.run("tools/uninstall.sh", env: ["VPN_EXIT": "\(code)"])
        #expect(status == code)
        #expect(output.contains("MacAgentHelper show request r_52") == (code == 6))
        #expect(try events().last == "vpn off")
        #expect(files.fileExists(atPath: link.path))
        #expect(files.fileExists(atPath: job.path))
    }

    @Test func preserveAlteredBundle() throws {
        try script("install")
        let guide = app.appending(path: "Contents/Resources/agent/rules-line.md")
        try Data([23]).write(to: guide)
        try script("install", succeeds: false)
        try script("uninstall", ["--force"], succeeds: false)
        #expect(try Data(contentsOf: guide) == Data([23]))
        #expect(try events() == ["bootstrap", ask, "open setup"])
    }

    @Test func preserveUnrelatedJob() throws {
        try files.createDirectory(at: job.deletingLastPathComponent(), withIntermediateDirectories: true)
        let unrelated = try PropertyListSerialization.data(fromPropertyList: [
            "Label": "com.agenthelper.helper", "ProgramArguments": ["/unrelated"]
        ], format: .xml, options: 0)
        try unrelated.write(to: job)
        try script("install", succeeds: false)
        try script("uninstall", ["--force"], succeeds: false)
        #expect(try Data(contentsOf: job) == unrelated)
    }

    @Test func preserveUnrelatedCommand() throws {
        try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([7]).write(to: link)
        try script("install", succeeds: false)
        try script("uninstall", ["--force"], succeeds: false)
        #expect(try Data(contentsOf: link) == Data([7]))
        #expect(!files.fileExists(atPath: job.path))
    }

    // MARK: Who may remove it, and what stays

    /// The helper says who asks. An agent, or a helper that does not answer, removes nothing, also with --force.
    @Test(arguments: [("3", 3), ("5", 5)] as [(String, Int32)]) func onlyAPersonRemovesIt(_ answer: String, _ code: Int32) throws {
        try script("install")
        let before = try events()
        for args in [[], ["--force"], ["--settings-too"]] {
            let (status, output) = try mac.run("tools/uninstall.sh", args, env: ["MAY_REMOVE": answer])
            #expect(status == code && output.contains("Nothing was removed"), "\(output)")
            #expect(output.contains("Only a person") == (code == 3))
        }
        #expect(try events() == before && mac.settled() == Mac.newName)
    }
    @Test func aProgramThatHangsRemovesNothing() throws {
        try script("install")
        let before = try events(), other = try Hanging(mac); defer { other.stop() }
        let (status, output) = try mac.run("tools/uninstall.sh", env: ["HANG": "1", "ASK_SECONDS": "2"])
        #expect(status == 5 && output.contains("did not answer within 2 seconds") && output.contains("Nothing was removed"), "\(output)")
        #expect(try events() == before && mac.settled() == Mac.newName && other.isAlone())
    }
    /// A version from before the question cannot say who asks, so nobody is taken for a person, whatever the environment says. A person is told how to go on.
    @Test(arguments: ["2", "5", "1"]) func withoutAClearYesNothingIsRemoved(_ answer: String) throws {
        try script("install")
        let before = try events()
        for env in [[:], ["CLAUDECODE": "1"], ["SOME_NEW_AGENT": "1"]] as [[String: String]] {
            let (status, output) = try mac.run("tools/uninstall.sh", ["--force"], env: env.merging(["MAY_REMOVE": answer]) { $1 })
            #expect(status == 5 && output.contains("Nothing was removed") && output.contains("By hand"), "\(output)")
            for way in ["launchctl bootout gui/\(getuid())/com.agenthelper.helper", app.path, job.path, link.path] { #expect(output.contains(way), "\(way): \(output)") }
        }
        #expect(try events() == before && mac.settled() == Mac.newName)
    }
    /// A damaged copy, or none at all, cannot say it either. The steps name only what is there.
    @Test(arguments: [true, false]) func aBrokenCopyIsRemovedByHand(_ damaged: Bool) throws {
        try script("install")
        if damaged { try Data("changed".utf8).write(to: app.appending(path: "Contents/Resources/added")) } else { try files.removeItem(at: app) }
        let before = try events(), (status, output) = try mac.run("tools/uninstall.sh", ["--force"])
        #expect(status == (damaged ? 5 : 1) && output.contains("Nothing was removed") && output.contains("By hand"), "\(output)")
        #expect(output.contains("Trash: \(app.path)") == damaged && output.contains(job.path) && output.contains(link.path), "\(output)")
        #expect(try events() == before && files.fileExists(atPath: job.path))
    }
    /// With only the download: the remover inside the installed app, started by the app, which is open and goes away meanwhile.
    @Test func theAppRemovesItself() throws {
        try script("install")
        try Data(#"{"macID":"studio","roots":[{"id":"ssd","path":"/Volumes/Example/AgentHelper"}],"proxy":{"enabled":false}}"#.utf8).write(to: data.appending(path: "config.json"))
        let inside = app.appending(path: "Contents/Resources/install/uninstall.sh")
        func remove() throws -> (Int32, String) {
            let p = Process(), out = Pipe(); p.executableURL = app.appending(path: "Contents/MacOS/AgentHelperApp"); p.arguments = ["remove", inside.path]
            p.environment = ["HOME": home.path, "TEST_ROOT": home.deletingLastPathComponent().path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]; p.standardOutput = out; p.standardError = out
            try p.run(); let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit(); return (p.terminationStatus, said)
        }
        let menu = try mac.openMenu(app); Thread.sleep(forTimeInterval: 0.5)       // a second one, which knows nothing of this
        let (refused, why) = try remove()
        #expect(refused == 1 && why.contains("Quit"), "\(why)"); #expect(try mac.settled() == Mac.newName)
        menu.terminate(); menu.waitUntilExit()
        let (code, said) = try remove()
        #expect(code == 0 && said.contains("Removed Mac Agent Helper.") && said.contains("chats stay") && said.contains("/Volumes/Example/AgentHelper") && said.contains(data.path), "\(said)")
        for file in [app, job, link, mac.named] { #expect(!files.fileExists(atPath: file.path)) }
        #expect(files.fileExists(atPath: data.appending(path: "config.json").path) && !mac.isRunning)
        #expect(try files.contentsOfDirectory(atPath: app.deletingLastPathComponent().path).isEmpty)
    }
    /// Settings go to the Trash only when a person says so, and never while they are what tells where chats were moved to.
    @Test func settingsGoToTheTrashOnlyWhenAsked() throws {
        let config = data.appending(path: "config.json"), bin = home.appending(path: ".Trash/settings/config.json"), text = Data(#"{"macID":"studio","proxy":{"enabled":false}}"#.utf8)
        let away = Data(#"{"macID":"studio","proxy":{"enabled":false},"storeRoots":{"codex":"ssd"}}"#.utf8)
        for (args, saved, env, gone) in [([], text, [:], false), (["--settings-too", "--force"], away, ["STORES": "[]"], false), (["--settings-too"], text, ["TRASH_FAILS": "1"], false), (["--settings-too"], text, [:], true)] as [([String], Data, [String: String], Bool)] {
            try script("install"); try saved.write(to: config)
            let (status, said) = try mac.run("tools/uninstall.sh", args, env: env)
            #expect(status == 0 && files.fileExists(atPath: bin.path) == gone && files.fileExists(atPath: config.path) != gone && said.contains("in the Trash.") == (gone || env["TRASH_FAILS"] != nil), "\(said)")
            #expect(!files.fileExists(atPath: app.path))
        }
    }
    /// Cut off while the settings were leaving. The next run of either script has them whole again before anything else, and a person who asked for the Trash gets that.
    @Test(arguments: ["install", "uninstall", "uninstall --settings-too"]) func settingsAreNeverLeftInTwoPlaces(_ next: String) throws {
        let config = data.appending(path: "config.json"), log = data.appending(path: "logs/helper.out.log"), note = data.appending(path: "logs/note"), bin = home.appending(path: ".Trash/settings/config.json")
        try script("install"); try Data(#"{"macID":"studio","proxy":{"enabled":false}}"#.utf8).write(to: config)
        for f in [log, note] { try Data("x".utf8).write(to: f) }
        let cut = try mac.run("tools/uninstall.sh", ["--settings-too"], env: ["SETTINGS_CUT": "1"]); #expect(cut.status == 9, "\(cut.output)")
        #expect(!files.fileExists(atPath: app.path) && !files.fileExists(atPath: config.path))
        let words = next.split(separator: " ").map(String.init), (status, said) = try mac.run("tools/\(words[0]).sh", Array(words.dropFirst())), trashed = words.count == 2
        #expect(status == 0 && files.fileExists(atPath: config.path) != trashed && files.fileExists(atPath: bin.path) == trashed && said.contains("in the Trash") == trashed, "\(said)")
        #expect(files.fileExists(atPath: log.path) && files.fileExists(atPath: note.path))
        #expect(try files.contentsOfDirectory(atPath: data.path).allSatisfy { !$0.contains("settings") })
        if next == "install" { #expect(try mac.settled() == Mac.newName) }
    }
}
