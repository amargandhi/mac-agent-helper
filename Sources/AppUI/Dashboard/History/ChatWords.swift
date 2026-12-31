import Foundation
import HelperCore

/// The words of History, Reviews and the history line. On screen a run is a chat, and a copy of one is a saved chat.
enum ChatWords {
    static func chats(_ n: Int) -> String { DashWords.chats(n) }
    static func subagents(_ n: Int) -> String { say("Count.subagents", n) }

    // MARK: Saving
    static func saved(_ time: String) -> String { say("Chat.saved", time) }
    static let notSaved = say("Chat.notSaved"), notSavedDetail = say("Chat.notSavedDetail")
    /// Saving is off because the first set-up was left before Finish.
    static let offSetupLeft = say("Saving.offSetupLeft")
    /// The first save runs, and so many chats are saved so far.
    static func firstUnderway(_ n: Int) -> String { say("Saving.firstUnderway", n) }
    static let nothingSaved = say("Chat.nothingSaved"), savingPaused = say("Chat.savingPaused"), savingNow = say("Chat.savingNow"), noFolder = say("Chat.noFolder"), partSaved = say("Chat.partSaved"), waiting = say("Chat.waiting"), moving = say("Chat.moving"), savingUnknown = say("Chat.savingUnknown")
    static let saveNow = say("Chat.saveNow"), chooseFolder = say("Chat.chooseFolder"), details = say("Chat.details"), detailsHelp = say("Chat.detailsHelp")
    static func to(_ place: String) -> String { say("Chat.to", place) }
    static func also(_ kinds: [String]) -> String { say("Chat.also", PanelWords.list(kinds)) }
    static func missing(_ n: Int) -> String { say("Chat.missing", n) }

    // MARK: Filters
    static func span(_ s: ChatSpan) -> String { switch s { case .day: say("Chat.span.day"); case .week: say("Chat.span.week"); case .month: say("Chat.span.month"); case .quarter: say("Chat.span.quarter"); case .year: say("Chat.span.year") } }
    static func field(_ f: ChatField) -> String { switch f { case .account: say("Chat.field.account"); case .model: say("Chat.field.model"); case .app: say("Chat.field.app"); case .project: say("Chat.field.project"); case .mac: say("Chat.field.mac"); case .stop: say("Chat.field.stop") } }
    static func any(_ f: ChatField) -> String { switch f { case .account: say("Chat.any.account"); case .model: say("Chat.any.model"); case .app: say("Chat.any.app"); case .project: say("Chat.any.project"); case .mac: say("Chat.any.mac"); case .stop: say("Chat.any.stop") } }
    static func unknown(_ f: ChatField) -> String { switch f { case .account: say("Chat.unknown.account"); case .model: say("Chat.unknown.model"); case .app: say("Chat.unknown.app"); case .project: say("Chat.unknown.project"); case .mac: say("Chat.unknown.mac"); default: say("Chat.unknown.other") } }
    /// The kind stays in front, so a name nobody remembers still says what it is.
    static func chosen(_ f: ChatField, _ title: String) -> String { title.hasPrefix(field(f)) ? title : "\(field(f)): \(title)" }
    static let clear = say("Chat.clear")
    static func choice(_ title: String, _ n: Int) -> String { "\(title)  (\(Figures.number(n)))" }

    // MARK: Results
    static func stop(_ s: RunStop) -> String { switch s { case .finished: say("Chat.stop.finished"); case .limit: say("Chat.stop.limit"); case .error: say("Chat.stop.error"); case .interrupted: say("Chat.stop.interrupted"); case .open: say("Chat.stop.open"); case .unknown: say("Chat.stop.unknown") } }
    static let reportedDone = say("Chat.reportedDone"), reportedFailed = say("Chat.reportedFailed"), askedForYou = say("Chat.askedForYou")
    static func stopLong(_ s: RunStop) -> String {
        switch s {
        case .finished: say("Chat.stopLong.finished")
        case .limit: say("Chat.stopLong.limit")
        case .error: say("Chat.stopLong.error")
        case .interrupted: say("Chat.stopLong.interrupted")
        case .open: say("Chat.stopLong.open")
        case .unknown: say("Chat.stopLong.unknown")
        }
    }
    static func said(_ claim: String?) -> String? { switch claim { case "done": say("Chat.said.done"); case "failed": say("Chat.said.failed"); case "needs-owner": say("Chat.said.needs-owner"); default: nil } }
    static let noReport = say("Chat.noReport")

