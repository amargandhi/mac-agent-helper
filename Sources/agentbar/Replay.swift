import Foundation
import HelperCore
import ReplayKit

let replayHelp = """
MacAgentHelper replay [this|MAC/RUN] [--metric tokens|spend|branches] [--output FILE.gif|FILE.png] [--format gif|png] [--no-mascot] [--json]
MacAgentHelper replay --account NAME [--window week|5h] [--range 24h|7d|30d] [--output FILE] [--format gif|png] [--no-mascot] [--json]
  Makes a small moving picture of past work, to show the user in your reply. No ID: the chat you are in.
  Other chats: MacAgentHelper runs --all-macs lists their IDs.
  tokens: tokens over time, sub-agents apart. spend: the estimated API price. branches: which sub-agents ran, and when.
  --account: how much of one limit was used, with each reset. The week unless you say 5h.
To show it, put the line that starts with ![ in your reply, on a line of its own and not in a code block. With --json it is data.markdown.
  T3 Code shows it there. If your app does not show local pictures, give the user the path in data.path.
  In Finder, the space bar plays it. Use --format png for a still picture.
Use --no-mascot to hide the character. Every picture says Mac Agent Helper at the bottom. The picture names no chat, project, account, person or Mac, and has no path or word of a chat.
It is made on this Mac and sent nowhere.
Without --output it goes to a new private temporary folder, which macOS empties later. An existing file is never replaced.
If the answer says that some numbers are missing, tell the user. The price is an estimate, not a bill.
"""

/// `MacAgentHelper replay`: asks the questions any agent may ask, and draws the answer in this process. The helper has no command by this name.
struct ReplayCommand {
    enum Subject: Equatable { case chat(String), limit(account: String, window: String, seconds: Double) }
    var subject: Subject, metric: ReplayMetric, format: ReplayFormat, output: URL?, showsMascot: Bool

    typealias Write = (ReplayCard, URL, ReplayFormat) throws -> Void
    /// nil: another command.
    static func answer(_ argv: [String], environment: [String: String] = ProcessInfo.processInfo.environment, now: Date = Date(),
                       here: String = FileManager.default.currentDirectoryPath, temporary: URL = FileManager.default.temporaryDirectory,
                       send: @escaping (Request, TimeInterval) throws -> Answer = { try Transport().send($0, timeout: $1) },
                       write: Write = { try ReplayFile.write($0, to: $1, format: $2) }) throws -> Answer? {
        guard var o = try? Options(argv), o.peek == "replay" else { return nil }
        _ = o.pop(); _ = try o.flag("json"); let id = o.take("id") ?? "local"
        guard safeID(id) else { throw badRequestID() }
        let caller = callerFrom(environment), asked: Self
        do { asked = try Self(&o, chat: caller.run, here: here) } catch var f as Failure where f.fix == "Run MacAgentHelper --help." { f.fix = "Run MacAgentHelper replay --help."; throw f }
        var drawn = try asked.card(Asking(caller: caller, now: now, send: send)); drawn.card.showsMascot = asked.showsMascot
        let file = try asked.save(drawn.card, temporary: temporary, write: write)
        return asked.answer(id, drawn, file)
    }

