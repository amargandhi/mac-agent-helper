import Foundation
import HelperCore

/// `MacAgentHelper can`: starts the worker, waits a short fixed time, and says unknown for whatever did not arrive.
struct CanCommand {
    static let help = """
    MacAgentHelper can [topic or tool] [--on MAC] [--json]
    What works on this Mac now: yes, no or unknown, why, and what to do next. It only looks. It changes and installs nothing.
    Topics: \(CanCheck.topics.joined(separator: ", ")). Or name a tool: MacAgentHelper can docker
    --on MAC asks another Mac's helper for \(CanCheck.machineTopics.joined(separator: ", ")) and ssh.
    MacAgentHelper can ssh: which agent commands are found when another Mac sends one over SSH, and what to do about the rest. Run only when named, because it starts your shell.
    """
    static let limit = 1.7
    var worker = Bundle.main.executablePath ?? CommandLine.arguments[0], limit = Self.limit

    static func answer(_ options: Options) throws -> Answer {
        var o = options; _ = o.pop(); _ = try o.flag("json"); let live = try o.flag("require-live"), id = o.take("id") ?? "local", word = o.pop(), on = o.take("on"); try o.finish()
        let a: Answer
        if let on {
            guard safeMac(on) else { throw usage("Invalid Mac name.") }
            if word != nil, !place(word).topics.contains(where: (CanCheck.machineTopics + CanCheck.asked).contains) { throw usage("That depends on the app that asks, so another Mac's helper cannot answer it.", "Run this check in the affected app on that Mac.") }
            let r = Command(request: Request(id: id == "local" ? "r_can" : id, verb: "can", args: ["on": .string(on)].merging(word?.lowercased() == "ssh" ? ["topic": "ssh"] : [:]) { a, _ in a }, caller: callerFrom(ProcessInfo.processInfo.environment)), json: true, requireLive: true).run()
            guard r.error == nil else { return r }
            guard let all = r.data.flatMap({ try? Wire.decode([CanCheck].self, from: $0) }) else { throw Failure(.failed, "\(Text.safe(on)) sent an answer this command cannot read.", fix: "Install the same version on both Macs.") }
            if word?.lowercased() == "ssh", !all.contains(where: { $0.topic == "ssh" }) { throw Failure(.failed, "\(Text.safe(on)) runs an older version that cannot check this.", fix: "Install the same version on both Macs.") }
            a = try words(all.map { $0.seen() }, asked: word, id: id, on: on)
        } else { a = try words((word?.lowercased() == "ssh" ? Self(limit: 9) : Self()).ask(word), asked: word, id: id) }
        if live, a.facts.contains(where: { $0.state != .live }) { throw Failure(.stale, "Part of this is not known now. \(a.text)", fix: "Run it again without --require-live to read what is known.", retry: "safe") }
        return a
    }

    /// Where to look for what was asked, before any work starts. A name nothing here knows can only be a drive or another Mac.
    static func place(_ word: String?) -> (topics: [String], item: String?) {
        guard let low = word?.lowercased() else { return (CanCheck.topics, nil) }; if (CanCheck.topics + CanCheck.asked).contains(low) { return ([low], nil) }
        let same = ["homebrew": "brew", "python": "python3", "ripgrep": "rg", "sed -i": "sed", "date -d": "date", "grep -p": "grep", "readlink -f": "readlink", "stat -c": "stat", "find -printf": "find", "bash 4": "bash", "xcodebuild": "xcode", "xcrun": "xcode", "simctl": "simulators"], name = same[low] ?? low
        if CanCheck.topics.contains(name) { return ([name], nil) }
        if ["git", "gh", "node", "python3", "rg", "jq", "brew"].contains(name) { return (["tools"], name) }
        if ["docker", "container"].contains(name) { return (["containers"], name) }
        if ["sed", "date", "grep", "timeout", "readlink", "flock", "sha256sum", "stat", "find", "ss", "bash"].contains(name) { return (["shell"], name) }
        let titles = ["sandbox": ["work outside a sandbox"], "network": ["reach the internet"], "space": ["disk space", "load", "room for a large job"], "permissions": ["full-disk", "full disk access", "folders", "desktop, documents and downloads", "screen recording", "accessibility"], "xcode": ["licence", "xcode licence", "first-launch", "xcode set-up", "simulators"]]
        if let t = titles.first(where: { $0.value.contains { $0.contains(low) } }) { return ([t.key, "drives", "macs"], nil) }      // a drive can have such a name too
        return (["drives", "macs"], nil)
    }
    /// Everything the worker found in time, and an unknown for whatever it did not finish.
    func ask(_ word: String?, args: [String] = ["can", "--probe", "caller"], now: Date = Date()) -> [CanCheck] {
        let (due, item) = Self.place(word)
        let r = Abandon.run(worker, args + [due.joined(separator: ","), "-"] + [item].compactMap { $0 }, limit: limit, group: true) { t in due.allSatisfy { t.contains(CanProbe.doneMark + $0 + "\n") } }
        return Self.read(r.out, due: due, item: item, limit: limit, now: now)
    }
    static func read(_ out: String, due: [String], item: String? = nil, limit: Double, now: Date = Date()) -> [CanCheck] {
        let lines = out.components(separatedBy: "\n"), got = lines.compactMap { l in l.hasPrefix("{") ? try? Wire.decoder().decode(CanCheck.self, from: Data(l.utf8)) : nil }
        return due.flatMap { t -> [CanCheck] in
            if lines.contains(CanProbe.doneMark + t) { return got.filter { $0.topic == t } }
            return [.missing(t, item, "The check did not finish in \(limit) seconds.", next: "MacAgentHelper can \(item ?? t)", at: now)]
        }
    }

