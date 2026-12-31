import Foundation
import HelperCore
import Testing
@testable import agentbar

/// Faults found in review: words that must never leave, the wrong thing being changed, and answers that claim too much.
struct CommandReviewTests {
    private func parse(_ s: String...) throws -> Request { try Command.parse(s, environment: [:]).request }
    private func refusal(_ s: [String], input: String? = nil) -> Failure? {
        do { if let input { _ = try Command.parse(s, environment: [:]) { Data(input.utf8) } } else { _ = try Command.parse(s, environment: [:]) }; return nil }
        catch let f as Failure { return f } catch { Issue.record("\(error)"); return nil }
    }
    private func raw(_ r: Request) throws -> String { String(decoding: try Wire.encoder().encode(r), as: UTF8.self) }
    private let me = Caller(agent: "claude", pid: 1)

    // MARK: Nothing private leaves
    @Test func aLoginIsRefusedBeforeItIsSentAndNeverRepeated() throws {
        let bad = "password=made-up-9f3a"
        for s in [["report", "failed", bad], ["report", "needs-owner", "Look", "--owner-said", bad], ["storage", "move", "s", "ssd", "--owner-said", bad]] {
            let f = refusal(s); #expect(f?.code == .usage && f.map { "\($0)".contains("made-up") } == false, "\(s)")
        }
        #expect(try refusal(["raw"], input: raw(Request(verb: "report", args: ["kind": "done", "text": .string(bad)], caller: me)))?.code == .usage)
        #expect(refusal(["report", "done", "Reset the password field on the page"]) == nil)
    }

