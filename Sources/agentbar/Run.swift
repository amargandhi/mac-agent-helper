import Foundation
import HelperCore

extension Command {
    var timeout: TimeInterval {
        switch request.verb {
        case "wait":
            return min(14_400, max(1, request.args["up_to_s"]?.double ?? 90)) + 10       // the helper waits 4 hours at most
        case "show" where request.args["topic"] == "change": return 15
        case "runs" where request.args["all"] == true: return 20
        // The helper asks the providers here for up to 20 s, and the other Macs beside that.
        case _ where requireLive && request.args["at"] == nil && ["now", "show", "snapshot"].contains(request.verb): return 45
        default: return Verbs.wait[request.verb] ?? max(request.args["on"] == nil ? 10 : 30, min(170, request.args["timeout_s"]?.double ?? 0) + 2)
        }
    }

    var read: Bool {
        switch request.verb {
        case _ where Verbs.commandReads.contains(request.verb): true
        case "mailbox": request.args["action"] == "show"
        case "vpn": ["status", "check"].contains(request.args["action"])
        default: false
        }
    }
    /// Questions the recording cannot answer. Losing their reply loses nothing.
    var asksOnly: Bool {
        switch request.verb {
        case _ where Verbs.asksOnly.contains(request.verb): true
        case "blocked": request.args["action"] == "list"
        case "update": ["check", "status"].contains(request.args["action"]?.string ?? "check")
        case "catalogue": ["show", "check", "history"].contains(request.args["action"]?.string ?? "")
        default: read
        }
    }
    /// Another Mac's helper answers these, so its fault is not a fault of the helper here.
    private var answeredElsewhere: Bool {
        let a = request.args
        return a["on"] != nil && a["on"] != "all" || a["mac"] != nil && request.verb == "show" && ["setup", "history"].contains(a["topic"]?.string ?? "")
    }
    /// The act this question is about, when it is `show request ID`.
    private var lookup: String? { request.verb == "show" && request.args["topic"] == "request" ? request.args["id"]?.string : nil }

    /// Every error says what to do next. The helper's own words win.
    func run(facts: URL = LocalFiles.facts, now: Date = Date(), place: () -> SetupStart.Place = SetupStart.place,
             send: (Request, TimeInterval) throws -> Answer = { try Transport().send($0, timeout: $1) }) -> Answer {
        var a = asked(facts: facts, now: now, place: place, send: send)
        if request.verb == "job-card", !json, a.error == nil, let data = a.data, let card = try? Wire.decode(JobCard.self, from: data) { a.text = Self.jobCardText(card) }
        if let e = a.error, e.fix == nil { a.error?.fix = Self.fix(e.code, request.verb) }; return a
    }
    static func fix(_ code: ErrorCode, _ verb: String) -> String? {
        switch code {
        case .usage:
            let word = Verbs.fixWord[verb] ?? verb.split(separator: "-").first.map(String.init) ?? verb
            return "Run MacAgentHelper \(word) --help."
        case .peerDown: return "MacAgentHelper show macs"
        default: return nil
        }
    }
    private func asked(facts: URL, now: Date, place: () -> SetupStart.Place, send: (Request, TimeInterval) throws -> Answer) -> Answer {
        do {
            let answer = try send(request, timeout)
            guard answer.schema == Wire.schema, answer.req == request.id else {
                return unconfirmed()
            }
            if answer.error == nil && answer.outcome == .unconfirmed { return unconfirmed(answer.text) }
            if answer.error == nil && answer.outcome == .notDone {
                return .failed(request.id, Failure(.failed, answer.text.isEmpty ? "The request failed." : answer.text,
                                                   fix: "Check Agent Helper."))
            }
            if let error = answer.error, error.code == .appDown || error.code == .sandboxed, lookup == nil, !answeredElsewhere {
                return notReady(error, place) ?? unavailable(error, facts: facts, now: now)
            }
            if requireLive && read && answer.error == nil && (
                answer.facts.contains(where: Self.isOld) || answer.hasOldSnapshot || unproved(answer)
            ) { return stale(old: answer.facts.filter(Self.isOld)) }
            return answer
        } catch let failure as Failure {
            if failure.code == .sandboxed || failure.code == .appDown {
                return notReady(failure, place) ?? unavailable(failure, facts: facts, now: now)
            }
            if failure.code == .unconfirmed { return unconfirmed() }
            return .failed(request.id, failure)
        } catch {
            // The helper might have acted before the reply was lost or damaged.
            return unconfirmed()
        }
    }

