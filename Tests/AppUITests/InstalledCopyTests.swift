import AppKit
import Testing
@testable import AppUI

/// Only plist fixtures and simulated processes. Nothing asks Launch Services to open an app.
@MainActor struct InstalledCopyTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "open-\(UUID())")
    private var home: URL { root.appending(path: "home") }
    private var apps: URL { root.appending(path: "Applications") }
    private var places: [URL] { InstallNeed.places(apps, home) }
    private var download: URL { root.appending(path: "Downloads/Mac Agent Helper.app") }
    private var installed: URL { home.appending(path: "Applications/Agent Helper.app") }
    private let id = "com.agenthelper.app"

    private func bundle(_ url: URL, build: String = "2", identifier: String = "com.agenthelper.app") throws {
        try FileManager.default.createDirectory(at: url.appending(path: "Contents"), withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": identifier, "CFBundleVersion": build]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: url.appending(path: "Contents/Info.plist"))
    }

    @Test(arguments: ["1", "2"]) func openActivatesOnlyTheInstalledMenu(_ build: String) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try bundle(download, build: build)
        try bundle(places[0], identifier: "some.other.app")
        try bundle(installed)
        let job = home.appending(path: "Library/LaunchAgents/com.agenthelper.helper.plist")
        try FileManager.default.createDirectory(at: job.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: job)
        #expect(InstallNeed.of(download, applications: apps, home: home) == (build == "2" ? .same : .older(installed: "2")))

        var activated: [String] = []
        let running: [InstalledCopy.Running] = [
            .init(url: download, id: id) { activated.append("download"); return true },
            .init(url: places[0], id: "some.other.app") { activated.append("other"); return true },
            .init(url: installed, id: "wrong.id") { activated.append("wrong"); return true },
            .init(url: installed.resolvingSymlinksInPath(), id: id) { activated.append("installed"); return true }
        ]
        let done = await InstalledCopy().open(current: download, places: places, running: running) { _, _ in
            Issue.record("Asked for a second process"); return nil
        }
        #expect(done && activated == ["installed"])
    }

    @Test func missingMenuGetsOneRequestForThisURLOnly() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try bundle(places[0], identifier: "some.other.app")
        try bundle(installed)
        let welcome = InstalledCopy()
        let other = InstalledCopy.Running(url: download, id: id) { Issue.record("Activated the download"); return true }
        var opened: [URL] = []
        let done = await welcome.open(current: download, places: places, running: [other]) { url, configuration in
            opened.append(url)
            #expect(configuration.activates && !configuration.createsNewApplicationInstance && !configuration.allowsRunningApplicationSubstitution)
            // The button and the end of the Login Items wait can coincide.
            let again = await welcome.open(current: download, places: places, running: []) { url, _ in opened.append(url); return nil }
            #expect(!again)
            return .init(url: url, id: id) { true }
        }
        #expect(done && opened.map(\.path) == [installed.path])
    }

    @Test func approvalFindsTheMenuStartedByTheInstaller() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try bundle(installed)
        var running: [InstalledCopy.Running] = [], checks = 0, activations = 0
        let allowed = await InstalledCopy.waitUntilAllowed(isHeld: {
            checks += 1
            if checks == 1 { return true }
            running = [.init(url: installed, id: id) { activations += 1; return true }]
            return false
        }, pause: {})
        try #require(allowed && checks == 2)
        let done = await InstalledCopy().open(current: download, places: places, running: running) { _, _ in
            Issue.record("The installer already opened it"); return nil
        }
        #expect(done && activations == 1)
    }

    @Test func failedOrMisdirectedOpenKeepsWelcomeForRetry() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let welcome = InstalledCopy()
        try bundle(places[0], identifier: "some.other.app")
        let missing = await welcome.open(current: download, places: places, running: []) { _, _ in
            Issue.record("Unrelated app"); return nil
        }
        #expect(!missing)
        try bundle(installed)
        let denied = InstalledCopy.Running(url: installed, id: id) { false }
        let handedOver = await InstalledCopy().open(current: download, places: places, running: [denied]) { _, _ in
            Issue.record("Failed activation must not start another copy"); return nil
        }
        #expect(handedOver) // Focus was declined, but the installed copy is already running.
        for reply: InstalledCopy.Running? in [nil, .init(url: download, id: id) { true }, .init(url: installed, id: "other") { true }, denied] {
            let done = await welcome.open(current: download, places: places, running: []) { _, _ in reply }
            #expect(done == (reply?.url == installed && reply?.id == id))
        }
    }

    @Test func onlyAnOpenInstalledCopyTakesOverWelcome() {
        #expect(InstalledCopy.shouldHandOver(.same, isOpen: true))
        #expect(InstalledCopy.shouldHandOver(.install, isOpen: true))
        #expect(!InstalledCopy.shouldHandOver(.same, isOpen: false))
        #expect(!InstalledCopy.shouldHandOver(.repair, isOpen: true))
        #expect(!InstalledCopy.shouldHandOver(.update(from: "1", to: "2"), isOpen: true))
        #expect(!InstalledCopy.shouldHandOver(.older(installed: "2"), isOpen: true))
    }

    @Test func repairInPlaceNeedsNoOtherProcess() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try bundle(installed)
        let kept = home.appending(path: "Library/Application Support/AgentHelper")
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: kept.appending(path: "config.json"))
        let alias = root.appending(path: "alias.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: installed)
        #expect(InstallNeed.of(alias, applications: apps, home: home) == .repair)
        try bundle(places[0])     // Another recognised path must not take over an in-place repair.
        let done = await InstalledCopy().open(current: alias, places: places, running: []) { _, _ in
            Issue.record("Reopened this copy"); return nil
        }
        #expect(done)
    }
}
