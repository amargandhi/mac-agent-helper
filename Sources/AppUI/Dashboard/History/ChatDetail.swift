import Foundation
import HelperCore

/// One chat with everything known about it, in words. What is not known is said to be, and nothing is guessed from today.
struct ChatDetail: Equatable {
    struct Fact: Equatable, Identifiable { var id: String, value: String }
    struct Sub: Equatable, Identifiable { var id: String, brands: ChatBrands, title: String, under: String, tokens: String, isBad: Bool }
    struct Limit: Equatable, Identifiable {
        var id: String { "\(account)/\(window)" }
        var account: String, window: String, name: String, before: Double?, after: Double?, words: String, wasReset: Bool
    }
    /// What the app itself can do with a chat: bring its app forward, or give the command that carries on with it.
    struct Way: Equatable { var app: String?, pid: Int32?, bundle: String?, resume: String? }
    var id: String, run: String, provider: Provider, brands: ChatBrands, title: String, under: String, isUntitled: Bool
    var result: String, mark: ChatLine.Mark, about: [String], isHere: Bool, macTitle: String
    var account: String, isAccountKnown: Bool, accountNote: String?, accountID: String?
    var project: String?, when: String, facts: [Fact]
    var limits: [Limit], limitNotes: [String]
    var work: [Fact], cost: String?
    var macID: String?, load: [Fact], loadNote: String
    /// The whole id of the chat that started it.
    var starter: String? { parent.map { "\(macID ?? "unknown")/\($0)" } }
    var saved: String, isSaved: Bool, way: Way
    var parent: String?, subs: [Sub] = [], tokens: Int, seconds: Double?