    // MARK: The right record
    @Test func idsAreWholeOrRefused() throws {
        let long = String(repeating: "a", count: 128)
        #expect(try parse("show", "--id", long).id == long); #expect(refusal(["show", "--id", long + "a"])?.message == "Invalid request ID. Nothing was sent.")
        #expect(refusal(["show", "request"])?.code == .usage && refusal(["show", "request", "a b"])?.code == .usage)
        func sent(_ given: JSONValue, _ flags: [String]) throws -> Failure? { try refusal(flags + ["raw"], input: raw(Request(id: "r_2", verb: "hold", args: ["request_id": given], caller: me))) }
        #expect(try sent("r_1", ["--peer", "air"]) == nil); #expect(try sent("r_1", ["--peer", "air", "--id", "r_1"]) == nil)
        #expect(try sent("r_1", ["--peer", "air", "--id", "r_9"])?.code == .usage); #expect(try sent("", ["--peer", "air"])?.code == .usage); #expect(try sent(7, [])?.code == .usage)
    }
    @Test func anEmptyChangeNeverMeansTheLatest() throws {
        for s in [["catalogue", "undo", ""], ["catalogue", "undo", " "], ["catalogue", "undo", String(repeating: "c", count: 41)], ["undo", ""], ["setup", "undo", "a b"]] { #expect(refusal(s)?.message == "Invalid change ID. Nothing was changed.", "\(s)") }
        #expect(try parse("catalogue", "undo").args["id"] == nil && parse("undo", "s_1").args["id"] == "s_1")
    }
    @Test func twoToolsAtOnceClaimNeitherRun() {
        #expect(callerFrom(["CLAUDECODE": "1", "CLAUDE_CODE_SESSION_ID": "s", "CODEX_THREAD_ID": "t"]).run == nil)
        #expect(callerFrom(["CODEX_THREAD_ID": "t"]).run == "t" && callerFrom(["CLAUDE_CODE_SESSION_ID": "s"]).run == "s")
    }
    @Test func aProcessNumberIsAPersonsProcess() throws {
        for p in ["0", "1", "10000000", "99999999999999999999", "2.5"] { #expect(refusal(["hold", "--for", "1h", "--reason", "x", "--pid", p]) != nil, "\(p)") }
        #expect(try parse("hold", "--for", "1h", "--reason", "x", "--pid", "9999999").args["pid"] == 9_999_999)
    }
    @Test func timesGoAsTheHelperReadsThem() throws {
        #expect(try parse("show", "history", "--since", "1h30m").args["since"] == "5400s" && parse("show", "history", "--since", "24h").args["since"] == "24h")
    }
    @Test func tooMuchInputStopsAtOnce() throws {
        #expect(refusal(["raw"], input: String(repeating: "x", count: maxRequest + 2))?.message == "Input too large. Nothing was sent.")
        let p = Pipe(); try p.fileHandleForWriting.write(contentsOf: Data(repeating: 65, count: 20))
        #expect(throws: Failure.self) { try readInput(10, from: p.fileHandleForReading.fileDescriptor) }      // the pipe is still open
        let q = Pipe(); try q.fileHandleForWriting.write(contentsOf: Data("hello".utf8)); try q.fileHandleForWriting.close()
        #expect(try readInput(5, from: q.fileHandleForReading.fileDescriptor) == Data("hello".utf8))
    }

    // MARK: What a topic takes
    @Test func aTopicRefusesWhatItCannotUse() throws {
        #expect(try parse("show", "limits").args["topic"] == "usage")
        #expect(refusal(["show", "accounts"])?.fix?.contains("show limits") == true && refusal(["show", "chats"])?.fix?.contains("find TEXT") == true)
        #expect(refusal(["show", "drvies"])?.fix == "Did you mean MacAgentHelper show drives?" && refusal(["show", "zzzzzz"])?.fix == "MacAgentHelper show --help lists them.")
        #expect(refusal(["show", "network", "x"]) != nil && refusal(["show", "drives", "--since", "2h"]) != nil && refusal(["show", "vpn", "--at", "03:00"]) != nil)
    }
    @Test func aCountOfTokensIsOnlyAskedForWhenItCanBeGiven() {
        let day = "2026-12-01"
        for s in [["--range", "30d", "--by", "hour"], ["--since", "2026-12-05", "--until", day], ["--window", "5h"], ["--range", "reset"], ["--range", "reset", "--account", "unknown"], ["--provider", "nobody"], ["--since", "2099-01-01"]] { #expect(refusal(["usage"] + s)?.code == .usage, "\(s)") }
        for s in [["--range", "7d", "--by", "hour"], ["--since", day, "--until", day], ["--range", "reset", "--account", "Work", "--window", "5h"]] { #expect(refusal(["usage"] + s) == nil, "\(s)") }
        // Gemini CLI was refused while it was no provider. Every provider can be asked for by name now; a name that is none is still refused.
        for p in Provider.allCases { #expect(refusal(["usage", "--provider", p.rawValue]) == nil, "\(p)") }
    }

    // MARK: What a reply proves
    private func run(_ s: [String], _ reply: @escaping (Request) throws -> Answer) throws -> Answer { try Command.parse(s, environment: [:]).run(facts: URL(fileURLWithPath: "/nowhere"), send: { r, _ in try reply(r) }) }
    @Test func aLostAnswerToAQuestionIsSafeToRepeat() throws {
        let a = try run(["show", "drives"]) { _ in throw CocoaError(.coderReadCorrupt) }; #expect(a.error?.code == .failed && a.error?.retry == "safe" && a.outcome == .notDone)
        let b = try run(["sync"]) { _ in throw CocoaError(.coderReadCorrupt) }; #expect(b.error?.code == .unconfirmed)
    }
    @Test func aLostLookupStaysAboutTheFirstRequest() throws {
        for reply: (Request) throws -> Answer in [{ _ in throw CocoaError(.coderReadCorrupt) }, { _ in throw Failure(.appDown, "Down.") }, { r in Answer(req: r.id, outcome: .unconfirmed, text: "Still running.") }] {
            let a = try run(["show", "request", "r_first"], reply); #expect(a.error?.code == .unconfirmed && a.error?.fix?.contains("r_first") == true, "\(a.human)")
        }
    }
    @Test func anotherMacsFaultIsNotThisHelpers() throws {
        let a = try run(["show", "--on", "mini"]) { .failed($0.id, Failure(.appDown, "Mini is not running it.")) }; #expect(a.error?.message == "Mini is not running it.")
    }
    @Test func liveMeansEveryPartWasLive() throws {
        for s in [["show"], ["show", "drives"], ["fit"]] { #expect(try run(s + ["--require-live"]) { Answer(req: $0.id, text: "Fine.") }.error?.code == .stale, "\(s)") }
        let old = JSONValue.object(["coverage": .object(["macs": .array([.object(["state": "last_known"])])])])
        #expect(try run(["usage", "--require-live"]) { Answer(req: $0.id, data: old) }.error?.code == .stale)
        #expect(try run(["show", "needs", "--require-live"]) { Answer(req: $0.id, text: "Nothing is waiting for the owner.") }.error == nil)
    }
    @Test func aWaitNeverOutlastsTheHelpers() throws {
        #expect(try Command.parse(["wait", "sync", "--up-to", "9h"]).timeout == 14_410 && Command.parse(["sync"]).timeout < 60)
    }

    // MARK: From the recording
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func account(_ id: String, _ name: String, _ used: Double?, reset: TimeInterval? = 3600, ago: TimeInterval = 60, on: [String] = ["pro"]) -> AccountUsage {
        AccountUsage(id: id, provider: .claude, email: nil, displayName: name, signedInOn: on, limits: used.map { .init([LimitWindow(id: "5h", title: "5 hours", usedPercent: $0, resetsAt: reset.map { now.addingTimeInterval($0) }, durationSeconds: 18000)], state: .live, at: now.addingTimeInterval(-ago), source: "t") } ?? .unknown("Not read.", source: "t"))
    }
    private func fleet() -> FleetSnapshot {
        func drive(_ id: String, _ free: Int64, _ kind: DriveInfo.Kind) -> DriveInfo { DriveInfo(id: id, name: id, kind: kind, mountPath: kind == .internal ? "/" : "/Volumes/\(id)", totalBytes: 500_000_000_000, freeBytes: free * 1_000_000_000, keepFreeBytes: 15_000_000_000) }
        func mac(_ id: String, _ title: String) -> MacSnapshot { MacSnapshot(id: id, title: title, takenAt: now.addingTimeInterval(-60), drives: [drive("shared", 400, .network), drive("spare", 90, .external), drive("start-\(id)", 14, .internal)]) }
        let need = NeedItem(id: "n1", mac: "pro", text: "Private words", by: "claude", ref: "secret-ref", createdAt: now)
        return FleetSnapshot(me: "pro", macs: [mac("pro", "Pro"), mac("mini", "Mini"), mac("m3", "Mini")], accounts: [account("a", "Gone", 100, reset: -60), account("b", "Work", 96, on: ["pro", "mini"]), account("c", "Third", nil)], needs: [need],
                             events: [EventItem(id: "e1", at: now.addingTimeInterval(-60), mac: "pro", kind: "owner", text: "Owner's words: move it"), EventItem(id: "e2", at: now.addingTimeInterval(-60), mac: "pro", kind: "backup", text: "Backup finished")])
    }
    private func recorded(_ s: String..., from f: FleetSnapshot? = nil) throws -> Answer { Recorded(snapshot: f ?? fleet(), now: now).answer(try Command.parse(s, environment: [:]).request) }

    @Test func aShortAnswerStartsWithWhatCanStopWork() throws {
        let a = try recorded("show"), first = a.text.split(separator: "\n").prefix(4).joined(separator: "\n")
        #expect(first.contains("start-pro") && first.contains("\"Work\" · \"5 hours\" 96% used") && !first.contains("Gone"), "\(a.text)")
        let all = try recorded("show", "limits").text; #expect(all.contains("\"5 hours\" unknown, reset since") && !all.contains("100%") && all.contains("on Pro, Mini") && all.contains("resets "))
    }
    @Test func aRecordedMacIsFoundByNameOnlyWhenThereIsOne() throws {
        #expect(try recorded("show", "macs", "pro").facts.map(\.id) == ["pro"] && recorded("show", "drives", "--on", "Pro").facts.allSatisfy { $0.values["on"] == "pro" })
        #expect(try recorded("show", "macs", "Mini").error?.code == .ambiguous && recorded("show", "macs", "mini").facts.map(\.id) == ["mini"])
        #expect(try recorded("show", "limits", "--on", "mini").facts.map(\.id) == ["b"] && recorded("show", "limits", "work").facts.map(\.id) == ["b"])
    }
    @Test func theRecordingHoldsNoOnesWords() throws {
        for s in [["show", "needs"], ["show", "history"], ["snapshot", "fleet"]] {
            let a = Recorded(snapshot: fleet(), now: now).answer(try Command.parse(s, environment: [:]).request), all = String(decoding: try Wire.encoder().encode(a), as: UTF8.self)
            #expect(!all.contains("Private words") && !all.contains("secret-ref") && !all.contains("move it"), "\(s)")
        }
        #expect(try recorded("show", "history").text.contains("Backup finished"))
    }
    @Test func limitsAreNotTokensAndNowIsNotThen() throws {
        let t = try recorded("usage", "--by", "day"); #expect(t.outcome == .partial && t.facts.isEmpty && t.text == "Token counts and costs are unknown. Open Mac Agent Helper to check them.")
        let p = try recorded("show", "limits", "--at", "03:00"); #expect(p.facts.isEmpty && p.text.contains("cannot answer for a past time") && !p.text.contains("min ago"))
        #expect(try recorded("series", "--prefix", "cpu/", "--from", "03:00").text == "Unknown. This information needs the live helper.")
    }

    // MARK: The program itself
    private final class Here {}
    private func program(_ args: [String]) throws -> (out: String, code: Int32) {
        let p = Process(), out = Pipe(); p.executableURL = Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appending(path: "agentbar"); p.arguments = args
        p.environment = ["HOME": NSTemporaryDirectory(), "AGENTHELPER_HOME": NSTemporaryDirectory() + "MacAgentHelper-test-\(UUID().uuidString)", "PATH": "/usr/bin:/bin"]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = out; try p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return (String(decoding: d, as: UTF8.self), p.terminationStatus)
    }
    @Test func helpIsForTheCommandAskedAboutInEitherOrder() throws {
        for (a, b) in [(["hold", "--help"], ["--help", "hold"]), (["--id", "r1", "can", "--help"], ["--help", "can"]), (["raw", "--help"], ["--help", "raw"]), (["hold", "--for", "--help"], ["release", "--help"]), (["usage", "--help"], ["--help", "usage"])] {
            let x = try program(a), y = try program(b); #expect(x.code == 0 && x.out == y.out && x.out.hasPrefix("MacAgentHelper \(a.contains("hold") ? "hold" : a.first { ["can", "raw", "usage"].contains($0) }!)"), "\(a): \(x.out)")
        }
        #expect(try program(["--help"]).out.hasPrefix("MacAgentHelper answers questions") && program(["--help", "all"]).out.contains("catalogue show|check"))
    }
    @Test func aWordInsideTextIsNotACommand() throws {
        for w in ["raw", "can", "guide"] { let r = try program(["report", "--ref", w, "nonsense", "x"]); #expect(r.code == 2 && r.out.contains("Choose done, failed, needs-owner.") && !r.out.contains("{"), "\(w): \(r.out)") }
        #expect(try program(["can", "--id", "x", "--probe", "machine"]).code == 2)
    }
}