    /// A set-up command on a Mac without a running helper says what has to happen first, instead of that nobody answers.
    private func notReady(_ f: Failure, _ place: () -> SetupStart.Place) -> Answer? {
        guard f.code == .appDown, request.verb == "setup" || request.verb == "setup-set" else { return nil }
        return SetupStart.why(place()).map { .failed(request.id, $0) }
    }
    private func unconfirmed(_ said: String = "") -> Answer {
        if asksOnly && lookup == nil { return .failed(request.id, Failure(.failed, "No usable answer.", fix: "Check the helper version and repeat the question.", retry: "safe")) }
        // A lost lookup is about the first request, never about itself.
        let words = said.isEmpty ? lookup == nil ? "No confirmed reply. Check the request before trying again." : "No confirmed reply. What became of that request is still not known. Do not repeat it." : said
        return .failed(request.id, Failure(.unconfirmed, words, fix: "MacAgentHelper show request \(lookup ?? request.id)", retry: "look_up_first"))
    }
    /// An older helper can answer about now without saying when it looked. That is not a live answer.
    private func unproved(_ a: Answer) -> Bool {
        guard a.facts.isEmpty else { return false }
        switch request.verb {
        case "now", "fit": return true
        case "show": return request.args["at"] == nil && !["history", "request", "setup", "needs", "blocked"].contains(request.args["topic"]?.string ?? "")
        default: return false
        }
    }

    /// An account that is signed in nowhere has no limits to read. That is known now, and must not refuse the others for ever.
    private static func isOld(_ f: Fact) -> Bool { f.state != .live && !(f.what == "usage" && f.state == .unknown && f.values["signed_in_on"] == .array([])) }
    private func stale(fix: String? = nil, old: [Fact] = []) -> Answer {
        let which = old.prefix(3).map { "\(quoted($0.values["title"]?.string ?? $0.values["name"]?.string ?? $0.id)) \($0.ageSeconds.map { "was last read \($0 < 90 ? "\($0) s" : $0 < 5400 ? "\($0 / 60) min" : "\($0 / 3600) h") ago" } ?? "was not read")" }
        let message = request.verb == "wait" ? "The wait condition could not be confirmed live." : which.isEmpty ? "No live confirmation was available." : "Not all of it is live: " + which.joined(separator: ", ") + (old.count > 3 ? " and \(old.count - 3) more." : ".")
        return .failed(request.id, Failure(.stale, message,
                                            fix: fix ?? (["show", "fit", "now"].contains(request.verb) && request.args["on"] == nil && old.contains { $0.what != "usage" } ? "Ask one Mac that answers: add --on NAME. " : "") + "Leave out --require-live to read what was last known, with its age.", retry: "safe"))
    }

    private func unavailable(_ failure: Failure, facts: URL, now: Date) -> Answer {
        if let lookup {
            return .failed(request.id, Failure(.unconfirmed, "What became of request \(lookup) cannot be checked. \(failure.message) Do not repeat it.", fix: failure.fix ?? "MacAgentHelper show request \(lookup)", retry: "look_up_first"))
        }
        if request.verb == "live" { return .failed(request.id, failure) }
        var problem = failure
        if read {
            do {
                let snapshot = try LocalFiles.snapshot(facts)
                if requireLive || request.verb == "wait" { return stale(fix: failure.fix) }
                return Recorded(snapshot: snapshot, now: now).answer(request)
            } catch is DecodingError {
                problem.message += " The recording is damaged or incompatible."
            } catch {
                problem.message += " No readable recording is available."
            }
            if request.verb == "wait" { problem.message += " The wait did not start." }
        } else {
            problem.message += " " + consequence
        }
        if problem.fix == nil { problem.fix = "Open Agent Helper and check access." }
        return .failed(request.id, problem)
    }