    // MARK: Words
    static func words(_ all: [CanCheck], asked: String?, id: String, on: String? = nil, now: Date = Date()) throws -> Answer {
        var list = all.map { $0.from == "caller" ? $0 : $0.seen(at: now) }
        func out(_ lines: [String]) -> Answer {
            Answer(req: id, outcome: list.contains { $0.answer == .unknown } ? .partial : .complete, text: lines.joined(separator: "\n"), facts: list.map { c in
                Fact(what: "can", id: c.id, state: c.last != nil || c.answer != .unknown && now.timeIntervalSince(c.at) > CanCheck.counts ? .lastKnown : c.answer == .unknown ? .unknown : .live, ageSeconds: Int(max(0, now.timeIntervalSince(c.at))), src: c.from, why: c.why, values: ["answer": .string(c.answer.rawValue)].merging(c.last.map { ["last_answer": .string($0.rawValue)] } ?? [:]) { a, _ in a })
            }, data: Wire.value(list))
        }
        if let asked {
            let at = place(asked), typed = asked.lowercased(), all = CanCheck.topics + CanCheck.asked
            // Another name for one topic, as xcodebuild is for xcode, is that topic.
            let low = !all.contains(typed) && at.item == nil && at.topics.count == 1 ? at.topics[0] : typed, known = all.contains(low), item = at.item ?? low, seen = list
            list = seen.filter { known ? $0.topic == low : $0.id.lowercased().hasSuffix("/" + item) || !$0.isNone && $0.title.lowercased().contains(low) || $0.topic == "shell" && $0.title.lowercased().hasPrefix(item + " ") }
            // What was asked about may be in the part that gave no answer.
            if list.isEmpty { list = seen.filter { $0.answer == .unknown && $0.id == $0.topic + "/" + $0.topic && at.topics.contains($0.topic) } }
            if list.isEmpty { guard known else { throw usage("Nothing is checked under \(quoted(asked)).", "Topics: \((CanCheck.topics + CanCheck.asked).joined(separator: ", ")).") }; return out(["Nothing to report."]) }
            return out(list.map { c in c.isNone && c.last == nil ? c.why : "\(mark(c)) · \(c.title): \(c.why)" + (c.next.map { "\n  \(c.topic == "shell" ? "On a Mac" : "Next"): \($0)" } ?? "") })
        }
        return out(brief(list, on: on, now: now))
    }
    /// What is wrong first, then one line of what is fine.
    static func brief(_ all: [CanCheck], on: String?, now: Date) -> [String] {
        func some(_ a: CanCheck.Answer, _ topic: String? = nil) -> [CanCheck] { all.filter { $0.answer == a && !($0.isNone && $0.last == nil) && (topic == nil || $0.topic == topic) } }
        let os = ProcessInfo.processInfo.operatingSystemVersion, clock = DateFormatter(); clock.locale = Locale(identifier: "en_GB"); clock.dateFormat = "HH:mm"
        var lines = ["\(on.map { quoted($0) } ?? "This Mac, macOS \(os.majorVersion).\(os.minorVersion)") · \(clock.string(from: now)) · \(some(.yes).count) yes, \(some(.no).count) no, \(some(.unknown).count) unknown"]
        // These three come as groups: one line each, not one line a check.
        let grouped = ["shell", "tools", "permissions"], alone = some(.no).filter { !grouped.contains($0.topic) }
        lines += alone.map { "No · \($0.title): \($0.why)" + ($0.next.map { " Next: \($0)" } ?? "") }
        let missing = some(.no, "tools"); if !missing.isEmpty { lines.append("No · Tools: \(missing.map(\.title).joined(separator: ", ")). Next: MacAgentHelper can tools") }
        let refused = some(.no, "permissions"); if !refused.isEmpty { lines.append("No · Not allowed by macOS: \(refused.map { $0.title.lowercased() }.joined(separator: ", ")). Next: MacAgentHelper can permissions") }
        let linux = some(.no, "shell"); if !linux.isEmpty { lines.append("No · Linux forms: \(linux.map(\.title).joined(separator: ", ")). Next: MacAgentHelper can shell gives the Mac form of each.") }
        lines += some(.unknown).map { "Unknown · \($0.title): \($0.why)" }
        let fine = some(.yes).filter { $0.topic != "shell" }
        if !fine.isEmpty { lines.append("Yes · " + fine.map { short($0) }.joined(separator: ", ")) }
        lines.append("More: MacAgentHelper can TOPIC (\(CanCheck.topics.filter { t in all.contains { $0.topic == t } }.joined(separator: ", ")) or ssh). Faults and fixes: MacAgentHelper guide")
        return lines
    }
    private static func mark(_ c: CanCheck) -> String { c.answer.rawValue.prefix(1).uppercased() + c.answer.rawValue.dropFirst() }
    private static func short(_ c: CanCheck) -> String {
        let first = c.why.prefix { $0 != "," && $0 != " " }
        switch c.id {
        case "sandbox/sandbox": return "no sandbox"
        case "network/internet": return "internet"
        case "xcode/simulators": return "simulators (\(c.why.dropLast()))"
        case "xcode/licence": return "licence"
        case _ where c.topic == "github": return "GitHub sign-in"
        case "space/disk": return c.why.components(separatedBy: " on ").first ?? c.title
        default: return first.contains(".") && first.first?.isNumber == true && c.topic != "drives" ? "\(c.title) \(first)" : c.topic == "permissions" ? c.title.lowercased() : c.title
        }
    }
}

