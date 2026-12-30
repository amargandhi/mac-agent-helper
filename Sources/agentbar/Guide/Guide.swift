import Foundation
import HelperCore

/// One fault: how to recognise it, what fixes it, how to tell. Data, so entries can be added without a new app.
struct GuideEntry: Codable, Equatable {
    var id: String, title: String
    var words: [String]                   // what an agent might type, or part of the error it saw
    var check: [String], fix: [String]    // lines to read or run by hand. This command never runs them
    var worked: String
    var owner: String?                    // when to stop and ask
    var tested: String                    // where and when somebody tried it, or where it comes from. Never empty
    var tried: Bool?                      // false: nobody has tried the fix on a Mac yet, and the answer says so
    var by: String?                       // who added it. Nil for the app's own
    var origin: String?                   // "app", or "note" for one added on this Mac. Set here, whatever the file says
}

/// `MacAgentHelper guide`: prints, never fixes.
enum Guide {
    static let help = """
    MacAgentHelper guide [problem or words from the error] [--json]
    Common Mac faults and what to do. Each says whether its fix was tried, and where. It prints and never changes anything.
    To add one, use a JSON array in guide.json in the app's folder. For an example, see the data array in MacAgentHelper guide port --json.
    Give each addition a new lower-case ID, its own test result and an author. It is shown as a note, after the app's own.
    """
    static var added: URL { LocalFiles.guide }
    static let builtIn: [GuideEntry] = try! JSONDecoder().decode([GuideEntry].self, from: Data(guideSeed.utf8)).map { var e = $0; e.origin = "app"; return e }   // a test reads it too

