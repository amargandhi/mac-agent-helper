import Foundation
import HelperCore

/// A model named in a line of text.
struct ModelMention: Sendable, Equatable {
    var id: String                        // as the catalogue spells it, or a family such as "opus" when no version is given
    var said: String
    var exact: Bool                       // false: only a family, which means whichever is newest
    var range: NSRange
}
enum ModelState: Equatable { case current, older(newer: String), known([StaleItem]), unknown }

/// Finds model names, and says how old they are from the catalogue. No list of models is kept here.
struct ModelNames {
    let catalogue: Catalogue, today: Day
    /// The newest version of each family, by id. A price title is never used: it is outside text.
    private var newest: [String: (name: ModelName, id: String)] = [:], major: [String: Int] = [:]
    private let facts: [StaleItem], odd: [String]      // ids no pattern below would find, such as o3 and whisper-1
    private static let ids = try! NSRegularExpression(pattern: #"(?<![\w./-])(?:claude-(?:[a-z0-9]+[-.])*[a-z0-9]+|gpt-\d+(?:\.\d+)?o?(?:-[a-z0-9]+)*|gemini-[a-z0-9.]+(?:-[a-z0-9.]+)*[a-z0-9])(?![\w/])(\[1m\])?"#)
    private static let names = try! NSRegularExpression(pattern: #"(?<![\w-])(?:(?:Claude )?(Opus|Sonnet|Haiku|Fable|Mythos)(?: (\d(?:\.\d+)?)(?![\d]))?|GPT[- ](\d+(?:\.\d+)?)(?:[ -](Astra|Sol|Luna|Terra|Codex|Pro|Mini|Nano))?|Gemini(?: (\d+(?:\.\d+)?))? (Neon|Carbon|Hydrogen|Argon|Helium|Flash-Lite|Flash|Pro)|(Astra|Sol|Luna|Terra|Neon))(?![\w-])"#)

    init(_ c: Catalogue, today: Day) {
        catalogue = c; self.today = today
        facts = c.stale.filter { $0.off != true && ($0.kind == .model || $0.scope?.subject == .model && [.removed, .retiring, .redirected].contains($0.scope?.effect)) }
        odd = Set(facts.flatMap(\.match) + c.models.map(\.id)).filter { id in !id.contains("*") && !["claude-", "gpt-", "gemini-"].contains(where: id.hasPrefix) }.sorted { $0.count > $1.count }
        for m in c.models { guard let p = ModelName(m.id) else { continue }
            let k = p.maker + "/" + p.family; if newest[k].map({ $0.name.isOlder(than: p) }) ?? true { newest[k] = (p, m.id.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "-"))) }
            major[p.maker] = max(major[p.maker] ?? 0, p.version.first ?? 0)
        }
    }