/// The commands that run in the agent's own process.
enum OwnCommands {
    static let help = """
      can [topic]    what works on this Mac: tools, Xcode, drives, network, permissions
      guide [problem]    checked fixes for common Mac faults
      blocked "WHAT STOPPED YOU" [--command NAME] [--fix TEXT]    blocked list    a record for the owner and other agents
      open ACCOUNT [--on MAC] [--in FOLDER] [--continue] [--app]    the command to use an account, or for the owner a window
      install --on NAME    put this app on another Mac over SSH, or update it there    install    check this Mac's own install and repair it
      update --check [--all]    update [--on NAME|--all]    a new version: what is there, and installing it when the owner clicks    update status
      uninstall    remove the app from this Mac. Only a person can, at a Terminal window
    """
    static func help(_ verb: String?) -> String? { ["can": CanCommand.help, "guide": Guide.help, "blocked": BlockedCommand.help, "open": OpenCommand.help, "install": installHelp, "update": updateHelp, "uninstall": removeHelp][verb ?? ""] }
    /// Nil when it is one of the helper's commands.
    static func answer(_ argv: [String]) throws -> Answer? {
        if let saver = try AwakeSaver.answer(argv) { return saver }
        if let links = try LinksCommand.answer(argv) { return links }
        // This program starting itself again. Nothing before it, so no one's words can turn a question into it.
        if argv.starts(with: ["can", "--probe"]) { CanProbe.main(Array(argv.dropFirst(2))) }
        if argv == ["install", "--login-item"] { print(InstallCommand.loginItem()); exit(0) }      // the installer asking, see deploy.sh
        if let guide = try SetupGuideText.answer(argv) { return guide }
        if argv == ["uninstall", "--check"] { exit(RemoveCommand.check()) }                       // the remover asking, see uninstall.sh
        if argv == ["uninstall", "--settings"] { exit(RemoveCommand.clearSettings()) }
        // The verb is the first word that is not an option's value: --reason can is not a request for can.
        guard let o = try? Options(argv), let verb = o.peek, ["can", "guide", "blocked", "open", "install", "update", "uninstall"].contains(verb) else { return nil }
        switch verb {
        case "can": return try CanCommand.answer(o)
        case "guide": return try Guide.answer(o)
        case "install": exit(try InstallCommand.run(argv))      // it has said everything itself
        case "uninstall": try RemoveCommand.run(argv)       // does not come back when it goes ahead
            return Answer(req: "r_uninstall", text: "Nothing was removed.")
        case "update": return try UpdateCommand.answer(o)
        case "open": return try OpenCommand.answer(argv)
        default: return try BlockedCommand.answer(o)
        }
    }
}
