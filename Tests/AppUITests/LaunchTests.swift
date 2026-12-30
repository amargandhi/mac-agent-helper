import Foundation
import Testing
@testable import AppUI

/// What the app's own program does with its options. A test copy once opened as a second app over the owner's work because `--help` was no option.
struct LaunchTests {
    private func plan(_ words: String..., home: String? = "/tmp/x", isLoose: Bool = false) -> Launch { Launch.plan(["AgentHelperApp"] + words, home: home, isLoose: isLoose) }
    private func isRefused(_ l: Launch, _ part: String) -> Bool { if case .refused(let why) = l { why.contains(part) } else { false } }

    @Test func helpAndUnknownWordsOpenNothing() {
        #expect(plan("--help") == .help && plan("-h") == .help && plan("--render", "/tmp/a", "--help") == .help && plan("--nonsense", "--help") == .help)
        for home in [nil, "/tmp/x"] { #expect(isRefused(plan("--hlep", home: home), "--hlep") && isRefused(plan("--version", home: home), "--version")) }
        #expect(isRefused(plan("--settings"), "--render") && isRefused(plan("--render"), "needs a value") && isRefused(plan("--render", "--panel"), "needs a value") && isRefused(plan("--open"), "needs a value") && isRefused(plan("--render", "/tmp/a", "--only"), "--only"))
    }
    @Test func theAppOpensAsBefore() {
        #expect(plan(home: nil) == .app && plan("--open", "setup", home: nil) == .app && plan("-AppleLanguages", "(ja)", "-NSDocumentRevisionsDebugMode", "YES", home: nil) == .app)
        #expect(plan("--render", "/tmp/a", "--settings", "--begins", "settings-general", "-AppleLanguages", "(ja)") == .render("/tmp/a") && plan("--render", "/tmp/a", "--open") == .render("/tmp/a"))
        #expect(plan("--measure") == .measure(nil) && plan("--measure", "settings", "rows") == .measure("settings") && plan("--measure", "window", "--turns") == .measure("window"))
    }
    /// Beside the installed app a loose program only draws, measures, or opens in a folder of its own.
    @Test func aLooseCopyDoesNotOpenBesideTheInstalledApp() {
        #expect(isRefused(plan(home: nil, isLoose: true), "AGENTHELPER_HOME") && isRefused(plan("--open", "settings", home: nil, isLoose: true), "--beside-installed"))
        #expect(plan(home: "/tmp/x", isLoose: true) == .app && plan("--beside-installed", home: nil, isLoose: true) == .app && plan("--render", "/tmp/a", home: nil, isLoose: true) == .render("/tmp/a") && plan("--help", home: nil, isLoose: true) == .help)
    }
    @Test func aTemporaryHomeDoesNotProtectAppPreferences() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "launch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func copy(_ id: String?) throws -> Bundle {
            let app = root.appending(path: "\(UUID().uuidString).app"), contents = app.appending(path: "Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            var info = ["CFBundlePackageType": "APPL", "CFBundleVersion": "1"]
            info["CFBundleIdentifier"] = id
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
            return try #require(Bundle(url: app))
        }
        for id: String? in ["com.agenthelper.app", "COM.AGENTHELPER.APP", nil] {
            let app = try copy(id)
            for words in [["--render", "out"], ["--render", "out", "--clicks"], ["--render", "out", "--press", "--beside-installed"], ["--measure", "settings"]] {
                for home in [nil, root.path] {
                    let result = Launch.plan(["app"] + words, home: home, isLoose: false, bundle: app)
                    #expect(isRefused(result, "bundle identifier"))
                }
            }
            #expect(Launch.plan(["app", "--open", "dashboard"], home: nil, isLoose: false, bundle: app) == .app)
            #expect(Launch.plan(["app", "--render", "out", "--help"], home: nil, isLoose: false, bundle: app) == .help)
        }
        for id in ["com.agenthelper.presscheck", "look.agenthelper"] {
            let app = try copy(id)
            #expect(Launch.plan(["app", "--render", "out", "--press"], home: root.path, isLoose: false, bundle: app) == .render("out"))
            #expect(Launch.plan(["app", "--measure", "settings"], home: root.path, isLoose: false, bundle: app) == .measure("settings"))
        }
    }
    @Test func aProgramOutsideAnAppIsLooseOnlyWhereTheAppIsInstalled() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "loose-\(UUID().uuidString)"), apps = root.appending(path: "Applications"), home = root.appending(path: "home"), bare = root.appending(path: "debug"); defer { try? FileManager.default.removeItem(at: root) }
        func app(_ at: URL, id: String = "com.agenthelper.app") throws { try FileManager.default.createDirectory(at: at.appending(path: "Contents"), withIntermediateDirectories: true); try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleVersion": "202612271627"], format: .xml, options: 0).write(to: at.appending(path: "Contents/Info.plist")) }
        func isLoose(_ u: URL) -> Bool { InstallNeed.isLoose(u, applications: apps, home: home) }
        try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true); #expect(!isLoose(bare))
        let installed = apps.appending(path: "Mac Agent Helper.app"), copy = root.appending(path: "Mac Agent Helper.app"), other = root.appending(path: "Other.app")
        try app(installed); try app(copy); try app(other, id: "com.example.other"); #expect(isLoose(bare) && isLoose(other) && !isLoose(installed) && !isLoose(copy))      // a whole copy offers to install or to open the installed one
    }
    /// Every option the program reads is one that is known, or it could never be used.
    @Test func everyOptionInTheProgramIsKnown() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources/AgentHelperApp")
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }      // the tests run without their source
        var read: Set<String> = []; for f in files where f.pathExtension == "swift" { for m in try String(contentsOf: f, encoding: .utf8).matches(of: #/(?:contains|firstIndex\(of:) ?\(?"(--[a-z-]+)"/#) { read.insert(String(m.1)) } }
        #expect(read.count > 15 && read.subtracting(Launch.known).isEmpty, "\(read.subtracting(Launch.known))"); for o in Launch.known { #expect(Launch.options.contains(o)) }
    }
}