    func find(_ line: String) -> [ModelMention] {
        let low = line.lowercased()
        guard ["claude", "gpt", "gemini", "opus", "sonnet", "haiku", "fable", "mythos", "astra", "sol", "luna", "terra", "neon"].contains(where: low.contains) || odd.contains(where: low.contains) else { return [] }
        let ns = line as NSString, all = NSRange(location: 0, length: ns.length); var out: [ModelMention] = []
        for m in Self.ids.matches(in: line, range: all) {
            let said = ns.substring(with: m.range), id = said.replacingOccurrences(of: "[1m]", with: "")
            // claude-code, claude-api and the like are products, not models.
            if id.hasPrefix("claude-"), !["opus", "sonnet", "haiku", "fable", "mythos", "instant"].contains(where: id.contains), id.hasPrefix("claude-code") || !id.contains(where: \.isNumber) { continue }
            if id.hasPrefix("gemini-"), !id.contains(where: \.isNumber), !id.contains("helium") { continue }
            out.append(ModelMention(id: id, said: said, exact: id.contains(where: \.isNumber) || id.contains("helium"), range: m.range))
        }
        for m in Self.names.matches(in: line, range: all) where !out.contains(where: { NSIntersectionRange($0.range, m.range).length > 0 }) {
            func g(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
            let said = ns.substring(with: m.range), id: String, exact: Bool
            if let f = g(1)?.lowercased() { exact = g(2) != nil; id = exact ? "claude-\(f)-\(g(2)!.replacingOccurrences(of: ".", with: "-"))" : f }
            else if let v = g(3) { exact = true; id = "gpt-\(v)" + (g(4).map { "-" + $0.lowercased() } ?? "") }
            else if let f = g(6)?.lowercased() { exact = g(5) != nil || f == "helium"; id = exact ? "gemini-" + (g(5).map { $0 + "-" } ?? "") + f : f }
            else { exact = false; id = g(7)!.lowercased() }
            out.append(ModelMention(id: id, said: said, exact: exact, range: m.range))
        }
        // A short id is only a model where it is written as one: in code, in quotes, or on its own.
        for id in odd where low.contains(id) {
            var from = 0
            while from < ns.length {
                let r = ns.range(of: id, options: .caseInsensitive, range: NSRange(location: from, length: ns.length - from)); guard r.location != NSNotFound else { break }; from = r.location + r.length
                func at(_ i: Int) -> String { i < 0 || i >= ns.length ? "" : ns.substring(with: NSRange(location: i, length: 1)) }
                let a = at(r.location - 1), b = at(from), marks = ["", "`", "\"", "'"]
                let marked = marks.contains(a) && marks.contains(b) || ["--model ", "-m ", "--model="].contains { ns.substring(to: r.location).hasSuffix($0) } && [" ", ""].contains(b)
                if marked || id.contains("-") && [" ", "(", ","].contains(a) && [" ", ")", ",", "."].contains(b), !out.contains(where: { NSIntersectionRange($0.range, r).length > 0 }) { out.append(ModelMention(id: id, said: ns.substring(with: r), exact: true, range: r)) }
            }
        }
        return out.sorted { $0.range.location < $1.range.location }
    }

    /// `product`: where the model is used, if that is known. What is true there comes first.
    func state(_ id: String, in product: ToolProduct? = nil) -> ModelState {
        let id = id.lowercased().replacingOccurrences(of: "[1m]", with: "")
        let said = facts.filter { $0.covers(id) }
        if !said.isEmpty {
            func rank(_ s: StaleItem) -> Int { (s.shipped ? 0 : 100) + (s.scope?.product == product && product != nil ? 0 : 10) + (s.gone(on: today) ? 0 : 1) }
            let all = said.sorted { (rank($0), $0.id) < (rank($1), $1.id) }
            return .known(product != nil && all[0].scope?.product == product ? [all[0]] : Array(all.prefix(2)))
        }
        let known = catalogue.model(id) != nil || catalogue.models.contains { $0.id.hasPrefix(id + "-") }      // "GPT-6.2" on its own means the whole line
        guard known, let p = ModelName(id) else { return .unknown }
        if let n = newest[p.maker + "/" + p.family], p.isOlder(than: n.name) { return .older(newer: n.id) }
        if p.maker == "gpt", let top = newest.filter({ $0.key.hasPrefix("gpt/") }).max(by: { $0.value.name == $1.value.name || !$0.value.name.isOlder(than: $1.value.name) && !$1.value.name.isOlder(than: $0.value.name) ? $0.key < $1.key : $0.value.name.isOlder(than: $1.value.name) }) {
            // Another family with a lower first number belongs to an older generation.
            if (p.version.first ?? 0) < (major["gpt"] ?? 0) || newest["gpt/" + p.family] == nil && p.isOlder(than: top.value.name) { return .older(newer: top.value.id) }
        }
        return .current
    }
    /// A name such as "opus" that the tool turns into whichever model it likes.
    func isAlias(_ family: String) -> Bool { newest.keys.contains { $0.hasSuffix("/" + family) } }
}

/// Who does which job, from one line of a rules file.
struct RoleClaim: Sendable { var role: String, models: [String], banned: Bool, project: String, root: String, path: String, line: Int }
enum Roles {
    private static let jobs: [(String, [String])] = [
        ("Planning", ["plan"]), ("Settling disputes", ["judge", "dispute", "referee", "escalat"]), ("Reviewing", ["review", "second opinion"]),
        ("Writing code", ["writing code", "write code", "writes code", "implement", "do the work", "does the work", "coding", "hard packets"]), ("Design", ["design"]), ("Research", ["research"])
    ]
    private static let not = ["not in use", "never", "do not use", "don't use", "not use", "no longer use", "avoid"]
    static func claims(_ line: String, _ names: ModelNames, project: String, root: String, path: String, line n: Int) -> [RoleClaim] {
        guard line.count <= 500 else { return [] }      // a long paragraph tells a story; it does not hand out jobs
        var out: [RoleClaim] = [], carried = false
        for part in clauses(line) {
            let found = names.find(part); guard !found.isEmpty else { continue }
            let low = part.lowercased(), models = found.map(\.id).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            if not.contains(where: low.contains) || carried { carried = carried || part.contains(":"); out.append(.init(role: "", models: models, banned: true, project: project, root: root, path: path, line: n)); continue }
            let ui = low.contains("ui ") || low.contains("visual")
            // "Second opinions on plans" is a review, not planning.
            if low.contains("second opinion") { out.append(.init(role: "Reviewing", models: models, banned: false, project: project, root: root, path: path, line: n)); continue }
            for (job, words) in jobs where words.contains(where: low.contains) { out.append(.init(role: ui && job != "Design" ? job + " the UI" : job, models: models, banned: false, project: project, root: root, path: path, line: n)) }
        }
        return out
    }
    /// "| Planning | Claude Fable | notes |" gives a job in its first cell and a model in its second. Other lines stay as they are.
    static func row(_ l: String) -> String {
        guard l.hasPrefix("|") else { return l }; let c = l.split(separator: "|", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }
        return c.count > 1 && !c[0].allSatisfy({ "-: ".contains($0) }) ? c[0] + ": " + c[1] : ""
    }
    static func clauses(_ s: String) -> [String] {
        var t = s; for (a, b) in [(". ", "\n"), ("; ", "\n"), (", never ", "\nnever "), (", not ", "\nnever ")] { t = t.replacingOccurrences(of: a, with: b) }
        return t.components(separatedBy: "\n")
    }
}
