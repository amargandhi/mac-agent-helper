import Foundation
import Testing

/// What an install or a removal must never lose, claim or carry on past.
struct ProtectTests {
    private let files = FileManager.default
    private let foreign = Data("not ours\n".utf8)

    private func quoted(_ url: URL) -> String { "'" + url.path + "'" }
    private func names(_ folder: URL) -> [String] { ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    private func isThere(_ url: URL) -> Bool { (try? files.attributesOfItem(atPath: url.path)) != nil }
    private func write(_ data: Data, _ url: URL) throws {
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }
    private func sql(_ mac: Mac, _ rows: [String: String]) throws {
        let all = rows.map { "INSERT OR REPLACE INTO kv VALUES('\($0)','\($1)');" }.joined()
        try shell("/usr/bin/sqlite3 \(quoted(mac.data.appending(path: "helper.sqlite"))) \"PRAGMA journal_mode=wal;CREATE TABLE IF NOT EXISTS kv(k TEXT PRIMARY KEY,v TEXT);\(all.replacingOccurrences(of: "\"", with: "\\\""))\"")
    }
    private func shell(_ text: String) throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", text]; p.standardOutput = Pipe()
        try p.run(); p.waitUntilExit(); try #require(p.terminationStatus == 0, "\(text)")
    }
    private func removed(_ mac: Mac) -> Bool { !isThere(mac.app()) && !isThere(mac.job) && !isThere(mac.link) && !isThere(mac.named) && !mac.isRunning }
    private func intact(_ mac: Mac) -> Bool { isThere(mac.app()) && isThere(mac.job) && isThere(mac.link) && isThere(mac.named) }

    // MARK: Arrivals

    /// Finding 4. Another command, app folder or job turns up just before each step in turn. Whatever the run then does, it survives whole.
    @Test(arguments: 1...UpgradeTests.lastStep) func arrivalsSurvive(before step: Int) throws {
        for name in ["link", "nameLink"] {
            let first = try Mac()
            defer { first.clear() }
            _ = try first.run("packaging/deploy.sh", [Mac.newApp.path, "no"], env: ["BEFORE": "\(step)", "ARRIVAL":
                "[[ -e \"$\(name)\" || -L \"$\(name)\" ]] || { command mkdir -p \"${link:h}\"; print 'not ours' > \"$\(name)\"; print x > \"$HOME/placed\"; }"])
            if isThere(first.home.appending(path: "placed")) { #expect(try Data(contentsOf: name == "link" ? first.link : first.named) == foreign) }
        }

        let rename = try Mac(), keep = rename.app().appending(path: "keep")
        defer { rename.clear() }
        try rename.deploy(Mac.oldApp())
        _ = try rename.run("packaging/deploy.sh", [Mac.newApp.path, "no"], env: ["BEFORE": "\(step)", "ARRIVAL":
            "n=\"$appFolder/$names[1]\"; [[ -e $n ]] || { command mkdir \"$n\"; print 'not ours' > \"$n/keep\"; print x > \"$HOME/placed\"; }"])
        if isThere(rename.home.appending(path: "placed")) {
            #expect(try Data(contentsOf: keep) == foreign)
            #expect(names(rename.app()) == ["keep"])
            #expect(isThere(rename.app(Mac.oldName)) && rename.isRunning, "the earlier app has to be back at work")
        }

        if step == 1 { #expect(isThere(rename.home.appending(path: "arrived"))) }
        if step == UpgradeTests.lastStep { #expect(!isThere(rename.home.appending(path: "arrived")), "Raise lastStep. The upgrade has more steps now.") }

        let job = try Mac()
        defer { job.clear() }
        try job.deploy(Mac.oldApp())
        _ = try job.run("packaging/deploy.sh", [Mac.newApp.path, "no"], env: ["BEFORE": "\(step)", "ARRIVAL":
            "command rm -f \"$plist\"; print 'not ours' > \"$plist\"; print x > \"$HOME/placed\""])
        if isThere(job.home.appending(path: "placed")) {
            let folder = job.job.deletingLastPathComponent()
            let kept = [job.job] + names(folder).filter { $0.hasPrefix(".agenthelper") }.map { folder.appending(path: $0 + "/old") }
            #expect(kept.contains { (try? Data(contentsOf: $0)) == foreign }, "\(names(folder))")
        }
    }

    /// Finding 4. The shell drops line ends, so a link to our command plus one looked right and led nowhere.
    @Test func refuseLinkEndingInALineEnd() throws {
        for name in [\Mac.link, \Mac.named] {
            let mac = try Mac(), target = mac.app().path + "/Contents/MacOS/agentbar\n", link = mac[keyPath: name]
            try mac.deploy(Mac.newApp)
            try files.removeItem(at: link)
            try files.createSymbolicLink(atPath: link.path, withDestinationPath: target)
            try mac.deploy(Mac.newApp, succeeds: false)
            try mac.script("tools/uninstall.sh", ["--force"], succeeds: false)
            #expect(try files.destinationOfSymbolicLink(atPath: link.path) == target)
        }
    }

    /// Finding 5. Folders are ours because we made them, not because of their names.
    @Test func foldersWithOurNamesSurvive() throws {
        let mac = try Mac()
        try mac.deploy(Mac.oldApp())
        try files.copyItem(at: Mac.oldApp("202601010000"), to: mac.previous)
        let theirs = [mac.data.appending(path: ".saved-copy.personal"), mac.apps.appending(path: ".agenthelper-new.personal"),
                      mac.apps.appending(path: ".agenthelper-done.personal"), mac.data.appending(path: ".saved-copy.abcdefgh")]
        for folder in theirs { try write(foreign, folder.appending(path: "keep")) }
        try write(foreign, theirs[3].appending(path: "older.app/keep"))
        try #require(try !mac.deploy(Mac.newApp, env: ["STOP_AT": "retire"]))
        for _ in 1...2 { try mac.deploy(mac.home, succeeds: false) }      // recovery, then nothing to install
        #expect(try mac.info(mac.previous, "CFBundleVersion") == "202601010000")
        #expect(isThere(mac.app(Mac.oldName)) && mac.isRunning)
        try mac.script("tools/uninstall.sh")
        try mac.script("tools/uninstall.sh")
        for folder in theirs { #expect(try Data(contentsOf: folder.appending(path: "keep")) == foreign) }
        #expect(try Data(contentsOf: theirs[3].appending(path: "older.app/keep")) == foreign)
    }

    /// An update cut off by the installer in use before folders were written down. This one still has to put it right.
    @Test(arguments: ["retire", "reply", "bootstrap"]) func leftoversOfTheEarlierInstaller(at step: String) throws {
        let mac = try Mac()
        try mac.deployFromBefore()
        try files.copyItem(at: Mac.oldApp("202601010000"), to: mac.previous)
        try #require(try !mac.deploy(Mac.newApp, env: ["STOP_AT": step]))
        let work = mac.apps.appending(path: try #require(names(mac.apps).first { $0.hasPrefix(".agenthelper-new") }))
        for new in ["next.id", "stopping", "saved", "was-installed", "new.plist", "new.link", "new.name"] { try files.removeItem(at: work.appending(path: new)) }
        try files.removeItem(at: mac.data.appending(path: ".install.folders")); try? files.removeItem(at: mac.named)      // it knew one name of the command
        try mac.deploy(mac.home, succeeds: false)
        #expect(try mac.settled() == Mac.oldName)
        #expect(try mac.info(mac.previous, "CFBundleVersion") == "202601010000")
        try mac.deploy(Mac.newApp)
        #expect(try mac.settled() == Mac.newName)
        #expect(try mac.info(mac.previous, "CFBundleVersion") == "202602010000")
    }

    /// The earlier installer kept no record, so its leftovers are known by what they are, not only by their names.
    @Test func adoptingLeftoversTakesNothingElse() throws {
        let mac = try Mac()
        try mac.deployFromBefore()
        try files.copyItem(at: Mac.oldApp("202601010000"), to: mac.previous)
        let theirs = [mac.data.appending(path: ".saved-copy.personal/previous.app/keep"), mac.apps.appending(path: ".agenthelper-new.personal/next.app/keep"),
                      mac.apps.appending(path: ".agenthelper-done.personal/next.app/keep")]
        for file in theirs { try write(foreign, file) }
        let app = mac.data.appending(path: ".saved-copy.mybackup/previous.app")      // a whole copy of the app, made before the update
        try files.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: Mac.oldApp(), to: app)
        Thread.sleep(forTimeInterval: 1.1)
        try #require(try !mac.deploy(Mac.newApp, env: ["STOP_AT": "retire"]))
        let work = mac.apps.appending(path: try #require(names(mac.apps).first { $0.hasPrefix(".agenthelper-new") && $0 != ".agenthelper-new.personal" }))
        for new in ["next.id", "stopping", "saved", "was-installed", "new.plist", "new.link", "new.name"] { try files.removeItem(at: work.appending(path: new)) }
        try files.removeItem(at: mac.data.appending(path: ".install.folders")); try? files.removeItem(at: mac.named)      // it knew one name of the command
        for _ in 1...2 { try mac.deploy(mac.home, succeeds: false) }
        #expect(try mac.info(mac.previous, "CFBundleVersion") == "202601010000")
        #expect(try mac.info(mac.app(Mac.oldName), "CFBundleVersion") == "202602010000")
        try mac.deploy(Mac.newApp)
        for file in theirs { #expect((try? Data(contentsOf: file)) == foreign, "\(file.path)") }
        #expect(isThere(app.appending(path: "Contents/Info.plist")))
    }

    /// Whatever a folder is called and holds, even whole copies of the app, only what an install wrote down is ever cleared.
    @Test func strangersAreNeverCleared() throws {
        let mac = try Mac()
        try mac.deploy(Mac.oldApp())
        try files.copyItem(at: Mac.oldApp("202601010000"), to: mac.previous)
        let nested = [mac.apps.appending(path: ".agenthelper-new.personal/next.app"), mac.apps.appending(path: ".agenthelper-new.abcdefgh/next.app"),
                      mac.apps.appending(path: ".agenthelper-out.abcdefgh/removed.app"), mac.data.appending(path: ".saved-copy.abcdefgh/older.app")]
        for app in nested {
            try files.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: Mac.oldApp(), to: app)
        }
        let empty = [mac.apps.appending(path: ".agenthelper-done.abcdefgh"), mac.data.appending(path: ".saved-copy.empty123"), mac.job.deletingLastPathComponent().appending(path: ".agenthelper.abcdefgh")]
        for folder in empty { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        let file = mac.data.appending(path: ".install.folders.new")
        try write(foreign, file)
        func untouched(_ when: String) throws {
            for app in nested { #expect(isThere(app.appending(path: "Contents/Info.plist")), "\(when) \(app.path)") }
            for folder in empty { #expect(isThere(folder), "\(when) \(folder.path)") }
            #expect((try? Data(contentsOf: file)) == foreign, "\(when)")
        }
        try mac.deploy(mac.home, succeeds: false); try untouched("bad source")
        try #require(try !mac.deploy(Mac.newApp, env: ["STOP_AT": "retire"]))
        for _ in 1...2 { try mac.deploy(mac.home, succeeds: false); try untouched("recovery") }
        #expect(try mac.info(mac.app(Mac.oldName), "CFBundleVersion") == "202602010000")
        try mac.deploy(Mac.newApp); try untouched("update")
        try mac.script("tools/uninstall.sh"); try untouched("removal")
        try mac.script("tools/uninstall.sh"); try untouched("second removal")
    }

    /// It says it is a switch that was cut off, but it is not one of ours, or two saved copies could belong to it. Somebody has to look.
    @Test func whatCannotBeConfirmedStopsAndIsNamed() throws {
        let mac = try Mac()
        try mac.deploy(Mac.oldApp())
        let work = mac.apps.appending(path: ".agenthelper-new.personal")
        try write(foreign, work.appending(path: "next.app/keep"))
        try write(Data("Mac Agent Helper.app\n".utf8), work.appending(path: "switching"))
        for script in [("packaging/deploy.sh", [Mac.newApp.path, "no"]), ("tools/uninstall.sh", ["--force"])] {
            let (status, output) = try mac.run(script.0, script.1)
            #expect(status != 0 && output.contains(work.path), "\(output)")
            #expect(try Data(contentsOf: work.appending(path: "next.app/keep")) == foreign && mac.isRunning)
        }
        try files.removeItem(at: work)

        let record = mac.data.appending(path: ".install.folders")
        for text in ["mine", "12:34 relative", "/just/a/path"] {
            try write(Data((text + "\n").utf8), record)
            let (status, output) = try mac.run("packaging/deploy.sh", [Mac.newApp.path, "no"])
            #expect(status != 0 && output.contains(record.path) && isThere(mac.app(Mac.oldName)), "\(output)")
            #expect(try String(contentsOf: record, encoding: .utf8) == text + "\n")
        }
        try files.removeItem(at: record)
        try mac.deploy(Mac.newApp)
        #expect(try mac.settled() == Mac.newName)
    }

    @Test func twoPossibleSavedCopiesAreNotGuessed() throws {
        let mac = try Mac()
        try mac.deployFromBefore()
        try files.copyItem(at: Mac.oldApp("202601010000"), to: mac.previous)
        // The second one arrives while the update is under way.
        let other = mac.data.appending(path: ".saved-copy.mybackup"), copy = "command mkdir -p \(quoted(other)); command cp -R \(quoted(Mac.oldApp())) \(quoted(other.appending(path: "previous.app")))"
        try #require(try !mac.deploy(Mac.newApp, env: ["STOP_AT": "retire", "BEFORE": "saved", "ARRIVAL": copy]))
        let work = mac.apps.appending(path: try #require(names(mac.apps).first { $0.hasPrefix(".agenthelper-new") }))
        for new in ["next.id", "stopping", "saved", "was-installed", "new.plist", "new.link", "new.name"] { try files.removeItem(at: work.appending(path: new)) }
        try files.removeItem(at: mac.data.appending(path: ".install.folders")); try? files.removeItem(at: mac.named)      // it knew one name of the command
        for _ in 1...2 {
            let (status, output) = try mac.run("packaging/deploy.sh", [mac.home.path, "no"])
            #expect(status != 0 && output.contains(other.path), "\(output)")
        }
        #expect(isThere(other.appending(path: "previous.app/Contents/Info.plist")) && isThere(work))
        try files.moveItem(at: other, to: mac.home.appending(path: "aside"))
        try mac.deploy(mac.home, succeeds: false)
        #expect(try mac.info(mac.app(Mac.oldName), "CFBundleVersion") == "202602010000")
        #expect(try mac.info(mac.previous, "CFBundleVersion") == "202601010000")
    }

    /// Finding 7. A job somebody changed is theirs. The order of its lines means nothing.
    @Test func changedJobIsLeftAlone() throws {
        let mac = try Mac()
        try mac.deploy(Mac.newApp)
        let ours = try Data(contentsOf: mac.job), before = try mac.events()
        let plist = try #require(try PropertyListSerialization.propertyList(from: ours, format: nil) as? [String: Any])
        let program = try #require(plist["ProgramArguments"] as? [String])
        for (key, value) in [("Program", "/usr/bin/true"), ("ProgramArguments", program + ["--extra"]), ("WorkingDirectory", "/"), ("KeepAlive", 1)] as [(String, Any)] {
            var changed = plist; changed[key] = value
            let data = try PropertyListSerialization.data(fromPropertyList: changed, format: .xml, options: 0)
            try data.write(to: mac.job)
            try mac.deploy(Mac.newApp, succeeds: false)
            try mac.script("tools/uninstall.sh", ["--force"], succeeds: false)
            #expect(try Data(contentsOf: mac.job) == data, "\(key)")
        }
        #expect(try mac.events() == before)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: mac.job)
        try mac.deploy(Mac.newApp)
        try mac.settled()
    }

    // MARK: Helpers and answers

    /// Finding 13. A helper somebody started by hand holds the lock, whether or not it answers.
    @Test func helperStartedByHandIsLeftAlone() throws {
        let mac = try Mac(), lock = mac.data.appending(path: "helper.lock")
        try write(Data(), lock)
        func holding(_ body: () throws -> Void) throws {
            let other = Process(); other.executableURL = URL(fileURLWithPath: "/usr/bin/lockf"); other.arguments = ["-k", lock.path, "/bin/sleep", "60"]
            try other.run(); defer { other.terminate(); other.waitUntilExit(); try? shell("pkill -P \(other.processIdentifier) || true") }
            Thread.sleep(forTimeInterval: 0.5); try body()
        }
        try holding {
            let (status, output) = try mac.run("packaging/deploy.sh", [Mac.newApp.path, "no"])
            #expect(status == 4 && output.contains("started by hand"), "\(output)")
            #expect(names(mac.apps).isEmpty && !isThere(mac.job))
        }
        try mac.deploy(Mac.newApp)
        try files.removeItem(at: mac.home.appending(path: "running"))
        let before = try mac.events()
        try holding { try mac.script("tools/uninstall.sh", ["--force"], succeeds: false) }
        #expect(try intact(mac) && (mac.events()) == before)
    }

    /// A loaded job that cannot start because somebody else's helper holds the lock. Nothing is closed or moved.
    @Test func jobBlockedByAnotherHelper() throws {
        let mac = try Mac(), lock = mac.data.appending(path: "helper.lock")
        try mac.deploy(Mac.oldApp())
        try write(Data(), lock)
        try write(Data("none\n".utf8), mac.home.appending(path: "running"))
        let before = try mac.events()
        let other = Process(); other.executableURL = URL(fileURLWithPath: "/usr/bin/lockf"); other.arguments = ["-k", lock.path, "/bin/sleep", "60"]
        try other.run(); defer { other.terminate(); other.waitUntilExit(); try? shell("pkill -P \(other.processIdentifier) || true") }
        Thread.sleep(forTimeInterval: 0.5)
        let (status, output) = try mac.run("packaging/deploy.sh", [Mac.newApp.path, "no"])
        #expect(status == 4 && output.contains("started by hand"), "\(output)")
        #expect(try mac.events() == before && isThere(mac.app(Mac.oldName)))
    }

    /// An answer only counts from the job's own process, running from the installed copy, before and after the question.
    @Test(arguments: [["OTHER_ANSWERS": "1"], ["RESTARTS": "1"], ["JOB_RUNS": "/Applications/Other.app/Contents/MacOS/agent-helperd"], ["JOB_RUNS": "none"]])
    func anAnswerFromAnotherProcessDoesNotCount(_ env: [String: String]) throws {
        let mac = try Mac()
        try mac.deploy(Mac.oldApp())
        try mac.deploy(Mac.newApp, env: env, succeeds: false)
        #expect(isThere(mac.app(Mac.oldName)) && !isThere(mac.app()))
        #expect(isThere(mac.data.appending(path: ".restart-needed")))       // the earlier one is still owed a start
        try write(Data((mac.app(Mac.oldName).path + "/Contents/MacOS/agent-helperd\n").utf8), mac.home.appending(path: "running"))
        try mac.deploy(Mac.newApp)
        #expect(try mac.settled() == Mac.newName)
    }

    /// Finding 14. With A installed, P saved and an update cut off anywhere, asking to go back never lands on P.
    /// It only undoes the update, whether or not the saved version had moved yet. The second time it goes back to P.
    @Test(arguments: 1...UpgradeTests.lastStep) func goingBackNeverSkipsAVersion(at step: Int) throws {
        let mac = try Mac(), a = "202602010000", p = "202601010000"
        defer { mac.clear() }
        try mac.deploy(Mac.oldApp(a))
        try files.copyItem(at: Mac.oldApp(p), to: mac.previous)
        if try mac.deploy(Mac.newApp, env: ["STOP_AT": "\(step)"]) { return }
        let unfinished = try names(mac.apps).contains { name in
            guard name.hasPrefix(".agenthelper-new") else { return false }
            return isThere(mac.apps.appending(path: name + "/switching"))
        }
        let complete = try isThere(mac.app()) && !unfinished
        if unfinished {
            let (status, output) = try mac.run("packaging/deploy.sh", [mac.previous.path, "no"])
            #expect(status == 5 && output.contains("was undone"), "\(output)")
            #expect(try mac.settled() == Mac.oldName)
            #expect(try mac.info(mac.app(Mac.oldName), "CFBundleVersion") == a)
            #expect(try mac.info(mac.previous, "CFBundleVersion") == p)
        }
        try mac.deploy(mac.previous)
        #expect(try mac.info(mac.app(Mac.oldName), "CFBundleVersion") == (complete ? a : p))
    }

    /// The same when the undoing is cut off as well, before each of its steps.
    @Test(arguments: 1...34) func goingBackAfterACutOffRecovery(at step: Int) throws {
        let mac = try Mac(), a = "202602010000", p = "202601010000"
        defer { mac.clear() }
        try mac.deploy(Mac.oldApp(a))
        try files.copyItem(at: Mac.oldApp(p), to: mac.previous)
        try #require(try !mac.deploy(Mac.newApp, env: ["STOP_AT": "retire"]))
        let (status, output) = try mac.run("packaging/deploy.sh", [mac.previous.path, "no"], env: ["STOP_AT": "\(step)"])
        // Cut off after it said so, only its own clearing up is left, which any next run does.
        if status == nil { try mac.deploy(output.contains("was undone") ? mac.home : mac.previous, succeeds: false) }
        #expect(try mac.settled() == Mac.oldName)
        #expect(try mac.info(mac.app(Mac.oldName), "CFBundleVersion") == a)
        #expect(try mac.info(mac.previous, "CFBundleVersion") == p)
    }

    /// Going back means going to the version that was saved when it was asked for, whatever takes its place meanwhile.
    @Test(arguments: 2...UpgradeTests.lastStep) func goingBackTakesTheVersionThatWasThere(_ step: Int) throws {
        let mac = try Mac(), a = "202602010000", p = Mac.oldApp("202601010000"), new = try mac.info(Mac.newApp, "CFBundleVersion"); defer { mac.clear() }
        try mac.deploy(Mac.oldApp(a)); try mac.deploy(Mac.newApp)
        let swap = "if [[ -d \(quoted(mac.previous)) ]]; then command rm -rf \(quoted(mac.previous)); command cp -R \(quoted(p)) \(quoted(mac.previous)); fi"
        _ = try mac.run("packaging/deploy.sh", [mac.previous.path, "no"], env: ["BEFORE": "\(step)", "ARRIVAL": swap])
        for _ in 1...2 { try mac.deploy(mac.home, succeeds: false) }
        let app = isThere(mac.app()) ? mac.app() : mac.app(Mac.oldName)
        #expect([new, a].contains(try mac.info(app, "CFBundleVersion")), "went to the version that arrived")
        try mac.settled()
    }

    /// Something of the owner's takes the place of the saved version, with or without one there before.
    @Test(arguments: [false, true], 1...UpgradeTests.lastStep) func whatArrivesAsTheSavedVersionIsKept(_ saved: Bool, _ step: Int) throws {
        let mac = try Mac(); defer { mac.clear() }
        try mac.deploy(Mac.oldApp())
        if saved { try files.copyItem(at: Mac.oldApp("202601010000"), to: mac.previous) }
        let keep = mac.previous.appending(path: "keep")
        _ = try mac.run("packaging/deploy.sh", [Mac.newApp.path, "no"], env: ["BEFORE": "\(step)", "ARRIVAL": "if [[ ! -e \(quoted(mac.previous)) ]]; then command mkdir -p \(quoted(mac.previous)); print 'not ours' > \(quoted(keep)); print >> $HOME/came; fi"])
        for round in 0...2 {
            if isThere(mac.home.appending(path: "came")) { #expect((try? Data(contentsOf: keep)) == foreign, "\(step), recovery \(round)") }
            _ = try mac.run("packaging/deploy.sh", [mac.home.path, "no"])
        }
        guard isThere(mac.home.appending(path: "came")) else { return }
        try files.moveItem(at: mac.previous, to: mac.home.appending(path: "aside"))
        try mac.deploy(mac.home, succeeds: false)
        try mac.settled()
        if saved { #expect(isThere(mac.previous.appending(path: "Contents/Info.plist"))) }
    }

    /// Somebody edits a file inside the installed app while it is being replaced or taken away.
    @Test(arguments: ["update", "again", "removal"], 1...UpgradeTests.lastStep) func anEditInsideTheOldAppIsKept(_ what: String, _ step: Int) throws {
        for cut in [false, true] {
            let mac = try Mac(), old = mac.app(Mac.oldName), rules = "Contents/Resources/agent/rules-line.md"; defer { mac.clear() }
            try mac.deploy(Mac.oldApp())
            if what == "again" { try files.copyItem(at: Mac.oldApp("202601010000"), to: mac.previous) }
            let edit = "if [[ -e \(quoted(old)) ]]; then print 'not ours' > \(quoted(old.appending(path: rules))); print >> $HOME/came; fi", env = ["BEFORE": "\(step)", "ARRIVAL": edit].merging(cut ? ["STOP_AT": "\(step + 1)"] : [:]) { $1 }
            _ = what == "removal" ? try mac.run("tools/uninstall.sh", env: env) : try mac.run("packaging/deploy.sh", [Mac.newApp.path, "no"], env: env)
            guard isThere(mac.home.appending(path: "came")) else { continue }
            for round in 0...2 {
                let kept = (files.enumerator(atPath: mac.home.path)?.compactMap { $0 as? String } ?? []).contains { $0.hasSuffix(rules) && (try? Data(contentsOf: mac.home.appending(path: $0))) == foreign }
                #expect(kept, "\(what) \(step) \(cut), \(round)")
                _ = what == "removal" ? try mac.run("tools/uninstall.sh") : try mac.run("packaging/deploy.sh", [Mac.newApp.path, "no"])
            }
        }
    }

    /// Somebody edits a file inside the new app while its helper is being tried. It does not start, so the earlier app goes back, and the edit is kept.
    @Test(arguments: ["bootstrap", "reply"]) func anEditInsideTheNewAppIsKept(_ step: String) throws {
        let mac = try Mac(), rules = "Contents/Resources/agent/rules-line.md", new = mac.app().appending(path: rules); defer { mac.clear() }
        try mac.deploy(Mac.oldApp())
        let (status, output) = try mac.run("packaging/deploy.sh", [Mac.newApp.path, "no"], env: ["NO_REPLY": "/\(Mac.newName).app", "BEFORE": step, "ARRIVAL": "if [[ -e \(quoted(new)) ]]; then print 'not ours' > \(quoted(new)); fi"])
        #expect(status != 0 && output.contains("The new app was changed, so it was kept"), "\(output)"); #expect(isThere(mac.app(Mac.oldName)) && mac.isRunning)
        for round in 0...1 {
            let kept = (files.enumerator(atPath: mac.apps.path)?.compactMap { $0 as? String } ?? []).contains { $0.hasSuffix(rules) && (try? Data(contentsOf: mac.apps.appending(path: $0))) == foreign }
            #expect(kept, "\(round)"); try mac.deploy(Mac.newApp)
        }
    }

    /// Finding 15. diff says 0 for the same, 1 for different and 2 when it could not tell.
    @Test func aFailedComparisonKeepsTheSavedVersion() throws {
        let mac = try Mac()
        try mac.deploy(Mac.oldApp())
        try mac.deploy(Mac.newApp)
        // With the helper stopped, because a version that is installed and answering is left as it is.
        let stop = { try self.files.removeItem(at: mac.home.appending(path: "running")) }
        try stop()
        let before = try mac.events()
        try mac.deploy(Mac.newApp, env: ["DIFF_SAYS": "2"], succeeds: false)
        #expect(try mac.events() == before)
        #expect(try mac.info(mac.previous, "CFBundleName") == Mac.oldName)
        try mac.deploy(Mac.newApp, env: ["DIFF_SAYS": "0"])
        #expect(try mac.info(mac.previous, "CFBundleName") == Mac.oldName)
        try stop()
        try mac.deploy(Mac.newApp, env: ["DIFF_SAYS": "1"])
        #expect(try mac.info(mac.previous, "CFBundleName") == Mac.newName)
    }

    /// Finding 17. launchctl failing once, at each question in turn, is not the same as the helper being stopped.
    @Test(arguments: 1...16) func aFailedJobQuestionIsNotNo(at question: Int) throws {
        let asked = { (mac: Mac) in try? self.files.removeItem(at: mac.home.appending(path: "asked")) }
        let mac = try Mac()
        defer { mac.clear() }
        try mac.deploy(Mac.newApp)
        asked(mac)
        let (status, output) = try mac.run("tools/uninstall.sh", env: ["PRINT_FAILS_AT": "\(question)"])
        if status == 0 { #expect(removed(mac)) } else { #expect(intact(mac) && !output.contains("Removed"), "\(output)") }

        let update = try Mac()
        defer { update.clear() }
        try update.deploy(Mac.oldApp())
        asked(update)
        _ = try update.run("packaging/deploy.sh", [Mac.newApp.path, "no"], env: ["PRINT_FAILS_AT": "\(question)"])
        try update.deploy(Mac.newApp)
        #expect(try update.settled() == Mac.newName)
    }

    @Test func jobWithoutItsFiles() throws {
        let mac = try Mac()
        try files.createDirectory(at: mac.data, withIntermediateDirectories: true)
        try write(Data(), mac.home.appending(path: "running"))
        try write(Data(), mac.home.appending(path: "events"))
        try mac.script("tools/uninstall.sh", succeeds: false)
        try mac.deploy(Mac.newApp, succeeds: false)
        #expect(try mac.isRunning && (mac.events()).isEmpty)
    }

    // MARK: Putting back

    /// Finding 19. A menu that will not quit has touched nothing but the menu.
    @Test func stubbornMenuLeavesTheHelperRunning() throws {
        let mac = try Mac()
        try mac.deploy(Mac.oldApp())
        let menu = try mac.openMenu(mac.app(Mac.oldName), "stubborn")
        defer { kill(menu.processIdentifier, SIGKILL) }
        Thread.sleep(forTimeInterval: 0.5)
        try mac.deploy(Mac.newApp, succeeds: false)
        #expect(try mac.settled() == Mac.oldName)
        #expect(try !mac.events().contains("bootout"))
    }

    /// Finding 19. A restart that failed is still owed, and it comes before anything about the next copy.
    @Test(arguments: [["NO_START": "1"], ["NO_REPLY": "1"]]) func failedRestartIsStillOwed(_ env: [String: String]) throws {
        let mac = try Mac()
        try mac.deploy(Mac.oldApp())
        try mac.deploy(Mac.newApp, env: env, succeeds: false)
        try? files.removeItem(at: mac.home.appending(path: "running"))
        try mac.deploy(mac.home, succeeds: false)
        #expect(try mac.settled() == Mac.oldName)

        // An earlier version that will never answer again does not stand in the way of one that does.
        try mac.deploy(Mac.newApp, env: env, succeeds: false)
        try mac.deploy(Mac.newApp, env: ["NO_REPLY": "/" + Mac.oldName + ".app"])
        #expect(try mac.settled() == Mac.newName)
        #expect(names(mac.data).filter { $0.hasPrefix(".restart") }.isEmpty)
    }

    /// Finding 20. The menu of the copy being taken away closes. One from anywhere else is left alone.
    @Test func recoveryClosesTheMenuItReplaces() throws {
        let mac = try Mac()
        try mac.deploy(Mac.oldApp())
        try #require(try !mac.deploy(Mac.newApp, env: ["STOP_AT": "reply"]))
        let mine = try mac.openMenu(mac.app()), other = try mac.openMenu(Mac.newApp)
        defer { for menu in [mine, other] where menu.isRunning { menu.terminate() } }
        Thread.sleep(forTimeInterval: 0.5)
        try mac.deploy(mac.home, succeeds: false)
        #expect(!mine.isRunning && other.isRunning)
        #expect(try mac.settled() == Mac.oldName)
    }

    @Test func menuHasToBeKnownClosedBeforeRemoval() throws {
        let mac = try Mac()
        try mac.deploy(Mac.newApp)
        let before = try mac.events()
        try mac.script("tools/uninstall.sh", ["--force"], env: ["PGREP_SAYS": "3"], succeeds: false)
        #expect(try mac.events() == before)
        let older = try Mac()       // an update, because the same version again is left as it is
        try older.deploy(Mac.oldApp())
        let was = try older.events(), (_, said) = try older.run("packaging/deploy.sh", [Mac.newApp.path, "no"], env: ["PGREP_SAYS": "3"])
        #expect(try older.events() == was && isThere(older.app(Mac.oldName)) && said.contains("menu"), "\(said)")
        let menu = try mac.openMenu(mac.app())
        Thread.sleep(forTimeInterval: 0.5)
        let (status, output) = try mac.run("tools/uninstall.sh")
        #expect(status == 1 && output.contains("Quit"), "\(output)")
        #expect(try intact(mac) && (!mac.events().contains("vpn off")))
        menu.terminate(); menu.waitUntilExit()
        try mac.script("tools/uninstall.sh")
        #expect(removed(mac))
    }

    @Test func anUnopenedMenuIsAFailureWhenAskedFor() throws {
        let mac = try Mac()
        let (status, output) = try mac.run("packaging/deploy.sh", [Mac.newApp.path, "yes"], env: ["NO_OPEN": "1"])
        #expect(status == 5 && output.contains("The menu didn't open"), "\(output)")
        #expect(try mac.settled() == Mac.newName)
    }

    // MARK: Removal

    /// Finding 3. A helper that never read the saved settings would write its own over them when the VPN is switched off.
    @Test func settingsTheHelperNeverReadAreKept() throws {
        let mac = try Mac(), config = mac.data.appending(path: "config.json")
        try mac.deploy(Mac.newApp)
        let saved = Data(#"{"macID":"studio","macTitle":"Studio","peers":[{"id":"mini"}],"storeRoots":{}}"#.utf8)
        try saved.write(to: config)
        try mac.script("tools/uninstall.sh", env: ["SETTINGS": #"{"macID":"studio","macTitle":"Studio","peers":[],"storeRoots":{}}"#], succeeds: false)
        #expect(try intact(mac) && (!mac.events().contains("vpn off")))
        try Data("{".utf8).write(to: config)
        try mac.script("tools/uninstall.sh", ["--force"], env: ["SETTINGS": "{}"], succeeds: false)
        #expect(try Data(contentsOf: config) == Data("{".utf8))
        try saved.write(to: config)
        try mac.script("tools/uninstall.sh")
        #expect(try removed(mac) && (Data(contentsOf: config)) == saved)
    }

    /// Every setting counts, not only the ones that name Macs and drives: saving would put the helper's own back over it.
    @Test(arguments: [("false", "true"), ("New", "Old"), ("new.local", "old.local"), ("socks5", "http")])
    func anySettingThatDiffersIsKept(_ saved: String, _ loaded: String) throws {
        let mac = try Mac(), config = mac.data.appending(path: "config.json")
        let text = #"{"macID":"studio","macTitle":"Studio","syncEnabled":false,"driveLabels":{"a":{"label":"New"}},"peers":[{"id":"mini","hosts":["new.local"]}],"proxy":{"enabled":true,"kind":"socks5"}}"#
        try mac.deploy(Mac.newApp)
        try Data(text.utf8).write(to: config)
        try mac.script("tools/uninstall.sh", env: ["SETTINGS": text.replacingOccurrences(of: saved, with: loaded)], succeeds: false)
        #expect(try intact(mac) && !mac.events().contains("vpn off") && Data(contentsOf: config) == Data(text.utf8))
    }

    /// With the VPN off, on disk and in the helper's answer, nothing is asked that could make it save.
    @Test func aVPNThatIsOffIsNotSwitchedOff() throws {
        let mac = try Mac(), config = mac.data.appending(path: "config.json"), saved = Data(#"{"macID":"studio","syncEnabled":false,"proxy":{"enabled":false}}"#.utf8)
        try mac.deploy(Mac.newApp)
        try saved.write(to: config)
        try mac.script("tools/uninstall.sh", env: ["PROXY": "failed", "VPN_EXIT": "5"], succeeds: false)
        #expect(try intact(mac) && mac.events().contains("vpn off"))
        try write(Data(), mac.home.appending(path: "events"))
        try mac.script("tools/uninstall.sh", env: ["PROXY": "off", "VPN_EXIT": "3", "SETTINGS": #"{"macID":"studio","syncEnabled":true,"proxy":{"enabled":false}}"#])
        #expect(try removed(mac) && !mac.events().contains("vpn off") && Data(contentsOf: config) == saved)
    }

    /// Switched on again before the helper stopped. A later install would have started it.
    @Test func aVPNThatCameBackStopsRemoval() throws {
        let mac = try Mac(), config = mac.data.appending(path: "config.json")
        try mac.deploy(Mac.newApp)
        try Data(#"{"macID":"studio","proxy":{"enabled":true}}"#.utf8).write(to: config)
        let (status, output) = try mac.run("tools/uninstall.sh")
        #expect(status == 1 && output.contains("switched on meanwhile") && !output.contains("The VPN is off"), "\(output)")
        #expect(try mac.settled() == Mac.newName)
    }

    // MARK: What is taken away is what was checked

    private func arrivals(_ mac: Mac) throws -> [(String, () throws -> Bool)] {
        let plist = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: mac.job), format: nil) as? [String: Any]).merging(["WorkingDirectory": "/"]) { $1 }
        let changed = mac.home.appending(path: "changed.plist"), data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: changed)
        let app = mac.app(), rules = "Contents/Resources/agent/rules-line.md", mine = mac.home.appending(path: "original.app")
        func found(_ name: String, _ bytes: Data) -> Bool {
            for place in ["Applications", "Library/LaunchAgents", ".local/bin"] {
                let folder = mac.home.appending(path: place)
                for path in files.enumerator(atPath: folder.path)?.compactMap({ $0 as? String }) ?? [] where path.hasSuffix(name) { if (try? Data(contentsOf: folder.appending(path: path))) == bytes { return true } }
            }
            return false
        }
        return [("command rm -f \(quoted(mac.named)); print -n mine > \(quoted(mac.named))", { (try? Data(contentsOf: mac.named)) == Data("mine".utf8) || found("old", Data("mine".utf8)) }),
                ("command rm -f \(quoted(mac.link)); print -n mine > \(quoted(mac.link))", { (try? Data(contentsOf: mac.link)) == Data("mine".utf8) || found("old", Data("mine".utf8)) }),
                ("command cp \(quoted(changed)) \(quoted(mac.job))", { (try? Data(contentsOf: mac.job)) == data || found("old", data) }),
                ("command mv \(quoted(app)) \(quoted(mine)); command mkdir \(quoted(app)); print -n mine > \(quoted(app))/keep", { found("keep", Data("mine".utf8)) && self.isThere(mine) }),
                ("print -n mine > \(quoted(app.appending(path: rules)))", { found("rules-line.md", Data("mine".utf8)) })]
    }

    /// Something else takes the place of the command, the job or the app while the VPN is being switched off.
    @Test(arguments: 0...4) func aReplacementDuringTheChecksIsKept(_ which: Int) throws {
        let mac = try Mac()
        try mac.deploy(Mac.newApp)
        let (act, kept) = try arrivals(mac)[which]
        let (status, output) = try mac.run("tools/uninstall.sh", env: ["DURING_vpn": act.replacingOccurrences(of: "command ", with: "").replacingOccurrences(of: "print -n", with: "printf")])
        #expect(status == 1 && !output.contains("Removed"), "\(output)")
        #expect(try kept() && !mac.events().contains("bootout") && mac.isRunning)
        for _ in 1...2 { try mac.script("tools/uninstall.sh", ["--force"], succeeds: false); #expect(try kept()) }
    }

    /// The same before every single step, and again with the script cut off right after it.
    @Test(arguments: 0...4, 1...34) func aReplacementAtAnyStepIsKept(_ which: Int, _ step: Int) throws {
        for cut in [false, true] {
            let mac = try Mac(); defer { mac.clear() }
            try mac.deploy(Mac.newApp)
            let (act, kept) = try arrivals(mac)[which]
            _ = try mac.run("tools/uninstall.sh", env: ["BEFORE": "\(step)", "ARRIVAL": "if [[ -e \(quoted([mac.named, mac.link, mac.job, mac.app(), mac.app()][which])) ]]; then print >> $HOME/came; \(act); fi"].merging(cut ? ["STOP_AT": "\(step + 1)"] : [:]) { $1 })
            guard isThere(mac.home.appending(path: "came")) else { continue }
            #expect(try kept(), "\(step) \(cut)")
            for _ in 1...2 { _ = try mac.run("tools/uninstall.sh"); #expect(try kept(), "\(step) \(cut) again") }
        }
    }

    /// Finding 15. The move out of its place failed, so the entry is still there and nothing may be called removed.
    @Test(arguments: ["com.agenthelper.helper.plist", "agentbar", "MacAgentHelper", "Mac Agent Helper.app"]) func aFailedMoveIsNotARemoval(_ name: String) throws {
        let mac = try Mac()
        try mac.deploy(Mac.newApp)
        let (status, output) = try mac.run("tools/uninstall.sh", env: ["MV_FAILS": name])
        #expect(status == 1 && !output.contains("Removed"), "\(output)")
        #expect(try mac.settled() == Mac.newName)
        try mac.script("tools/uninstall.sh")
        #expect(removed(mac))
    }
    @Test(arguments: ["com.agenthelper.helper.plist", "agentbar", "MacAgentHelper"]) func aFailedMoveWhileUndoingAFirstInstall(_ name: String) throws {
        let mac = try Mac()
        try #require(try !mac.deploy(Mac.newApp, env: ["STOP_AT": "retire"]))
        let (status, output) = try mac.run("packaging/deploy.sh", [mac.home.path, "no"], env: ["MV_FAILS": name])
        #expect(status != 0 && output.contains(name) && isThere(name == "agentbar" ? mac.link : name == "MacAgentHelper" ? mac.named : mac.job), "\(output)")
        try mac.deploy(mac.home, succeeds: false)
        #expect(!isThere(mac.app()) && !isThere(mac.job) && !isThere(mac.link) && !isThere(mac.named) && names(mac.apps).isEmpty)
    }

    /// Finding 14. The helper is needed to bring a store home, so a removal that cannot go on owes it a start.
    @Test(arguments: ["failed start", "cut off"]) func aStoppedHelperIsStartedAgain(_ how: String) throws {
        let mac = try Mac()
        try mac.deploy(Mac.newApp)
        try sql(mac, ["storage/a": #"{"id":"a"}"#])
        let move = "/usr/bin/sqlite3 \(quoted(mac.data.appending(path: "helper.sqlite"))) \"UPDATE kv SET v='{\\\"id\\\":\\\"a\\\",\\\"rootID\\\":\\\"ssd\\\"}'\""
        if how == "cut off" {
            var step = 1
            while try mac.events().last != "bootout" {
                try #require(step < 20); if !mac.isRunning { try mac.deploy(mac.app()) }
                _ = try mac.run("tools/uninstall.sh", env: ["STOP_AT": "\(step)"]); step += 1
                if try mac.events().contains("bootout") { break }
            }
            try shell(move)
        } else {
            let (status, output) = try mac.run("tools/uninstall.sh", env: ["DURING_vpn": move, "NO_START": "1"])
            #expect(status == 1 && output.contains("did not start again"), "\(output)")
        }
        #expect(!mac.isRunning && isThere(mac.app()))
        let (status, output) = try mac.run("tools/uninstall.sh", env: ["STORES": #"[{"phase":"switched","rootID":"ssd"}]"#])
        #expect(status == 1 && mac.isRunning, "\(output)")
        #expect(try mac.settled() == Mac.newName)
        try mac.script("tools/uninstall.sh", succeeds: false)
    }

    /// Findings 10 and 11. The records on disk count, whatever the helper's own list leaves out.
    @Test func recordsOnDiskStopRemoval() throws {
        let mac = try Mac()
        try mac.deploy(Mac.newApp)
        let home = #"{"id":"codex-sessions","path":"/x","live":"/x","asides":[]}"#
        for bad in ["{", #"{"id":"claude-a","path":"/a","live":"/Volumes/S/a","rootID":"ssd"}"#,
                    #"{"id":"a","path":"/a","live":"/a","standIn":{"path":"/b"}}"#, #"{"id":"a","move":{"ready":true,"switching":false}}"#,
                    #"{"id":"a","move":{"ready":false,"switching":true}}"#] {
            try sql(mac, ["storage/codex-sessions": home, "storage/a": bad])
            try mac.script("tools/uninstall.sh", env: ["STORES": "[]"], succeeds: false)
            #expect(intact(mac), "\(bad)")
        }
        #expect(try !mac.events().contains("vpn off"))
        try sql(mac, ["storage/a": home])
        let config = mac.data.appending(path: "config.json")
        try Data(#"{"storeRoots":{"claude-a":"ssd"}}"#.utf8).write(to: config)
        try mac.script("tools/uninstall.sh", env: ["STORES": "[]"], succeeds: false)
        try Data(#"{"storeRoots":{}}"#.utf8).write(to: config)
        try mac.script("tools/uninstall.sh", env: ["STORES": "[]"])
        #expect(removed(mac))
    }

    /// Finding 12. A move that lands after the check, while the VPN is being switched off, is seen once the helper has stopped.
    @Test func aStoreMovedMeanwhileStopsRemoval() throws {
        let mac = try Mac()
        try mac.deploy(Mac.newApp)
        try sql(mac, ["storage/a": #"{"id":"a"}"#])
        let move = "/usr/bin/sqlite3 \(quoted(mac.data.appending(path: "helper.sqlite"))) \"UPDATE kv SET v='{\\\"id\\\":\\\"a\\\",\\\"rootID\\\":\\\"ssd\\\"}'\""
        let (status, output) = try mac.run("tools/uninstall.sh", env: ["DURING_vpn": move])
        #expect(status == 1 && output.contains("meanwhile"), "\(output)")
        #expect(try mac.settled() == Mac.newName)
        try mac.script("tools/uninstall.sh", succeeds: false)
        try mac.script("tools/uninstall.sh", ["--force"])
        #expect(removed(mac))
    }

    /// Finding 18. Cut off before each step in turn, then tried again without --force.
    @Test(arguments: 1...42) func interruptedRemoval(at step: Int) throws {
        let mac = try Mac(), keep = mac.data.appending(path: "keep")
        defer { mac.clear() }
        try mac.deploy(Mac.newApp)
        try write(foreign, keep)
        let finished = try mac.script("tools/uninstall.sh", env: ["STOP_AT": "\(step)"])
        if step == 42 { #expect(finished, "Removal has more steps now. Raise the last one.") }
        // Whoever carries on is asked for again. The mark that the first run left is not a yes.
        if isThere(mac.app()) {
            let (status, output) = try mac.run("tools/uninstall.sh", env: ["MAY_REMOVE": "3"])
            #expect(status == 3 && output.contains("Only a person") && isThere(mac.app()) && isThere(mac.job) && mac.isRunning, "\(output)")
        }
        try mac.script("tools/uninstall.sh")
        #expect(removed(mac) && names(mac.apps).isEmpty, "\(names(mac.apps))")
        #expect(names(mac.job.deletingLastPathComponent()).isEmpty && names(mac.link.deletingLastPathComponent()).isEmpty)
        #expect(try Data(contentsOf: keep) == foreign)
    }

    /// Finding 16. An interrupted update never leaves half a job, and removal can carry on from it too.
    @Test(arguments: 1...UpgradeTests.lastStep) func interruptedUpdateThenRemoval(at step: Int) throws {
        let mac = try Mac()
        defer { mac.clear() }
        try mac.deploy(Mac.oldApp())
        try mac.deploy(Mac.newApp, env: ["STOP_AT": "\(step)"])
        if let job = try? Data(contentsOf: mac.job) {
            let plist = try PropertyListSerialization.propertyList(from: job, format: nil) as? [String: Any]
            #expect(plist?["Label"] as? String == "com.agenthelper.helper")
        }
        let (status, output) = try mac.run("tools/uninstall.sh")
        #expect(status == 0, "\(output)")
        #expect(removed(mac) && names(mac.apps).isEmpty)
    }
}
