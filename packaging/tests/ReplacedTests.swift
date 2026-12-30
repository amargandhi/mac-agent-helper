import Foundation
import Testing

/// Something else, such as Sparkle, put a new app in the place of ours. Our installer replaces the helper, proves it and keeps the way back.
struct ReplacedTests {
    private struct Line: Decodable { var stage: String, result: String?, reason: String?, from: String?, to: String? }
    private let files = FileManager.default

    /// The new app is in its place, the earlier one is kept in `updates`, and the earlier helper still runs.
    private func replaced() throws -> (mac: Mac, was: URL) {
        let mac = try Mac(); try mac.deploy(Mac.oldApp())
        let was = mac.data.appending(path: "updates/was.app"), old = try #require(files.contentsOfDirectory(atPath: mac.apps.path).first)
        try files.createDirectory(at: was.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: mac.apps.appending(path: old), to: was); try files.copyItem(at: Mac.newApp, to: mac.app()); return (mac, was)
    }
    private func deploy(_ mac: Mac, _ more: [String], env: [String: String] = [:]) throws -> (code: Int32?, total: Line?, why: String?) {
        let (code, text) = try mac.run("packaging/deploy.sh", [mac.app().path, "auto", "--json"] + more, env: env)
        let lines = text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Line.self, from: Data($0.utf8)) }
        return (code, lines.last { $0.stage == "total" }, lines.first { $0.reason != nil }?.reason)
    }

    @Test func theHelperIsReplacedAndTheEarlierAppIsKept() throws {
        let (mac, was) = try replaced(); defer { mac.clear() }; let new = try mac.info(Mac.newApp, "CFBundleVersion")
        let r = try deploy(mac, ["--was", was.path]); #expect(r.code == 0 && r.total?.result == "updated" && r.total?.from == "202602010000" && r.total?.to == new, "\(r)")
        #expect(try mac.settled() == Mac.newName); #expect(try mac.info(mac.previous, "CFBundleVersion") == "202602010000"); #expect(!files.fileExists(atPath: was.path))
        #expect(try deploy(mac, []).total?.result == "same")
        try mac.deploy(mac.previous); #expect(try mac.settled() == Mac.oldName)          // and going back works as after our own update
    }
    @Test func aNewHelperThatDoesNotAnswerGivesTheEarlierOneBack() throws {
        let (mac, was) = try replaced(); defer { mac.clear() }
        let r = try deploy(mac, ["--was", was.path], env: ["NO_REPLY": "/Mac Agent Helper.app"]); #expect(r.code != 0 && r.total?.result == "restored" && r.why == "no_answer", "\(r)")
        #expect(try mac.settled() == Mac.oldName); #expect(!files.fileExists(atPath: mac.previous.path) && files.fileExists(atPath: was.path))
    }
    /// The drive is full, and the new app is in its place already with the earlier helper beside it. So the earlier app goes back too, unless its helper is busy.
    @Test func aFullDriveGivesTheEarlierOneBack() throws {
        let (mac, was) = try replaced(); defer { mac.clear() }
        let busy = try deploy(mac, ["--was", was.path], env: ["FULL": "1", "SYNCING": "1"]); #expect(busy.code != 0 && busy.total?.result == "unfinished" && busy.why == "space", "\(busy)")
        #expect(files.fileExists(atPath: mac.app().path) && files.fileExists(atPath: was.path) && mac.isRunning)
        let r = try deploy(mac, ["--was", was.path], env: ["FULL": "1"]); #expect(r.code != 0 && r.total?.result == "restored" && r.why == "space", "\(r)")
        #expect(try mac.settled() == Mac.oldName); #expect(try mac.info(mac.app(Mac.oldName), "CFBundleVersion") == "202602010000")
        #expect(!files.fileExists(atPath: mac.data.appending(path: "updates/put-back").path))       // not the fault of that version
    }
    /// Pulled out at any step: the next run ends with one whole app and its own helper, whichever version it is.
    @Test(arguments: [false, true], 1...70) func cutOffAnywhereIsSettledByTheNextRun(_ full: Bool, _ step: Int) throws {
        let (mac, was) = try replaced(); defer { mac.clear() }
        if try deploy(mac, ["--was", was.path], env: ["STOP_AT": "\(step)"].merging(full ? ["FULL": "1"] : [:]) { $1 }).code != nil { return }
        if files.fileExists(atPath: mac.app().path), files.fileExists(atPath: was.path) { _ = try deploy(mac, ["--was", was.path]) } else { try mac.deploy(Mac.newApp) }
        let name = try mac.settled(); #expect([Mac.newName, Mac.oldName].contains(name))
    }
    @Test func onlyAnEarlierVersionIsAWayBack() throws {
        let (mac, _) = try replaced(); defer { mac.clear() }; let before = try mac.events()
        #expect(try deploy(mac, ["--was", Mac.newApp.path]).why == "newer"); #expect(try deploy(mac, ["--was", "/nowhere.app"]).why == "signature"); #expect(try mac.events() == before)
        let other = try mac.run("packaging/deploy.sh", [Mac.newApp.path, "no", "--was", mac.app().path]); #expect(other.status != 0); #expect(try mac.events() == before)
    }
    /// The app is right and a helper answers, but it is the earlier one.
    @Test func anEarlierHelperBesideANewAppIsNotCalledTheSame() throws {
        let mac = try Mac(); defer { mac.clear() }; try mac.deploy(Mac.newApp); #expect(try deploy(mac, []).total?.result == "same")
        #expect(try deploy(mac, [], env: ["RUNS_BUILD": "202602010000"]).total?.result == "repaired"); #expect(try mac.settled() == Mac.newName)
        // One that still runs after the restart is a failure, and is never called done.
        let stays = try Mac(); defer { stays.clear() }; try stays.deploy(Mac.newApp)
        let r = try deploy(stays, [], env: ["RUNS_BUILD": "202602010000", "RUNS_ON": "1"]); #expect(r.code != 0 && r.why == "no_answer", "\(r)")
    }
    @Test func onlyACheckedCopyGoesInWhenThatIsAsked() throws {
        let mac = try Mac(); defer { mac.clear() }; let pretend = ["SIGNERS": "pretend"]
        #expect(try mac.run("packaging/deploy.sh", [Mac.newApp.path, "no", "--released"], env: pretend).status != 0); #expect(!mac.isRunning)
    }
}
