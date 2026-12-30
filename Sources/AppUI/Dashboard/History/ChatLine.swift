import Foundation
import HelperCore

/// One chat as the table shows it. Everything is words already, so scrolling only lays them out.
struct ChatLine: Equatable, Identifiable, Sendable {
    enum Mark: Int, Sendable { case bad, asks, live, open, used, plain, unknown }      // live: an agent is on it now. used: all of the allowance, which is no fault
    /// What a row leaves empty, because the row above it says the same.
    enum Cell: Sendable { case project, app, model, result }
    var macID: String?
    var id: String, isSub: Bool, isHere: Bool
    var provider: Provider, brands: ChatBrands, title: String, isUntitled: Bool, project: String?
    /// A row that stands for several chats, which began with the same words within an hour. `isInFold`: one of them, listed under it.
    var fold: [String] = [], isInFold = false
    /// Somebody gave it this name. In a group of alike chats it is never shortened.
    var isNamed = false
    /// In a group of alike chats: what tells it from the others, because what they share is in the row above. nil: its whole title does.
    var part: String?
    /// In a list under another row: the cells that would only say what that row says.
    var same: Set<Cell> = []
    /// Not a chat: so many more stand under the row above, and a click shows them.
    var rest = 0
    /// `result`: one word for the column. `reason`: exactly how it ended, and whether only the agent said so.
    var mark: Mark, result: String, reason: String
    var account: String, model: String, short: String, effort: String, strength: String, app: String, version: String, mac: String, tokens: String, when: String
    /// Only the time, under the name of its day.
    var clock: String
    /// The same account words on two lines, for a narrow column: "Team A", "and Team B".
    var accountTop: String, accountUnder: String
    var projectName: String { project ?? "" }
    /// It ended with a question for the person, and has no word from them yet.
    var isAsking: Bool { mark == .asks }
    // For sorting.
    var date: Date, count: Int
    fileprivate(set) var hay: String

    /// The names the person gave, which a chat itself does not hold.
    struct Names: Sendable, Equatable { var accounts: [String: String] = [:], macs: [String: String] = [:], me = ""
        /// The chats an agent is on at this moment.
        var working: Set<String> = []
        /// The chats whose name a person gave.
        var named: Set<String> = [] }