    private var consequence: String {
        switch request.verb {
        case "hold": "No hold started. The Mac may still sleep."
        case "release": "The hold was not released."
        case "here": "Nothing was said about how long that Mac is here."
        case "report": "The report was not saved."
        case "limit-import-old": OldReadingText.unavailable
        case "label": "The drive label was not changed."
        case "backup": "Saving did not start."
        case "sync": "Sync did not start."
        case "storage-plan": "No storage plan was made."
        case "storage-move": "No files were moved."
        case "storage-delete-original": "The original was not deleted."
        case "storage-root-add", "storage-root-remove": "Storage locations were not changed."
        case "peer-add", "peer-remove": "The Mac list was not changed."
        case "peer-discover": "No search for Macs started."
        case "vpn": "The VPN was not changed."
        case "mailbox": "The iCloud mailbox was not changed."
        case "vpn-import": "No VPN file was imported."
        case "awake-set": "Keep awake was not changed. The Mac may still sleep."
        case "awake-mode": "The awake mode was not changed."
        case "clear-need", "snooze-need", "undo-need": "The item was not changed."
        case "rename-account": "The account was not renamed."
        case "organise": "No project and no name was changed."
        case "projects": "Projects were not read."
        case "review-save", "review-answer", "review-delete", "review-restore": "No review was saved or changed."
        case "before": "Past chats were not searched, so whether this was done before is not known."
        case "export", "export-file": "Nothing was exported, and no file was made."
        case "restore": "No files were restored."
        case "history-set": "What is kept was not changed."
        case "chat-ended": "The end of the chat was not noted. It is saved at the next time set."
        case "open-account": "Nothing was opened."
        case "speed", "speed-test": "No speed was measured."
        case "carry", "carry-set": "No changes were made to carrying saved chats."
        case "update": "Nothing was updated."
        case "can", "blocked": "Nothing was checked or saved."
        case "catalogue", "catalogue-accept": "The catalogue was not read or changed."
        default: "No settings were changed."
        }
    }
}

extension Answer {
    static func failed(_ id: String, _ error: Failure) -> Self {
        .init(req: id, outcome: error.code == .unconfirmed ? .unconfirmed : .notDone, error: error)
    }

    var hasOldSnapshot: Bool {
        func old(_ value: JSONValue) -> Bool {
            if let state = value["state"]?.string, ["unknown", "last_known"].contains(state) { return true }
            if case .array(let accounts) = value["accounts"] {
                return accounts.contains { account in
                    if (account["signedInOn"] ?? account["on"]) == .array([]), (account["limits"]?["state"] ?? account["state"]) == "unknown" { return false }     // signed in nowhere
                    if let limits = account["limits"] { return limits["state"] != "live" }
                    return account["state"] != "live"   // compact show fleet
                }
            }
            return false
        }
        guard let data else { return false }
        if old(data) { return true }
        if case .array(let counted) = data["coverage"]?["macs"], counted.contains(where: old) { return true }
        if case .array(let macs) = data["macs"] { return macs.contains(where: old) }
        return false
    }

    var human: String {
        var lines: [String] = []
        if let error {
            lines.append("\(error.code == .unconfirmed ? "Unconfirmed" : "Not done"): \(error.message)")
            lines.append("Fix: \(error.fix ?? "Run MacAgentHelper show to check the current state.")")
            lines.append("\(error.code.rawValue) · retry \(error.retry) · exit \(error.code.exit)")
        } else if !text.isEmpty {
            lines.append(text)
        }
        lines += next.filter { $0 != error?.fix }.map { "Next: \($0)" }
        return lines.joined(separator: "\n")
    }
}