    // MARK: The table
    static let chat = say("Chat.chat"), mac = say("Chat.mac"), tokens = say("Chat.tokens"), when = say("Chat.when"), result = say("Chat.result"), account = say("Chat.account"), model = say("Chat.model"), app = say("Chat.app")
    static func sub(_ model: String?) -> String { model.map { say("Chat.sub", $0) } ?? "Sub-agent" }
    static let missingHelp = say("Chat.missingHelp")
    static let twoAccounts = say("Chat.twoAccounts"), notKnown = say("Chat.notKnown"), tokensNotKnown = say("Chat.tokensNotKnown")
    /// Not known, where a column needs only a sign for it.
    static let dash = "–"
    static func known(_ tokens: Int) -> String { say("Chat.known", Figures.tokens(tokens)) }
    static func more(_ a: String, _ n: Int) -> String { "\(a) +\(Figures.number(n))" }
    static func loading(_ n: Int, _ of: Int) -> String { say("Chat.loading", of, Figures.number(n)) }
    static func onlyFirst(_ n: Int) -> String { say("Chat.onlyFirst", n) }
    static func notCounted(_ n: Int) -> String { say("Chat.notCounted", n) }
    static let failed = say("Chat.failed")
    static let none = say("Chat.none")
    static let noneWith = say("Chat.noneWith")
    static func noTitle(_ q: String) -> String { say("Chat.noTitle", PanelWords.quote(q)) }
    static let first = say("Chat.first"), firstDetail = say("Chat.firstDetail")
    static func macBehind(_ mac: String, _ to: String?) -> String { to.map { say("Chat.macBehind", mac, $0) } ?? say("Chat.macBehind.hasSentNoChats", mac) }
    static func macPartly(_ mac: String) -> String { say("Chat.macPartly", mac) }
    static func accountsPartly(_ known: String) -> String { say("Chat.accountsPartly", known) }
    static let showSub = say("Chat.showSub"), hideSub = say("Chat.hideSub")

    // MARK: Search
    static func scope(_ s: ChatScope) -> String { switch s { case .titles: say("Chat.scope.titles"); case .messages: say("Chat.scope.messages"); case .saved: say("Chat.scope.saved") } }
    static let search = say("Chat.search")
    static func pressReturn(_ s: ChatScope) -> String { s == .messages ? say("Chat.pressReturn") : say("Chat.pressReturn.pressReturnToLook") }
    static func pressReturnDetail(_ s: ChatScope) -> String { s == .messages ? say("Chat.pressReturnDetail") : say("Chat.pressReturnDetail.itFindsAChat") }

    // MARK: Graph
    static let others = say("Chat.others")