    init(_ f: RunFact, title t: String?, names: Names, now: Date) {
        id = f.id; isSub = f.parent != nil; isNamed = names.named.contains(f.run); isHere = f.mac == names.me; provider = f.provider; brands = .init(app: f.app ?? f.appWord.map { Self.from($0, tool: f.provider.rawValue) }, provider: f.provider, model: f.models.first?.id ?? f.chosenModel); project = f.project.map { Text.safe($0, max: 60) }
        // One without a name is called by its app and the time it began, and never by its project: that has a column of its own.
        let t = Text.safe(t ?? "", max: 160); isUntitled = t.isEmpty || t == "Untitled" || f.parent != nil && (t == "Sub-agent" || t.hasPrefix("Sub-agent of ")); title = !isUntitled ? t : f.parent != nil ? ChatWords.sub((f.models.first?.id ?? f.chosenModel).map { Self.short(Text.safe($0, max: 40)) }) : Self.untitled(f)
        if names.working.contains(f.id) { (result, mark) = (say("Dash.working"), .live); reason = result } else { (result, mark) = Self.result(f); reason = Self.reason(f) }
        account = Self.account(f, names); (accountTop, accountUnder) = Self.accountLines(f, names); let m = f.models.first.map { Text.safe($0.id, max: 40) } ?? f.chosenModel.map { Text.safe($0, max: 40) }
        model = m.map { f.models.count > 1 ? ChatWords.more($0, f.models.count - 1) : $0 } ?? ChatWords.notKnown; strength = f.effort.map { Text.safe($0, max: 20) } ?? ""; effort = strength.isEmpty ? "" : DashWords.effortOf(strength)
        short = m.map { f.models.count > 1 ? ChatWords.more(Self.short($0), f.models.count - 1) : Self.short($0) } ?? ChatWords.notKnown
        app = Self.app(f); version = (f.appVersion ?? f.toolVersion).map { Text.safe($0, max: 24) } ?? ""
        macID = f.mac; mac = f.mac.map { names.macs[$0] ?? Text.safe($0, max: 24) } ?? ChatWords.notKnown
        count = f.tokens?.total ?? -1; tokens = f.tokens.map { Figures.tokens($0.total) } ?? ChatWords.notKnown
        date = f.lastRequest ?? f.ended ?? f.started ?? .distantPast; when = date == .distantPast ? ChatWords.notKnown : Self.when(date, now); clock = date == .distantPast ? ChatWords.dash : PanelWords.clock(date)
        hay = SearchText.folded("\(title) \(project ?? "")")
    }
    /// Several alike as one. It has what they share, and what they come to.
    init(folding all: [ChatLine]) {
        self = all[0]; fold = all.map(\.id); id = "fold/" + all[all.count - 1].id
        func same<T: Equatable>(_ k: KeyPath<ChatLine, T>) -> Bool { all.allSatisfy { $0[keyPath: k] == all[0][keyPath: k] } }
        // Their first words, as far as they go together.
        if !isUntitled, !same(\.title) {
            if let s = Self.shared(all) { title = s.trimmingCharacters(in: .whitespaces) + "…" }
        }
        // What broke or waits for the person is still seen on the one row.
        if let x = all.first(where: { $0.mark == .bad }) ?? all.first(where: { $0.mark == .asks }) { mark = x.mark; result = x.result; reason = x.reason } else if !same(\.result) { mark = .unknown; result = ""; reason = "" } else if !same(\.reason) { reason = result }
        if !same(\.model) { model = ChatWords.notKnown; short = model; strength = ""; effort = "" }; if !same(\.macID) { macID = nil; mac = "" }; if !same(\.account) { account = ""; accountTop = ""; accountUnder = "" }
        count = all.contains { $0.count >= 0 } ? all.reduce(0) { $0 + max(0, $1.count) } : -1; tokens = count < 0 ? ChatWords.notKnown : Figures.tokens(count)
    }
    /// The last row of a long list under another one.
    static func rest(_ n: Int, under p: ChatLine) -> ChatLine {
        var l = p; l.id = "more/" + p.id; l.rest = n; l.title = say("Chats.more", n); l.part = nil; l.fold = []; l.isInFold = true; l.isNamed = false; l.isUntitled = true; l.mark = .unknown; l.result = ""; l.reason = ""; l.tokens = ""; l.clock = ""; l.when = ""; l.same = [.project, .app, .model, .result]; return l
    }
    /// What stands under a row: the first few, each without what the row itself says already, and then how many more there are.
    static let most = 8
    static func under(_ p: ChatLine, _ all: [ChatLine], isWhole: Bool) -> [ChatLine] {
        let few = isWhole || all.count <= most + 1 ? all : Array(all.prefix(most))
        let out = few.map { l -> ChatLine in var l = l; if l.project == p.project { l.same.insert(.project) }; if l.app == p.app { l.same.insert(.app) }; if l.short == p.short, l.strength == p.strength { l.same.insert(.model) }
            // What broke or waits for the person is said on its own row too.
            if l.mark == p.mark, l.result == p.result, ![.bad, .asks].contains(l.mark) { l.same.insert(.result) }; return l }
        return few.count == all.count ? out : out + [rest(all.count - few.count, under: p)]
    }
    static func untitled(_ f: RunFact) -> String { (f.started ?? f.lastRequest).map { say("Chats.untitled", app(f), PanelWords.clock($0)) } ?? app(f) }
    /// What all of these titles begin with, in whole words. nil: too little to be of any use. A name somebody gave has no part in it.
    static func shared(_ all: [ChatLine]) -> String? {
        let t = all.filter { !$0.isNamed && !$0.isUntitled }.map { Array($0.title) }; guard t.count >= 2, let a = t.first else { return nil }
        var n = 0; while n < a.count, t.allSatisfy({ $0.count > n && $0[n] == a[n] }) { n += 1 }
        // Never in the middle of a word. Chinese and Japanese have none that could be cut.
        while n > 0, t.contains(where: { $0.count > n && isPart($0[n]) }), isPart(a[n - 1]) { n -= 1 }
        let s = String(a.prefix(n)), words = s.split(whereSeparator: \.isWhitespace).count; return words >= 2 || words == 1 && s.contains { $0.isLetter && !isPart($0) } && s.count >= 4 ? s : nil
    }
    private static func isPart(_ c: Character) -> Bool { c.isNumber || c.isLetter && c.unicodeScalars.first!.value < 0x2E80 }
    /// How much all of these end with, in whole words. 0: nothing, or nothing would be left of one of them.
    static func sharedEnd(_ t: [String]) -> Int {
        let t = Set(t).map { Array($0.reversed()) }; guard t.count >= 2, let a = t.first else { return 0 }
        var n = 0; while n < a.count, t.allSatisfy({ $0.count > n && $0[n] == a[n] }) { n += 1 }
        func cuts(_ n: Int) -> Bool { t.contains { $0.count > n && isPart($0[n]) } && isPart(a[n - 1]) }
        // Something has to stay of each.
        while n > 0, cuts(n) || t.contains(where: { !$0.dropFirst(n).contains { $0.isLetter || $0.isNumber } }) { n -= 1 }
        return a.prefix(n).contains(where: \.isLetter) ? n : 0
    }
    /// Alike chats in one list, each by what differs in it, beginning with a capital. Where nothing does, by its time and its Mac.
    static func telling(_ all: [ChatLine]) -> [ChatLine] {
        guard let s = shared(all) else { return all }
        let end = sharedEnd(all.filter { !$0.isNamed && !$0.isUntitled && $0.title.hasPrefix(s) }.map { String($0.title.dropFirst(s.count)).trimmingCharacters(in: .whitespaces) })
        let out = all.map { l -> ChatLine in
            guard !l.isNamed, !l.isUntitled, l.title.hasPrefix(s) else { return l }; var l = l, r = String(l.title.dropFirst(s.count)).trimmingCharacters(in: .whitespaces)
            if end > 0, r.count > end { r = String(r.dropLast(end)); while let c = r.last, ",.:;–—·•，。：；、".contains(c) || c.isWhitespace { r.removeLast() } }
            // Only what stands between two parts of a sentence. A sign belongs to what follows it.
            while let c = r.first, ",.:;–—·•，。：；、".contains(c) || c.isWhitespace { r.removeFirst() }
            // "3 with the new titles" says nothing without the word before it: "Take 3 with the new titles".
            if let c = r.first, !c.isLetter, let w = s.split(whereSeparator: \.isWhitespace).last, w.last?.isLetter == true { r = "\(w) \(r)" }
            l.part = r.isEmpty ? PanelWords.join([l.clock, l.mac]) : r.prefix(1).uppercased() + r.dropFirst(); return l
        }
        // Two titles that are not the same never become the same.
        let by = Dictionary(grouping: out.filter { $0.part != nil }) { $0.part! }.filter { Set($0.value.map(\.title)).count > 1 }
        return by.isEmpty ? out : out.map { var l = $0; if let p = l.part, by[p] != nil { l.part = nil }; return l }
    }
    /// The time while it is near, then only the day: the column stays narrow, and the details have both.
    static func when(_ d: Date, _ now: Date) -> String {
        now.timeIntervalSince(d) < 6 * 86400 ? PanelWords.when(d, now: now) : d.formatted(Date.FormatStyle(locale: Figures.locale).day().month(.abbreviated).year(Calendar.current.isDate(d, equalTo: now, toGranularity: .year) ? .omitted : .defaultDigits))
    }
    /// One of a few words, so that a column of them can be read at a glance. What the agent said counts only when the chat finished: a stop is the tool's own record and is said first.
    static func result(_ f: RunFact) -> (String, Mark) {
        let stopped = say("Chats.result.stopped"), failed = say("Chats.result.failed")
        switch f.stop {
        case .limit: return (stopped, .used)
        case .error: return (failed, .bad)
        default:
            switch f.claim { case "failed": return (failed, .bad); case "needs-owner": return (ChatWords.askedForYou, .asks); case "done": return (ChatWords.done, .plain); default: break }
            return f.stop == .unknown ? (ChatWords.stop(.unknown), .unknown) : f.stop == .finished ? (ChatWords.done, .plain) : (stopped, .open)
        }
    }
    /// Exactly how it ended, for the details and under the pointer.
    static func reason(_ f: RunFact) -> String {
        switch f.stop { case .limit, .error: ChatWords.stop(f.stop); default: switch f.claim { case "failed": ChatWords.reportedFailed; case "needs-owner": ChatWords.askedForYou; case "done": ChatWords.reportedDone; default: ChatWords.stop(f.stop) } }
    }
    /// Every account that is known, the most used first. `whole`: false when a part of the chat has none. nil when nothing more than one account, or none, was said.
    static func accounts(_ f: RunFact, _ n: Names) -> (names: [String], whole: Bool)? {
        guard let all = f.accounts, case let known = all.filter({ !$0.id.isEmpty }), !known.isEmpty else { return nil }
        return (known.map { n.accounts[$0.id] ?? Text.safe($0.id, max: 40) }, known.count == all.count)
    }
    /// `short`: for a column, where a third account is only counted.
    static func account(_ f: RunFact, _ n: Names, short: Bool = true) -> String {
        if let (names, whole) = accounts(f, n) { let s = short && names.count > 2 ? ChatWords.more(names[0], names.count - 1) : PanelWords.list(names); return whole ? s : ChatWords.partly(s) }
        if f.accountProof == .mixed { return ChatWords.twoAccounts }
        return f.accountProof == .unknown ? ChatWords.notKnown : f.account.map { n.accounts[$0] ?? Text.safe($0, max: 40) } ?? ChatWords.notKnown
    }
    private static func accountLines(_ f: RunFact, _ n: Names) -> (String, String) {
        guard let (names, whole) = accounts(f, n), names.count > 1 else { return (account(f, n), "") }
        return (whole ? names[0] : ChatWords.partly(names[0]), names.count == 2 ? ChatWords.and(names[1]) : ChatWords.andMore(names.count - 1))
    }
    /// "claude-opus-5-5" is "Opus 5.5" and "gpt-6.3-astra" is "GPT-6.3 Astra". A name of another shape stays as it is.
    static func short(_ id: String) -> String {
        var p = id.split(separator: "-").map(String.init); guard p.count > 1, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }) else { return id }
        if p[0] == "claude" { p.removeFirst() }; if let l = p.last, l.count == 8, Int(l) != nil { p.removeLast() }
        var out: [String] = []; let isPart = { (s: String) in s.count <= 2 && Int(s) != nil }
        for x in p { if isPart(x), let l = out.last, isPart(l) { out[out.count - 1] = "\(l).\(x)" } else { out.append(x) } }
        guard !out.isEmpty else { return id }
        let words = out.map { w in w.count <= 3 && w.allSatisfy(\.isLetter) && w.lowercased() != "pro" ? w.uppercased() : w.prefix(1).uppercased() + w.dropFirst() }
        return words[0] == "GPT" && words.count > 1 ? "GPT-" + words.dropFirst().joined(separator: " ") : words.joined(separator: " ")
    }
    static func app(_ f: RunFact) -> String { f.app.map { Text.safe($0, max: 30) } ?? f.appWord.map { from($0, tool: f.provider.rawValue) } ?? ChatWords.notKnown }
    /// The tool's own word for how it was started, as a person would say it. A word this app does not know is shown as it is.
    static func from(_ s: String, tool: String) -> String {
        guard !s.isEmpty else { return ChatWords.notKnown }
        let word = tool == "codex" && ["cli", "exec"].contains(s.lowercased()) ? "codex-cli" : s
        return Brand.app(word)?.title ?? Text.safe(s, max: 30)
    }
}