    init(_ o: inout Options, chat: String?, here: String) throws {
        let word = o.pop(), account = o.take("account"), window = o.take("window"), range = o.take("range"), named = o.take("metric")
        showsMascot = try !o.flag("no-mascot")
        if let named, ReplayMetric(rawValue: named) == nil { throw usage("Unknown --metric.", "Choose tokens, spend or branches. For a limit: MacAgentHelper replay --account NAME") }
        metric = named.flatMap(ReplayMetric.init) ?? (account == nil ? .tokens : .usage)
        if let account {
            guard word == nil, metric == .usage else { throw usage("--account shows a limit, not a chat.", "MacAgentHelper replay --account NAME") }
            let window = window ?? "week"; guard window == Text.safe(window, max: 60), window != "true" else { throw usage("Unknown --window.", "Choose week or 5h.") }
            let spans = ["24h": 86_400.0, "7d": 604_800, "30d": 2_592_000]
            guard let seconds = spans[range ?? (window == "5h" ? "24h" : "7d")] else { throw usage("Unknown --range.", "Choose 24h, 7d or 30d.") }
            subject = .limit(account: account, window: window, seconds: seconds)
        } else {
            guard metric != .usage else { throw usage("A limit belongs to one account.", "Add --account NAME. MacAgentHelper show limits lists them.") }
            guard window == nil, range == nil else { throw usage("--window and --range go with --account.", "MacAgentHelper replay --account NAME --range 7d") }
            if let word, word != "this" {
                guard word == Text.safe(word, max: 200), !word.hasPrefix("/"), !word.hasSuffix("/") else { throw usage("That is not the ID of a chat.", "MacAgentHelper runs --all-macs lists them.") }
                subject = .chat(word)
            } else {
                guard let chat, chat == Text.safe(chat, max: 200) else { throw usage("It is not known which chat you are in.", "Name one: MacAgentHelper replay MAC/RUN. MacAgentHelper runs --all-macs lists them.") }
                subject = .chat(chat)
            }
        }
        let kinds = ReplayFormat.allCases.map(\.rawValue), wanted = o.take("format")
        if let wanted, !kinds.contains(wanted) { throw usage("Unknown --format.", "Choose gif or png.") }
        if let to = o.take("output") {
            // A line break in a path would end the line that shows the picture.
            guard !to.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else { throw usage("That path cannot be used.") }
            let path = (to as NSString).expandingTildeInPath, url = URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: here, isDirectory: true)).standardizedFileURL, kind = url.pathExtension.lowercased()
            guard kinds.contains(kind), wanted == nil || wanted == kind else { throw usage(wanted == nil ? "The file needs a name that ends in .gif or .png." : "--format and the end of the file name differ.", "MacAgentHelper replay --output replay.gif") }
            format = ReplayFormat(rawValue: kind)!; output = url; try Self.checkFree(url)
        } else { format = wanted.flatMap(ReplayFormat.init) ?? .gif; output = nil }
        try o.finish()
    }

    // MARK: Asking
    struct Asking {
        /// The recording has no chats and no past readings, so it is not even opened.
        static let noRecording = URL(fileURLWithPath: "/dev/null")
        var caller: Caller, now: Date, send: (Request, TimeInterval) throws -> Answer
        /// What was asked for, or why it is not known. A recording has no chats, so a helper that is away is said with its own exit code.
        func callAsFunction<T: Decodable>(_ t: T.Type, _ verb: String, _ args: Arguments) throws -> T {
            var lost: Failure?
            let a = Command(request: Request(verb: verb, args: args, caller: caller), json: true, requireLive: false).run(facts: Self.noRecording, send: { r, s in
                do { let a = try send(r, s); if let e = a.error, e.code == .appDown || e.code == .sandboxed { lost = e }; return a } catch let f as Failure { if f.code != .unconfirmed { lost = f }; throw f }
            })
            if var f = lost ?? a.error {
                if f.code == .usage, f.message.hasPrefix("There is no command called") { throw ReplayCommand.old }
                f.message = f.message + " No replay was made."; if f.code == .sandboxed || f.code == .appDown, f.fix == nil { f.fix = "Open Mac Agent Helper and check access." }; throw f
            }
            guard let d = a.data, let found = try? Wire.decode(T.self, from: d) else { throw Failure(.failed, "The helper gave no usable answer. No replay was made.", fix: "Install the same version of MacAgentHelper and Mac Agent Helper.", retry: "safe") }
            return found
        }
    }
    static let old = Failure(.notMet, "The helper on this Mac is older and cannot say that. No replay was made.", fix: "MacAgentHelper update --check says which Mac is behind.")

    struct Drawn { var card: ReplayCard, isOpen = false, lastRead: Date? = nil }
    func card(_ ask: Asking) throws -> Drawn {
        do {
            switch subject {
            case .chat(let id): return try chat(id, ask)
            case .limit(let account, let window, let seconds): return try limit(account, window, seconds, ask)
            }
        } catch let e as ReplayError { throw Self.failure(e) }
    }

    private func chat(_ id: String, _ ask: Asking) throws -> Drawn {
        // Two are asked for, so that a bare ID that is on two Macs is not taken for one of them.
        let page = try ask(RunFactPage.self, "run-facts", ["runs": .array([.string(id)]), "branch": true, "subagents": true, "limit": 2])
        guard let fact = page.runs.first else { throw Failure(.notFound, "That chat is not known here, or not counted yet. No replay was made.", fix: "MacAgentHelper runs --all-macs lists the IDs. A chat that just began is counted within minutes.") }
        guard page.runs.count == 1 else { throw Failure(.ambiguous, "That chat ran on more than one Mac. No replay was made.", fix: "Name the Mac: MacAgentHelper replay MAC/RUN. MacAgentHelper runs --all-macs lists them.") }
        if metric == .branches {
            guard let b = page.branch else { throw Self.old }
            guard b.nodes.count > 1 else { throw Failure(.notMet, "No sub-agents are known of that chat. No replay was made.", fix: "Leave out --metric branches to show its tokens.") }
        }
        let line = metric == .branches ? nil : try ask(RunLine.self, "run-line", ["id": .string(fact.id)])
        return Drawn(card: try ReplayCard.task(fact, line: line, branch: page.branch, metric: metric), isOpen: fact.stop == .open)
    }

    private func limit(_ account: String, _ window: String, _ seconds: Double, _ ask: Asking) throws -> Drawn {
        // The periods have the account's ID and say when each one began. The name that was typed goes no further than this question.
        let page = try ask(LimitPeriodsPage.self, "limit-periods", ["account": .string(account), "weeks": .number(seconds / 604_800)]), mine = page.periods.filter { $0.window == window }
        guard let id = mine.first?.account else {
            let others = Set(page.periods.map(\.window)).sorted().prefix(6).map { quoted($0) }
            throw Failure(.notMet, "No readings of that limit are saved for that time. No replay was made.", fix: others.isEmpty ? "Try --range 30d. MacAgentHelper limits --periods lists what is saved." : "Choose --window \(others.joined(separator: ", ")).")
        }
        let iso = ISO8601DateFormatter(), name = "usage/\(id)/\(window)"
        let all = try ask([Series].self, "series", ["names": .array([.string(name)]), "from": .string(iso.string(from: ask.now.addingTimeInterval(-seconds))), "to": .string(iso.string(from: ask.now))])
        guard let read = all.first(where: { $0.id == name }) else { throw ReplayError.noData }
        return Drawn(card: try Self.card(read, began: mine.map(\.from)), lastRead: read.points.last { $0.value != nil }?.at)
    }
    /// Only what was read. A gap stays a gap, and a reset is one the helper noted and the readings show.
    static func card(_ read: Series, began: [Date]) throws -> ReplayCard {
        var points = read.points.filter { $0.value.map(\.isFinite) ?? true }
        guard let from = points.first(where: { $0.value != nil })?.at, let to = points.last(where: { $0.value != nil })?.at, to > from else { throw ReplayError.noData }
        for g in read.gaps ?? [] where g.to > from && g.from < to && !points.contains(where: { $0.at > g.from && $0.at < g.to }) { points.append(.init(at: g.from.addingTimeInterval(g.to.timeIntervalSince(g.from) / 2), value: nil)) }
        points = points.filter { $0.at >= from && $0.at <= to }.sorted { $0.at < $1.at }
        var resets = began.filter { $0 > from }.sorted()[...], last: Double?
        let samples = points.map { p -> ReplayCard.Sample in
            var isReset = false
            if let v = p.value {
                while let r = resets.first, r <= p.at { resets.removeFirst(); if let last, v < last { isReset = true } }
                last = v
            }
            return .init(seconds: p.at.timeIntervalSince(from), used: p.value.map { min(100, max(0, $0)) }, reset: isReset)
        }
        return try ReplayCard(metric: .usage, samples: samples, partial: samples.contains { $0.used == nil }, duration: to.timeIntervalSince(from))
    }

    // MARK: The file
    /// Also true of a link that leads nowhere: writing to it would make a file somewhere else.
    private static func isThere(_ url: URL) -> Bool { var s = stat(); return lstat(url.path, &s) == 0 }
    private static func checkFree(_ url: URL) throws {
        guard !isThere(url) else { throw failure(.fileExists) }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &isFolder), isFolder.boolValue else { throw Failure(.notMet, "The folder for that file is not there. No replay was made.", fix: "Choose a folder that exists, or leave out --output.") }
    }
    func save(_ card: ReplayCard, temporary: URL, write: Write) throws -> (url: URL, bytes: Int) {
        var folder: URL?, url = output
        if url == nil {
            // A new folder that only this user can open, also where the temporary folder is shared.
            var name = Array(temporary.appending(path: "agenthelper-replay-XXXXXXXX").path.utf8CString)
            guard mkdtemp(&name) != nil else { throw Failure(.failed, "No temporary folder could be made. No replay was made.", fix: "Name a file: MacAgentHelper replay --output FILE.gif") }
            let made = URL(fileURLWithPath: String(decoding: name.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self), isDirectory: true)
            folder = made; url = made.appending(path: "replay-\(metric.rawValue).\(format.rawValue)")
        }
        let file = url!
        do {
            try write(card, file, format)
            // Read back before anybody is told that it is there.
            let start = LocalFiles.start(of: file, most: 7) ?? Data(), mark: [UInt8] = format == .gif ? Array("GIF8".utf8) : [0x89, 0x50, 0x4E, 0x47]
            guard start.starts(with: mark), let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else { throw ReplayError.encodingFailed }
            return (file, size)
        } catch {
            if let folder { unlink(file.path); rmdir(folder.path) }      // both were made here a moment ago
            switch error { case let e as ReplayError: throw Self.failure(e); case let e as Failure: throw e; default: throw Failure(.failed, "The replay could not be saved.", fix: "Check that the folder can be written to and has room, or name another with --output.") }
        }
    }
    static func failure(_ e: ReplayError) -> Failure {
        switch e {
        case .noData: Failure(.notMet, "There are not enough numbers to draw that. No replay was made.", fix: "Choose another chat or --metric. MacAgentHelper replay --help has them.")
        case .invalidData: Failure(.failed, "The numbers do not fit together. No replay was made.", fix: "Try again later, or choose another --metric.")
        case .fileExists: Failure(.notMet, "There is already something with that name. Nothing was replaced.", fix: "Choose another name, or leave out --output.")
        case .tooLarge: Failure(.failed, "That is too much for one picture. No replay was made.", fix: "Try --format png, or another --metric.")
        case .renderFailed, .encodingFailed: Failure(.failed, "The picture could not be drawn or saved. No replay was made.", fix: "Try --format png.")
        }
    }

    // MARK: Showing it
    /// The line that shows the picture where local pictures are shown. In angle brackets a path may have spaces and brackets.
    static func markdown(_ path: String, _ metric: ReplayMetric) -> String {
        let about = switch metric { case .tokens: "Tokens over time"; case .spend: "Estimated API price over time"; case .branches: "Sub-agents over time"; case .usage: "Limit used over time" }
        let plain = path.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "/._-+".utf8.contains($0) }
        return "![\(about)](" + (plain ? path : "<" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "<", with: "\\<").replacingOccurrences(of: ">", with: "\\>") + ">") + ")"
    }
    func answer(_ id: String, _ drawn: Drawn, _ file: (url: URL, bytes: Int)) -> Answer {
        let card = drawn.card, path = file.url.path, line = Self.markdown(path, metric)
        var lines = ["To show the replay, put this line in your reply, on its own and not in a code block:", line, "If your app does not show local pictures, give the user this path: \(path)"]
        let known = [card.totalTokens.map { UsageWords.tokens($0) + " tokens" }, card.estimatedUSD.map { UsageWords.money($0) + " at API prices, an estimate and not a bill" }].compactMap(\.self)
        if !known.isEmpty { lines.append((card.partial ? "At least " : "In all ") + known.joined(separator: ", ") + ".") }
        if card.partial { lines.append("Some numbers are missing. Tell the user.") }
        if drawn.isOpen { lines.append("That chat has no recorded end, so its numbers may still grow.") }
        if let at = drawn.lastRead { lines.append("Last reading: \(ISO8601DateFormatter().string(from: at)).") }
        var data: [String: JSONValue] = ["path": .string(path), "markdown": .string(line), "metric": .string(metric.rawValue), "format": .string(format.rawValue), "bytes": .number(Double(file.bytes)), "partial": .bool(card.partial), "temporary": .bool(output == nil)]
        data["tokens"] = card.totalTokens.map { .number(Double($0)) }; data["estimated_usd"] = card.estimatedUSD.map { .number($0) }
        if case .chat = subject { data["open"] = .bool(drawn.isOpen) }
        data["last_read_at"] = drawn.lastRead.map { .string(ISO8601DateFormatter().string(from: $0)) }
        return Answer(req: id, outcome: card.partial ? .partial : .complete, text: lines.joined(separator: "\n"), data: .object(data))
    }
}
