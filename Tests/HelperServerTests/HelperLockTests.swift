import Foundation
import Testing
import HelperCore
@testable import HelperServer

/// The helper stops at the lock, before it reads or changes anything, so the built program can be run here.
@Suite struct HelperLockTests {
    private func home() throws -> URL { let u = URL(fileURLWithPath: "/tmp/ahl-" + UUID().uuidString.prefix(8)); try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }
    private func start(_ home: URL) throws -> (code: Int32, words: String) {
        let tool = Bundle(for: World.self).bundleURL.deletingLastPathComponent().appending(path: "agent-helperd"); try #require(FileManager.default.isExecutableFile(atPath: tool.path))
        let p = Process(), e = Pipe(); p.executableURL = tool; p.environment = ["AGENTHELPER_HOME": home.path, "HOME": home.path]; p.standardError = e; p.standardOutput = FileHandle.nullDevice
        try p.run(); let d = e.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }
    @Test func aFolderInItsPlaceIsNotAnotherHelper() throws {
        let h = try home(), lock = h.appending(path: "helper.lock"); defer { try? FileManager.default.removeItem(at: h) }
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false); try Data("mine".utf8).write(to: lock.appending(path: "a"))
        #expect(throws: Failure.self) { try HelperLock.take(lock) }
        let r = try start(h); #expect(r.code == 1 && r.words.contains("A folder is in the place of its lock file: \(lock.path)") && !r.words.contains("already running"))
        #expect(try Data(contentsOf: lock.appending(path: "a")) == Data("mine".utf8))
    }
    @Test func aBusyLockIsAnotherHelperAndAFreeOneIsTaken() throws {
        let h = try home(), lock = h.appending(path: "helper.lock"); defer { try? FileManager.default.removeItem(at: h) }
        let first = try #require(try HelperLock.take(lock)); #expect(try HelperLock.take(lock) == nil)
        let r = try start(h); #expect(r.code == 0 && r.words.contains("already running"))
        // Any test beside this one that is starting a program holds a copy of the lock until that program runs, as the helper's own programs would.
        close(first); let next = try #require(try HelperLock.take(lock, wait: 60)); close(next)
    }
    /// The one before has gone, and a program it was starting has the lock a moment longer. That is not another helper.
    @Test func aLockLetGoAMomentLaterIsWaitedFor() async throws {
        let h = try home(), lock = h.appending(path: "helper.lock"); defer { try? FileManager.default.removeItem(at: h) }
        let first = try #require(try HelperLock.take(lock)), late = Thread { usleep(300_000); close(first) }; late.start()
        let next = try #require(try HelperLock.take(lock, wait: 60)); #expect(try HelperLock.take(lock, wait: 0.1) == nil, "still only one at a time"); close(next)
    }

    /// The built program with settings that are damaged and no copy of them: it says why, then waits before it tries again, and the wait ends when it should.
    @Test(.timeLimit(.minutes(5))) func damagedSettingsAreNotTriedForEver() async throws {
        let h = try home(), settings = h.appending(path: "config.json"); defer { try? FileManager.default.removeItem(at: h) }
        try Data("{ broken".utf8).write(to: settings)
        for _ in 1...2 { let r = try start(h); #expect(r.code == 1 && r.words.contains("settings file is damaged"), "\(r)") }
        #expect(StartWait.why(base: h)?.contains("settings file is damaged") == true)
        func waiting(_ seconds: Int, _ act: (pid_t) throws -> Void) async throws -> Int32 {
            let tool = Bundle(for: World.self).bundleURL.deletingLastPathComponent().appending(path: "agent-helperd"), out = h.appending(path: "out"), p = Process()
            FileManager.default.createFile(atPath: out.path, contents: nil); let f = try FileHandle(forWritingTo: out); defer { try? f.close() }
            p.executableURL = tool; p.environment = ["AGENTHELPER_HOME": h.path, "HOME": h.path]; p.standardOutput = f; p.standardError = FileHandle.nullDevice; try p.run(); defer { if p.isRunning { p.terminate() } }
            while try !String(contentsOf: out, encoding: .utf8).contains("start.waits seconds=\(seconds) ") { try #require(p.isRunning); try await Task.sleep(for: .milliseconds(20)) }
            #expect(p.isRunning); let began = ContinuousClock.now; try act(p.processIdentifier)
            while p.isRunning { try await Task.sleep(for: .milliseconds(20)) }
            #expect(ContinuousClock.now - began < .seconds(45), "it did not wait to the end"); return p.terminationStatus
        }
        #expect(try await waiting(60) { kill($0, SIGCONT) } == 1, "somebody clicked Start: tried, and failed again")
        #expect(try await waiting(120) { _ in try Data("{ still broken".utf8).write(to: settings) } == 1, "the settings were changed")
        #expect(try await waiting(240) { kill($0, SIGTERM) } == 0, "an update stops it")
        #expect(try start(h).code == 1, "and the next one tries at once")
    }

    // MARK: The folder is taken away under a helper that runs
    /// Cleared, made anew, or another in its place: lost, but only after three looks that say so.
    @Test func aHelperWhoseFolderWasClearedNoticesIt() throws {
        let fm = FileManager.default
        func begin(_ change: (URL, URL) throws -> Void) throws -> [OwnFolder.Look] {
            let h = try home(), lock = h.appending(path: "helper.lock"); defer { try? fm.removeItem(at: h) }; let fd = try #require(try HelperLock.take(lock)); defer { close(fd) }
            var own = OwnFolder(lock.path, fd); #expect(own.ask() == .same && !own.note(.same)); try change(h, lock)
            let looks = (0..<4).map { _ in own.ask() }, ends = looks.map { own.note($0) }; #expect(ends == (looks[0] == .lost ? [false, false, true, true] : [false, false, false, false])); return looks
        }
        #expect(try begin { h, _ in try fm.removeItem(at: h) }[0] == .lost, "the whole folder")
        #expect(try begin { _, lock in try fm.removeItem(at: lock) }[0] == .lost, "what was in it")
        #expect(try begin { h, lock in try fm.removeItem(at: h); try fm.createDirectory(at: h, withIntermediateDirectories: true); try Data().write(to: lock) }[0] == .lost, "another helper has begun there")
        let aside = try home(); defer { try? fm.removeItem(at: aside) }
        #expect(try begin { h, _ in try fm.moveItem(at: h, to: aside.appending(path: "old")); try fm.createDirectory(at: h, withIntermediateDirectories: true) }[0] == .lost, "moved away, and the app made a new one")
    }
    /// What may look like it and is none: a helper that is well never ends for this.
    @Test func aHelperWhoseFolderIsOnlyAwayGoesOn() throws {
        let fm = FileManager.default, h = try home(), aside = try home(), lock = h.appending(path: "helper.lock"); defer { try? fm.removeItem(at: h); try? fm.removeItem(at: aside) }
        let fd = try #require(try HelperLock.take(lock)); defer { close(fd) }; var own = OwnFolder(lock.path, fd)
        func goesOn(_ why: Comment) { for _ in 0..<5 { let look = own.ask(); #expect(look != .lost && !own.note(look), why) } }
        try Data("x".utf8).write(to: h.appending(path: "helper.sqlite")); try fm.setAttributes([.posixPermissions: 0o644, .modificationDate: Date.distantPast], ofItemAtPath: lock.path); goesOn("files come and go beside it, and its dates change")
        try fm.moveItem(at: h, to: aside.appending(path: "h")); goesOn("moved away and nothing in its place: the drive has another name, or somebody puts it back"); try fm.moveItem(at: aside.appending(path: "h"), to: h); #expect(own.ask() == .same)
        chmod(h.path, 0); if getuid() != 0 { #expect(own.ask() == .unknown) }; goesOn("nobody may look"); chmod(h.path, 0o700); #expect(own.ask() == .same)
        // Two looks that say so and one that does not begin again.
        #expect(!own.note(.lost) && !own.note(.lost) && !own.note(.unknown) && !own.note(.lost) && !own.note(.lost) && !own.note(.same) && !own.note(.lost) && !own.note(.lost) && own.note(.lost))
        // The same folder through a link, as when somebody keeps it on another drive.
        let link = aside.appending(path: "link"); try fm.createSymbolicLink(at: link, withDestinationURL: h); let far = OwnFolder(link.appending(path: "helper.lock").path, fd); #expect(far.ask() == .same)
        // A drive that went away under it: the open file answers nothing any more.
        #expect(OwnFolder(lock.path, -1).ask() == .unknown)
    }
    /// The look every minute ends the helper, and never one that is well.
    @Test func theHelperEndsWhenItsFolderIsGone() async throws {
        let r = try await Rig(); defer { r.done() }; let h = try home(), lock = h.appending(path: "helper.lock"); defer { try? FileManager.default.removeItem(at: h) }
        let fd = try #require(try HelperLock.take(lock)), ends = Count(), others = Count(); defer { close(fd) }
        let s = Scheduler(hub: r.hub, router: r.server.router, services: r.services, facts: r.folder, starts: nil, folder: OwnFolder(lock.path, fd)) { $0 == "folder.gone" ? ends.add() : others.add() }; defer { s.stop() }
        for _ in 0..<6 { await s.lookAtPlace() }; #expect(ends.n == 0)
        try FileManager.default.removeItem(at: h); for _ in 0..<2 { await s.lookAtPlace() }; #expect(ends.n == 0, "not at the first look")
        await s.lookAtPlace(); #expect(ends.n == 1 && others.n == 0)
    }
}