/// Finds, sorts and unfolds. No drawing and nothing shared, so ten thousand can be done away from the main thread.
struct ChatRows: Sendable {
    /// The chats of one day, or the ones an agent is on now, with what they come to.
    struct Day: Equatable, Identifiable, Sendable { var id: Date, title: String, note: String, rows: [ChatLine] }
    enum Key: Sendable { case when, title, result, account, model, app, mac, tokens, project }
    var search = "", key = Key.when, isUp = false
    var children: [String: [ChatLine]] = [:]
    /// Which folds are open. nil: nothing is folded.
    var folds: Set<String>?
    /// The rows under which all of a long list stands, and not only its first few.
    var whole: Set<String> = []
    /// Every chat of the question is here, so the oldest day is a whole one.
    var isWhole = true

    /// "Today", "Yesterday", then the day itself. The same in every list that has days.
    static func dayTitle(now: Date, _ c: Calendar = .current) -> (Date) -> String {
        let f = DateFormatter(); f.locale = Figures.locale; f.calendar = c; f.timeZone = c.timeZone; f.dateStyle = .medium; f.timeStyle = .none; f.doesRelativeDateFormatting = true
        let style = Date.FormatStyle(locale: Figures.locale, calendar: c, timeZone: c.timeZone), today = c.startOfDay(for: now)
        return { d in
            guard d != .distantPast else { return ChatWords.notKnown }; let n = c.dateComponents([.day], from: d, to: today).day ?? 9
            return n < 2 ? f.string(from: d) : d.formatted(c.isDate(d, equalTo: now, toGranularity: .year) || n < 300 ? style.weekday(.abbreviated).day().month(.abbreviated) : style.day().month(.abbreviated).year())
        }
    }
    /// Newest first or oldest first, a day under its name. Any other order has no days.
    func days(_ all: [ChatLine], now: Date, _ c: Calendar = .current) -> [Day] {
        guard key == .when else { return [] }
        let plain = { var r = self; r.children = [:]; return r }()(all), live = plain.filter { $0.mark == .live }, rest = live.isEmpty ? plain : plain.filter { $0.mark != .live }
        let title = Self.dayTitle(now: now, c)
        func sum(_ l: [ChatLine]) -> String { let t = l.reduce(0) { $0 + max(0, $1.count) }; return PanelWords.join([ChatWords.chats(l.count), t > 0 ? PanelWords.tokens(t) : nil]) }
        func under(_ l: [ChatLine]) -> [ChatLine] { let l = folded(l); return children.isEmpty ? l : l.flatMap(withChildren) }
        var out: [Day] = [], i = 0
        if !live.isEmpty { out.append(.init(id: .distantFuture, title: say("Chats.workingNow"), note: sum(live), rows: under(live))) }
        while i < rest.count {
            let d = rest[i].date == .distantPast ? .distantPast : c.startOfDay(for: rest[i].date), next = d == .distantPast ? .distantPast : c.date(byAdding: .day, value: 1, to: d) ?? .distantFuture
            var j = i; while j < rest.count, d == .distantPast ? rest[j].date == d : rest[j].date >= d && rest[j].date < next { j += 1 }
            let l = Array(rest[i..<max(j, i + 1)]); i = max(j, i + 1); out.append(.init(id: d, title: title(d), note: isWhole || i < rest.count ? sum(l) : "", rows: under(l)))
        }
        return out
    }
    /// Three chats or more with the same project, app and first words, one within an hour of the next, are one row.
    func folded(_ l: [ChatLine]) -> [ChatLine] {
        guard let folds else { return l }
        var piles: [[Int]] = [], open: [String: Int] = [:]
        for (i, x) in l.enumerated() {
            guard x.mark != .live, let words = Self.opening(x) else { continue }
            let k = "\(x.project ?? "")\u{1}\(x.app)\u{1}\(words)"
            if let p = open[k], abs(l[piles[p].last!].date.timeIntervalSince(x.date)) <= 3600 { piles[p].append(i) } else { open[k] = piles.count; piles.append([i]) }
        }
        var first: [Int: [Int]] = [:], inside: Set<Int> = []
        for p in piles where p.count >= 3 { first[p[0]] = p; inside.formUnion(p) }
        if first.isEmpty { return l }
        return l.indices.flatMap { i -> [ChatLine] in
            guard let p = first[i] else { return inside.contains(i) ? [] : [l[i]] }
            let all = p.map { l[$0] }, head = ChatLine(folding: all); return folds.contains(head.id) ? [head] + ChatLine.under(head, ChatLine.telling(all).map { var x = $0; x.isInFold = true; return x }, isWhole: whole.contains(head.id)) : [head]
        }
    }
    private func withChildren(_ l: ChatLine) -> [ChatLine] { children[l.id].map { [l] + ChatLine.under(l, $0, isWhole: whole.contains(l.id)) } ?? [l] }
    /// The first words of its title. nil: too few to say that two are alike.
    static func opening(_ x: ChatLine) -> String? {
        if x.isUntitled { return nil }
        // "Take 1" and "Take 2" begin alike. A language without spaces has no words to count.
        let t = SearchText.folded(x.title), w = t.split(whereSeparator: \.isWhitespace).filter { !$0.contains(where: \.isNumber) }; return w.count >= 3 ? w.prefix(4).joined(separator: " ") : t.count >= 8 ? String(t.prefix(10)) : nil
    }
    func callAsFunction(_ all: [ChatLine]) -> [ChatLine] {
        let q = SearchText.folded(search.trimmingCharacters(in: .whitespaces)), found = q.isEmpty ? all : all.filter { $0.hay.contains(q) }
        func by<T: Comparable>(_ v: (ChatLine) -> T) -> [ChatLine] { found.sorted { a, b in let x = v(a), y = v(b); return x == y ? a.date > b.date : isUp ? x < y : x > y } }
        let sorted = switch key {
        case .when: found.sorted { isUp ? $0.date < $1.date : $0.date > $1.date }
        case .title: found.sorted { a, b in let o = a.title.localizedStandardCompare(b.title); return o == .orderedSame ? a.date > b.date : o == (isUp ? .orderedAscending : .orderedDescending) }       // the system's own order, in any language
        case .result: by { $0.mark.rawValue }; case .account: by(\.account); case .model: by(\.model); case .app: by(\.app); case .mac: by(\.mac); case .tokens: by(\.count); case .project: by { $0.project ?? "\u{FFFF}" }
        }
        return children.isEmpty ? sorted : sorted.flatMap(withChildren)
    }
}