    // MARK: Details
    static let showParent = say("Chat.showParent")
    static func limitWent(_ name: String, _ a: String, _ b: String) -> String { say("Chat.limitWent", name, a, b) }
    static func limitAfter(_ name: String, _ b: String) -> String { say("Chat.limitAfter", name, b) }
    static func limitBefore(_ name: String, _ a: String) -> String { say("Chat.limitBefore", name, a) }
    static func others(_ n: Int?, many: Bool = false) -> String { switch n { case nil: say(many ? "Chat.othersEach.unknown" : "Chat.othersOne.unknown"); case 0?: say(many ? "Chat.othersEach.none" : "Chat.othersOne.none"); case let n?: say(many ? "Chat.othersEach" : "Chat.othersOne", n) } }
    static let fiveHourLimit = say("Chat.fiveHourLimit")
    static let noLimits = say("Chat.noLimits")
    static func mixed(_ n: Int) -> String { say("Chat.mixed", n) }
    static func and(_ a: String) -> String { say("Chat.and", a) }
    static func andMore(_ n: Int) -> String { say("Chat.andMore", n) }
    static func partly(_ a: String) -> String { say("Chat.partly", a) }
    static let restUnknown = say("Chat.restUnknown"), accountNotWhole = say("Chat.accountNotWhole")
    static let accountUnknown = say("Chat.accountUnknown"), accountStated = say("Chat.accountStated"), accountFolder = say("Chat.accountFolder")
    /// A run gives one dollar amount and a lower-bound flag, without the split by price.
    static func estimate(_ usd: Double, partial: Bool) -> String {
        var amount = UsageCost(usd: usd, priced: 1)
        amount.incomplete = partial
        if partial && usd < 0.01 { return PanelWords.join([PanelWords.money(amount), say("Usage.partial")]) }
        return PanelWords.costWords(amount)
    }
    static func cost(_ usd: String) -> String { say("Chat.cost", usd) }
    static func costAtLeast(_ usd: String) -> String { say("Chat.costAtLeast", usd) }
    static let load = say("Chat.load")
    static func covered(_ share: String) -> String { say("Chat.covered", share) }
    static let noLoad = say("Chat.noLoad")
    static func copyChecked(_ t: String) -> String { say("Chat.copyChecked", t) }
    static let laterNotSaved = say("Chat.laterNotSaved"), notSavedOne = say("Chat.notSavedOne"), notSavedYet = say("Chat.notSavedYet"), savedUnknown = say("Chat.savedUnknown")
    static func openIn(_ app: String) -> String { say("Chat.openIn", app) }
    static let openHelp = say("Chat.openHelp"), showCopy = say("Chat.showCopy"), copyResume = say("Chat.copyResume"), copyResumeHelp = say("Chat.copyResumeHelp")
    static func toolsUsed(_ n: Int, _ failed: Int) -> String { failed == 0 ? say("Chat.toolsUsed", n) : say("Chat.toolsUsed.usedFailed", n, failed) }
    static func files(_ n: Int, _ add: Int?, _ cut: Int?) -> String { Figures.number(n) + (add.flatMap { a in cut.map { "  +\(Figures.number(a)) −\(Figures.number($0))" } } ?? "") }
    static let length = say("Chat.length"), prompts = say("Chat.prompts"), tools = say("Chat.tools"), filesChanged = say("Chat.filesChanged"), started = say("Chat.started")
    static func tokenParts(_ t: RunTokens) -> String { say("Chat.tokenParts", Figures.tokens(t.input + t.cacheRead + t.cacheWrite), Figures.tokens(t.output)) }
    static let processorAverage = say("Chat.processorAverage"), processorMost = say("Chat.processorMost"), pressure = say("Chat.pressure"), swap = say("Chat.swap"), heat = say("Chat.heat"), agentsMost = say("Chat.agentsMost"), noRoom = say("Chat.noRoom"), power = say("Chat.power"), network = say("Chat.network")
    static func chosen(_ n: Int) -> String { say("Chat.chosen.count", n) }
    static let more = moreActions
    static let restore = say("Chat.restore"), restoreHelp = say("Chat.restoreHelp"), restoreName = say("Chat.restoreName"), restoredShort = say("Chat.restoredShort")

    // MARK: Asking for a review
    static let ask = say("Chat.ask"), askHelp = say("Chat.askHelp")
    static func askAbout(_ n: Int) -> String { say("Chat.askAbout", n) }
    static let requestCopied = say("Chat.requestCopied")

    // MARK: Reviews
    static let thisWeek = say("Chat.thisWeek"), thisMonth = say("Chat.thisMonth"), oneProject = say("Chat.oneProject"), theseChats = say("Chat.theseChats")
    static let noReviews = say("Chat.noReviews")
    static func reviewBy(_ who: String, _ at: String) -> String { say("Chat.reviewBy", who, at) }
    static func period(_ a: String, _ b: String) -> String { a == b ? a : say("Chat.period", a, b) }
    static let notUseful = say("Chat.notUseful"), done = say("Chat.done"), yourAnswer = say("Chat.yourAnswer"), suggestion = say("Chat.suggestion")
    /// What to do with a finding: take the step, or say why not. `state`: what a finding with that answer says of itself.
    static let answers: [(value: String, title: String, state: String)] = [("agreed", say("Chats.review.try"), say("Chats.review.trying")), ("not_useful", notUseful, notUseful), ("done", say("Chats.review.already"), done)]
    static func open(_ n: Int) -> String { n == 0 ? say("Chat.open") : say("Chat.open.nFindingsToAnswer", n) }
    static func showChats(_ n: Int) -> String { say("Chat.showChats", n) }
    static func reviewDeleted(_ t: String) -> String { say("Chat.reviewDeleted", PanelWords.quote(t)) }
    static let deleteReview = say("Chat.deleteReview"), moreActions = say("Chat.moreActions")
    static let showLimit = say("Chat.showLimit"), showTheMac = say("Chat.showTheMac")
    static let reviewsFailed = say("Chat.reviewsFailed")
    static func chatsFrom(_ review: String) -> String { say("Chat.chatsFrom", PanelWords.quote(review)) }

    // MARK: Overview
    static func thisWeek(_ n: Int) -> String { say("Chat.thisWeek.count", n) }
    static let latest = say("Chat.latest"), openHistory = say("Chat.openHistory"), signedIn = say("Chat.signedIn"), noneSignedIn = say("Chat.noneSignedIn"), signInsUnknown = say("Chat.signInsUnknown")
}