    init(_ f: RunFact, title: String?, names: ChatLine.Names, subs s: [RunFact]?, called: [String: String] = [:], live: [AgentRun], accounts: [AccountUsage], copies: HistoryReport?, now: Date) {
        func when(_ d: Date) -> String { PanelWords.when(d, now: now) }
        let l = ChatLine(f, title: title, names: names, now: now)
        id = f.id; run = f.run; provider = f.provider; brands = l.brands; self.title = l.title; isUntitled = l.isUntitled; under = PanelWords.join([l.isUntitled && f.parent == nil ? nil : l.project, l.mac, l.date == .distantPast ? l.when : when(l.date)]); result = l.reason; mark = l.mark; isHere = l.isHere; macTitle = l.mac; macID = f.mac; parent = f.parent; tokens = f.tokens?.total ?? 0
        about = [f.stop == .finished && f.claim != nil ? nil : ChatWords.stopLong(f.stop), PanelWords.sentence(ChatWords.said(f.claim) ?? (f.stop == .limit || f.stop == .error ? nil : ChatWords.noReport))].compactMap(\.self)

        // The account, and its limits before and after. The change belongs to the account and never to this chat alone.
        account = ChatLine.account(f, names, short: false); accountID = f.account; isAccountKnown = f.accountProof != .unknown && f.accountProof != .mixed && f.account != nil
        accountNote = switch f.accountProof { case _ where ChatLine.accounts(f, names)?.whole == false: ChatWords.restUnknown; case .mixed: ChatWords.mixed(ChatLine.accounts(f, names)?.names.count ?? 2); case .unknown: ChatWords.accountUnknown; case .stated: ChatWords.accountStated; case .folder: ChatWords.accountFolder; case .session: nil }
        let many = Set(f.limits.map(\.account)).count > 1
        func name(_ x: RunLimit) -> String {
            let w = accounts.first { $0.id == x.account }?.limits.value?.first { $0.id == x.window }?.words ?? (x.window == "5h" ? DashWords.fiveHours : x.window == "week" ? DashWords.week : Text.safe(x.window, max: 24)), t = x.window == "5h" || w == DashWords.fiveHours ? ChatWords.fiveHourLimit : say("ChatDetail.limit", w)
            return many ? "\(names.accounts[x.account] ?? Text.safe(x.account, max: 30)): \(t)" : t
        }
        limits = f.limits.filter { $0.before != nil || $0.after != nil }.sorted { ($0.account, $0.window == "5h" ? "" : $0.window) < ($1.account, $1.window == "5h" ? "" : $1.window) }.map { x in
            let n = name(x), a = x.before.map(PanelWords.percent), b = x.after.map(PanelWords.percent), isReset = x.reset == true
            return Limit(account: x.account, window: x.window, name: n, before: x.before, after: x.after, words: isReset ? say("Chat.limitWasReset", n) : a != nil && b != nil ? ChatWords.limitWent(n, a!, b!) : a != nil ? ChatWords.limitBefore(n, a!) : ChatWords.limitAfter(n, b!), wasReset: isReset)
        }
        limitNotes = limits.isEmpty ? [ChatWords.noLimits] : { let o = f.limits.map(\.others); return [ChatWords.others(o.contains(nil) ? nil : o.compactMap(\.self).max(), many: many)] }()

        // The work itself.
        func add(_ n: String, _ v: String?) -> Fact? { v.map { .init(id: n, value: $0) } }
        let span = f.started.flatMap { s in (f.ended ?? f.lastRequest).map { max(0, $0.timeIntervalSince(s)) } }; seconds = span
        let models = f.models.prefix(3).map { ChatLine.short(Text.safe($0.id, max: 40)) }.joined(separator: ", "), asked = f.chosenModel.map { ChatLine.short(Text.safe($0, max: 40)) }, product = f.provider == .claude ? "Claude Code" : f.provider == .codex ? "Codex" : f.provider.title
        project = l.project; self.when = l.date == .distantPast ? l.when : when(l.date)
        // What people look for, each in a word or two. The rest is one click away.
        facts = [add(ChatWords.model, l.model == ChatWords.notKnown ? l.model : PanelWords.join([l.short, l.strength])), add(ChatWords.app, l.app), add(ChatWords.mac, l.mac),
                 add(ChatWords.length, span.map(PanelWords.span)), add(ChatWords.prompts, f.ownerPrompts.map { $0.formatted() })].compactMap(\.self)
        work = [add(ChatWords.model, models.isEmpty ? asked ?? ChatWords.notKnown : models), models.isEmpty || asked == nil || f.models.contains { $0.id == asked } ? nil : add(DashWords.askedModel, asked), 
                add(ChatWords.app, PanelWords.join([l.app, f.appVersion.map { Text.safe($0, max: 24) }])), add(say("ChatDetail.version", product), f.toolVersion.map { Text.safe($0, max: 24) } ?? ChatWords.notKnown),
                add(ChatWords.tokens, f.tokens.map { "\(Figures.tokens($0.total)) (\(ChatWords.tokenParts($0)))" } ?? ChatWords.tokensNotKnown + "."), add(ChatWords.filesChanged, f.tools?.filesChanged.map { ChatWords.files($0, f.tools?.linesAdded, f.tools?.linesRemoved) }), add(ChatWords.tools, f.tools.map { ChatWords.toolsUsed($0.used, $0.failed) } ?? ChatWords.notKnown)].compactMap(\.self)
        cost = f.usd.map { f.usdPartial == true ? ChatWords.costAtLeast(Figures.dollars($0)) : ChatWords.cost(Figures.dollars($0)) }

        // The whole Mac meanwhile.
        if let m = f.load {
            load = [add(ChatWords.processorAverage, m.cpuAverage.map(DashWords.percent)), add(ChatWords.processorMost, m.cpuMost.map(DashWords.percent)), add(ChatWords.pressure, m.pressureMost.map(DashWords.percent)), add(ChatWords.swap, m.swapMostBytes.map { DashWords.rate($0 / 1e6) }), add(ChatWords.heat, m.heatMost.map { DashWords.heats[min(3, max(0, Int($0.rounded())))] }),
                    add(ChatWords.agentsMost, m.agentsMost.map { $0.formatted() }), add(ChatWords.noRoom, m.noRoomSeconds.map { $0 < 60 ? say("Chat.noRoom.never") : PanelWords.span($0) }), add(ChatWords.power, m.power.map { Text.safe($0, max: 20).capitalized }), add(ChatWords.network, m.network.map { Text.safe($0, max: 20) })].compactMap(\.self)
            loadNote = load.isEmpty ? ChatWords.noLoad : PanelWords.sentence(ChatWords.load, m.covered.flatMap { $0 < 0.95 ? ChatWords.covered(DashWords.share($0)) : nil })!
        } else { load = []; loadNote = ChatWords.noLoad }

        isSaved = f.saved == true
        saved = f.saved.map { yes in
            guard yes else { return copies?.on == true && l.isHere ? ChatWords.notSavedYet : ChatWords.notSavedOne }; guard l.isHere, let c = copies?.lastChecked else { return say("ChatDetail.saved") }
            return PanelWords.sentence(ChatWords.copyChecked(when(c)), (f.lastRequest ?? .distantPast) > c ? ChatWords.laterNotSaved : nil)!
        } ?? (copies?.on == false && l.isHere ? ChatWords.notSaved + "." : ChatWords.savedUnknown)

        // An agent at work now is only this chat when nothing else fits: same tool and project, and the only one.
        let same = l.isHere && f.stop == .open ? live.filter { $0.tool == f.provider.rawValue && $0.project == f.project && f.project != nil } : [], uuid = f.run.range(of: #"^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$"#, options: .regularExpression) != nil
        way = Way(app: l.isHere ? l.app : nil, pid: same.count == 1 ? same[0].pid : nil, bundle: l.isHere ? Self.bundle(l.app) : nil, resume: l.isHere && uuid && f.parent == nil && same.isEmpty ? f.provider == .claude ? "claude --resume \(f.run)" : f.provider == .codex ? "codex resume \(f.run)" : nil : nil)
        self.subs = (s ?? []).filter { $0.id != f.id }.map { x in let y = ChatLine(x, title: called[x.run], names: names, now: now); return Sub(id: x.id, brands: y.brands, title: y.isUntitled ? PanelWords.join([y.short, y.strength]) : y.title, under: PanelWords.join([y.result, y.isUntitled ? nil : y.short]), tokens: y.count < 0 ? ChatWords.dash : y.tokens, isBad: y.mark == .bad) }
    }
    /// The makers' own apps, by the name the helper gives them.
    static func bundle(_ app: String) -> String? {
        switch app { case "T3 Code": "com.t3tools.t3code"; case "Claude app": "com.anthropic.claudefordesktop"; case "Codex app": "com.openai.codex"; case "Antigravity": "com.google.antigravity"; case let a where a.hasSuffix("VS Code"): "com.microsoft.VSCode"; default: nil }
    }
}
/// Several chats at once: what they come to, where the most went, and what can be done with all of them.
struct ChatGroup: Equatable {
    var ids: [String], title: String, tokens: String, facts: [ChatDetail.Fact], projects: Set<String?>, largest: [ChatLine]
    init(_ f: [RunFact], title t: (RunFact) -> String?, names: ChatLine.Names, now: Date) {
        ids = f.map(\.id); title = ChatWords.chosen(f.count); projects = Set(f.map(\.project))
        let known = f.compactMap(\.tokens), bad = f.count { ChatLine.result($0).1 == .bad }, usd = f.compactMap(\.usd); tokens = known.isEmpty ? ChatWords.dash : Figures.tokens(known.reduce(0) { $0 + $1.total })
        let partial = usd.count < f.count || f.contains { $0.usdPartial == true }
        facts = [known.count < f.count ? .init(id: ChatWords.tokensNotKnown, value: Figures.number(f.count - known.count)) : nil, bad > 0 ? .init(id: say("ChatDetail.stoppedOrFailed"), value: Figures.number(bad)) : nil, usd.isEmpty ? nil : .init(id: DashWords.estimate, value: ChatWords.estimate(usd.reduce(0, +), partial: partial))].compactMap(\.self)
        largest = ChatLine.telling(f.sorted { ($0.tokens?.total ?? -1) > ($1.tokens?.total ?? -1) }.prefix(6).map { ChatLine($0, title: t($0), names: names, now: now) })
    }
}
extension PanelWords {
    /// Whole sentences one after another, without the ones that are missing.
    static func sentence(_ s: String?...) -> String? { let a = s.compactMap(\.self); return a.isEmpty ? nil : a.joined(separator: " ") }
}