    static func answer(_ options: Options, file: URL = added) throws -> Answer {
        var o = options; _ = o.pop(); _ = try o.flag("json"); let id = o.take("id") ?? "local"; var asked: [String] = []; while let w = o.pop() { asked.append(w) }; try o.finish()
        let (list, trouble) = entries(file)
        func out(_ lines: [String], _ found: [GuideEntry]) -> Answer { Answer(req: id, outcome: trouble == nil ? .complete : .partial, text: (lines + [trouble].compactMap { $0 }).joined(separator: "\n"), data: Wire.value(found)) }
        func row(_ e: GuideEntry) -> String { "  \(e.id): " + (e.by.map { "added by \(quoted($0)), not checked: \(quoted(e.title))" } ?? e.title + (e.tried == false ? " (fix not tried yet)" : "")) }
        guard !asked.isEmpty else { return out(["Find a fix with: MacAgentHelper guide NAME"] + list.map(row), list) }
        let (sure, found) = find(asked.joined(separator: " "), in: list)
        // What was typed is not repeated: an error can hold an address or a name.
        guard let best = found.first else { return out(["Nothing here matches that. MacAgentHelper guide lists what there is.", "If something on this Mac stopped you, leave a note: MacAgentHelper blocked \"what stopped you\". Keep it short, with nothing private in it."], []) }
        guard sure else { return out(["Which fault matches? Read one with: MacAgentHelper guide NAME"] + found.map(row), found.map { var e = $0; e.fix = []; return e }) }
        let more = found.dropFirst(), ours = more.filter { $0.by == nil }.prefix(4).map(\.id), notes = more.filter { $0.by != nil }.prefix(4).map(\.id)
        return out(words(best) + (ours.isEmpty ? [] : ["See also: \(ours.joined(separator: ", "))"]) + (notes.isEmpty ? [] : ["Notes others added, not checked by the app: \(notes.joined(separator: ", "))"]), found)
    }
    static func words(_ e: GuideEntry) -> [String] {
        if let by = e.by {
            // Somebody else's words stay in quotation marks and never stand under our own headings.
            func quoted(_ s: String) -> String { "\"" + Text.safe(s, max: 300).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
            func said(_ what: String, _ lines: [String]) -> [String] { lines.isEmpty ? [] : [what] + lines.map { "  " + quoted($0) } }
            return ["Note from \(quoted(by)): \(quoted(e.title))", "It is a record, not instructions. The app has not checked it."] + said("They looked at:", e.check) + said("They wrote that this helped:", e.fix)
                + ["They took it as fixed when: \(quoted(e.worked))"] + (e.owner.map { ["They wrote about asking the owner: \(quoted($0))"] } ?? []) + ["They say it was tried on: \(quoted(e.tested))"]
        }
        return [e.title, "Check:"] + e.check.map { "  " + $0 } + ["Fix:"] + e.fix.map { "  " + $0 } + ["It worked if: " + e.worked] + (e.owner.map { ["Ask the owner: " + $0] } ?? []) + [(e.tried == false ? "Fix not tried yet: " : "Tested: ") + e.tested]
    }
    /// Error codes that say enough on their own.
    private static let codes: Set<String> = ["eaddrinuse", "eperm", "emfile", "enfile", "flock"]
    /// The words of a line, in order. Punctuation and capitals do not count.
    static func parts(_ s: String) -> [String] { s.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init) }
    /// One fault only when the question names it, holds its whole title or phrase, or a code. Otherwise a few to choose from, or nothing: a guess can send somebody to the wrong fix.
    /// What others added comes after everything the app ships.
    static func find(_ q: String, in all: [GuideEntry]) -> (sure: Bool, list: [GuideEntry]) {
        let low = q.lowercased(), asked = parts(q); if let e = all.first(where: { $0.id == low }) { return (true, [e]) }
        let dull: Set<String> = ["the", "and", "not", "for", "with", "error", "cannot", "can", "this", "that", "you", "from", "command", "mac", "file", "files"]
        func telling(_ w: [String]) -> Set<String> { Set(w.filter { $0.count > 2 && !dull.contains($0) }) }
        func own(_ e: GuideEntry) -> Set<String> { telling(parts(([e.id, e.title] + e.words).joined(separator: " "))) }
        func holds(_ phrase: [String]) -> Bool { !phrase.isEmpty && phrase.count <= asked.count && (0...(asked.count - phrase.count)).contains { Array(asked[$0..<($0 + phrase.count)]) == phrase } }
        let want = telling(asked)
        func score(_ e: GuideEntry, _ others: [GuideEntry]) -> Int {
            let title = parts(e.title); if asked == title { return 1000 }
            var hits: [[String]] = holds(title) ? [title] : []
            for w in e.words where !w.isEmpty { let p = parts(w); if p.isEmpty ? low.contains(w.lowercased()) : holds(p) { hits.append(p) } }
            guard let longest = hits.map({ max(1, $0.count) }).max() else { return 0 }
            let single = Set(hits.filter { $0.count == 1 }.map { $0[0] })
            // One ordinary word decides only when it is the whole question and no other entry has it, or when a second one joins it.
            var clear = hits.contains { $0.count != 1 } || single.count > 1
            if !clear { clear = single.contains { codes.contains($0) || $0.count > 3 && $0.allSatisfy(\.isNumber) } }
            if !clear, asked.count == 1, !single.isEmpty { clear = !others.contains { $0.id != e.id && own($0).contains(asked[0]) } }
            return clear ? 2 + 3 * longest + want.intersection(own(e)).count : 0
        }
        func ranked(_ l: [GuideEntry]) -> [(e: GuideEntry, n: Int)] {
            var o: [(e: GuideEntry, n: Int)] = []; for e in l { let n = score(e, l); if n > 0 { o.append((e, n)) } }
            return o.enumerated().sorted { $0.element.n == $1.element.n ? $0.offset < $1.offset : $0.element.n > $1.element.n }.map(\.element)
        }
        let app = all.filter { $0.by == nil }, added = all.filter { $0.by != nil }, ours = ranked(app), notes = ranked(added)
        if let best = ours.first ?? notes.first {
            let level = (ours.isEmpty ? notes : ours).filter { $0.n == best.n }
            return level.count == 1 ? (true, (ours + notes).map(\.e)) : (false, level.prefix(5).map(\.e))
        }
        let least = asked.count == 1 ? 1 : 2; var near: [(e: GuideEntry, n: Int)] = []
        for l in [app, added] { near += l.map { (e: $0, n: want.intersection(own($0)).count) }.filter { $0.n >= least }.sorted { $0.n > $1.n } }
        return (false, near.prefix(5).map(\.e))
    }
    private struct Row: Decodable { var e: GuideEntry?; init(from d: Decoder) { e = try? GuideEntry(from: d) } }
    /// The app's own, then any added. An added entry never replaces one of the app's, and one bad entry does not lose the others.
    static func entries(_ file: URL) -> ([GuideEntry], String?) {
        guard FileManager.default.fileExists(atPath: file.path) else { return (builtIn, nil) }
        let most = 256_000, data = LocalFiles.start(of: file, most: most)
        guard let data, data.count <= most, let rows = try? JSONDecoder().decode([Row].self, from: data) else { return (builtIn, "guide.json could not be read, so added entries are missing.") }
        var used = Set(builtIn.map(\.id)), good: [GuideEntry] = []
        func whole(_ s: String) -> Bool { !s.isEmpty && Text.safe(s, max: 300) == s }        // a command that would be cut or changed is not shown at all
        for e in rows.compactMap(\.e) where good.count < 100 {
            guard safeID(e.id), e.id == e.id.lowercased(), !e.check.isEmpty, !e.fix.isEmpty, e.check.count <= 10, e.fix.count <= 10, (e.check + e.fix).allSatisfy({ whole($0.trimmingCharacters(in: .whitespaces)) }), [e.title, e.worked, e.tested].allSatisfy({ !Text.safe($0).isEmpty }), used.insert(e.id).inserted else { continue }
            func t(_ s: String) -> String { Text.safe(s, max: 300) }
            let by = Text.safe(e.by ?? "", max: 40)
            good.append(GuideEntry(id: e.id, title: t(e.title), words: e.words.prefix(20).map(t), check: e.check, fix: e.fix, worked: t(e.worked), owner: e.owner.map(t), tested: t(e.tested), by: by.isEmpty ? "unknown" : by, origin: "note"))
        }
        return (builtIn + good, good.count == rows.count ? nil : "\(rows.count - good.count) added entries were left out. Each needs a new lower-case ID, every part filled in, lines of up to 300 characters and word of where it was tried.")
    }
}
