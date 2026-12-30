import Foundation
import HelperCore

/// Every word the main window can show that the panel does not already have. The full list is in the project’s own notes.
enum DashWords {
    static func chats(_ n: Int) -> String { say("Count.chats", n) }
    static func files(_ n: Int) -> String { say("Count.files", n) }

    static let outsideTitle = say("Usage.outside.title"), outsideAbout = say("Usage.outside.about"), outsideSettings = say("Usage.outside.settings")
    static func outsideCompared(_ n: Int) -> String { say("Usage.outside.compared", n) }
    static func outsideSearches(_ n: Int) -> String { say("Usage.outside.searches", n) }
    static func outsideEdge(_ n: Int) -> String { say("Usage.outside.edge", n) }
    static func outsideUnread(_ n: Int) -> String { say("Usage.outside.unread", n) }

    // MARK: Window
    static let overview = say("Dash.overview"), usage = say("Dash.usage"), macs = say("Dash.macs"), history = say("Dash.history"), reviews = say("Dash.reviews"), allActivity = say("Dash.allActivity")
    static let back = say("Dash.back"), forward = say("Dash.forward"), find = say("Dash.find"), pages = say("Dash.pages"), show = say("Dash.show")
    static let itemGone = say("Dash.itemGone")
    static func checked(_ time: String) -> String { say("Dash.checked", time) }
    static let current = say("Dash.current")
    static func lastUpdate(_ time: String) -> String { say("Dash.lastUpdate", time) }
    static let readingHelp = say("Dash.readingHelp")
    static let historySettings = say("Dash.historySettings"), macSettings = say("Dash.macSettings"), providerSettings = say("Dash.providerSettings")
    static let retry = say("Dash.retry"), refresh = say("Dash.refresh"), sidebar = say("Dash.sidebar")
    static let helperDownDetail = say("Dash.helperDownDetail")
    static let copied = say("Dash.copied"), copyFailed = say("Dash.copyFailed")

    // MARK: Now
    static let needsYou = say("Dash.needsYou")
    static let nothing = say("Dash.nothing")
    static let allReplying = say("Dash.allReplying")
    static func silent(_ macs: [String]) -> String { macs.count == 1 ? say("Dash.silent.one", macs[0]) : say("Dash.silent.more", PanelWords.list(macs)) }
    static let room = say("Dash.room")
    static func roomIs(_ answer: String) -> String { "\(roomColumn): \(answer)" }
    static let last24h = say("Dash.last24h")
    static func graphFrom(_ time: String) -> String { say("Dash.graphFrom", time) }
    static let noHistory = say("Dash.noHistory")
    static let working = say("Dash.working"), idle = say("Dash.idle")
    static func showIdle(_ n: Int) -> String { say("Dash.showIdle", n) }
    static let idleLong = say("Dash.idleLong")
    static let showAccounts = say("Dash.showAccounts"), chooseChat = say("Dash.chooseChat")
    static func requestsUnread(_ macs: String) -> String { say("Dash.requestsUnread", macs) }
    /// What became of the requests a notification was about.
    static func requestCleared(_ n: Int) -> String { say("Dash.requestCleared", n) }
    static let fromNotification = say("Dash.fromNotification")
    static let requestUnknown = say("Dash.requestUnknown")
    static func lastChecked(_ t: String) -> String { say("Dash.lastChecked", t) }
    static let clearHelp = say("Dash.clearHelp")
    static func showMoreOf(_ n: Int) -> String { say("Dash.showMoreOf", n) }
    static let processStarted = say("Dash.processStarted"), processNumber = say("Dash.processNumber"), wholeProcessor = say("Dash.wholeProcessor"), busiest = say("Dash.busiest")
    static let noAgents = say("Dash.noAgents")
    static let noAgentsDetail = say("Dash.noAgentsDetail")
    static func blockedTimes(_ n: Int, _ runs: Int) -> String { runs > 1 ? say("Dash.blockedTimes.chats", n, runs) : say("Dash.blockedTimes", n) }
    static let noStops = say("Dash.noStops")

    // MARK: Usage
    static let counting = say("Dash.counting")
    static let noUse = say("Dash.noUse")
    static let noUseDetail = say("Dash.noUseDetail")
    static let usageFailed = say("Dash.usageFailed")
    static let tokens = say("Dash.tokens"), estimate = say("Dash.estimate"), share = say("Dash.share")
    static let byDay = say("Dash.byDay"), byHour = say("Dash.byHour"), kinds = say("Dash.kinds"), breakdown = say("Dash.breakdown")
    static let newInput = say("Dash.newInput"), cacheRead = say("Dash.cacheRead"), cacheWrite = say("Dash.cacheWrite"), output = say("Dash.output"), thinking = say("Dash.thinking")
    static let cacheHit = say("Dash.cacheHit")
    static let cacheHitHelp = say("Dash.cacheHitHelp")
    static func unpriced(_ tokens: String, _ models: String?) -> String { models.map { say("Dash.unpriced.models", tokens, $0) } ?? say("Dash.unpriced", tokens) }
    static func fast(_ tokens: String) -> String { say("Dash.fast", tokens) }
    static let noFigures = say("Dash.noFigures"), allCounted = say("Dash.allCounted")
    static func countedFrom(_ day: String) -> String { say("Dash.countedFrom", day) }
    static func filesLeft(_ n: Int) -> String { say("Dash.filesLeft", n) }
    static func asOf(_ time: String) -> String { say("Dash.asOf", time) }
    static func asOf(_ mac: String, _ time: String) -> String { say("Dash.asOf.asOf", mac, time) }
    static func unread(_ n: Int, _ mac: String) -> String { say("Dash.unread", n, mac) }
    static let accountNotKnown = say("Dash.accountNotKnown")
    static func topRows(_ n: Int, _ left: Int) -> String { say("Dash.topRows", left, Figures.number(n)) }
    static let filterHelp = say("Dash.filterHelp")
    static func remove(_ s: String) -> String { say("Dash.remove", s) }
    static let period = say("Dash.period"), measure = say("Dash.measure"), cost = say("Dash.cost"), showDay = say("Dash.showDay")
    static let partCounted = say("Dash.partCounted"), dayNotOver = say("Dash.dayNotOver"), notYet = say("Dash.notYet")
    static func range(_ r: UsageRange) -> String { switch r { case .last24h: say("Dash.range.last24h"); case .today: say("Dash.range.today"); case .days7: say("Dash.range.days7"); case .days30: say("Dash.range.days30"); case .days90: say("Dash.range.days90"); case .month: say("Dash.range.month"); case .reset: say("Dash.range.reset"); case .custom: say("Dash.range.custom") } }

    // MARK: Agents
    static let all = say("Dash.all")
    static let run = say("Dash.run"), model = say("Dash.model"), started = say("Dash.started"), when = say("Dash.when")
    static func shown(_ n: Int, _ all: Int) -> String { say("Dash.shown", n, all) }
    static let ended = say("Dash.ended")
    static let notRecorded = say("Dash.notRecorded")
    static let quietLong = say("Dash.quietLong"), maybeStuck = say("Dash.maybeStuck"), openChat = say("Dash.openChat")
    static let askedModel = say("Dash.askedModel"), version = say("Dash.version"), effort = say("Dash.effort")
    static let close = say("Dash.close")
    static let unknown = say("Dash.unknown")
    static func showMac(_ m: String) -> String { say("Dash.showMac", m) }

    // MARK: Macs
    static let memory = say("Dash.memory"), memoryHelp = say("Dash.memoryHelp"), swapping = say("Dash.swapping"), swappingHelp = say("Dash.swappingHelp"), processor = say("Dash.processor"), processorHelp = say("Dash.processorHelp"), graphics = say("Dash.graphics"), graphicsHelp = say("Dash.graphicsHelp"), heat = say("Dash.heat")
    static let copies = say("Dash.copies"), otherCopies = say("Dash.otherCopies"), keptAwake = say("Dash.keptAwake")
    static func syncWith(_ mac: String) -> String { say("Dash.syncWith", mac) }
    static func backupTo(_ place: String) -> String { say("Dash.backupTo", place) }
    static let backup = say("Dash.backup"), backingUp = say("Dash.backingUp"), noBackup = say("Dash.noBackup"), noCopies = say("Dash.noCopies")
    static func saved(_ n: Int, _ of: Int) -> String { n == of ? say("Dash.saved", n) : say("Dash.saved.ofSaved", n, of) }
    static func notSaved(_ since: String) -> String { say("Dash.notSaved", since) }
    static func conflictsIn(_ n: Int) -> String { PanelWords.twoVersions(n) }
    static let moving = say("Dash.moving"), checking = say("Dash.checking"), needsReview = say("Dash.needsReview")
    static let awakeOn = say("Dash.awakeOn"), awakeOff = say("Dash.awakeOff")
    static let ownerAwake = say("Dash.ownerAwake"), otherAwake = say("Dash.otherAwake")
    static let openStorage = say("Dash.openStorage")
    static let compare = say("Dash.compare"), onlyThisMac = say("Dash.onlyThisMac"), mac = say("Dash.mac")
    static let spaceNeeded = say("Dash.spaceNeeded"), spaceNeededSpoken = say("Dash.spaceNeededSpoken"), checkMacs = say("Dash.checkMacs"), checkingMacs = say("Dash.checkingMacs"), clear = say("Dash.clear")
    static let fitHelp = say("Dash.fitHelp")
    static func fitShown(_ gb: String) -> String { say("Dash.fitShown", gb) }
    static let fitFailed = say("Dash.fitFailed")
    static func short(_ s: String) -> String { say("Dash.short", s) }
    static func below(_ s: String) -> String { say("Dash.below", s) }
    static func above(_ s: String) -> String { say("Dash.above", s) }
    static let fastCores = say("Dash.fastCores"), fastCoresHelp = say("Dash.fastCoresHelp")
    static func on(_ macs: String) -> String { say("Dash.on", macs) }
    static func readAt(_ time: String) -> String { say("Dash.readAt", time) }
    static func highest(_ v: String, _ time: String) -> String { say("Dash.highest", v, time) }
    static let noneInPeriod = say("Dash.noneInPeriod"), nothingInPeriod = say("Dash.nothingInPeriod"), readingGraph = say("Dash.readingGraph"), noReadingsSent = say("Dash.noReadingsSent")
    static let showGraph = say("Dash.showGraph"), showTable = say("Dash.showTable"), backToNow = say("Dash.backToNow"), partLeftOut = say("Dash.partLeftOut"), showsGraph = say("Dash.showsGraph")
    static let heats = [say("Dash.heats"), say("Dash.heats.warm"), say("Dash.heats.hot"), say("Dash.heats.criticalHeat")], failed = say("Dash.failed")
    static let network = say("Dash.network"), networkUp = say("Dash.networkUp"), networkDown = say("Dash.networkDown"), vpnFor = say("Dash.vpnFor")
    static let endRequest = say("Dash.endRequest"), endRequestHelp = say("Dash.endRequestHelp")
    static func span(_ hours: Double) -> String { Figures.whole(hours: Int(hours)) }

    // MARK: Accounts
    static let currentPeriod = say("Dash.currentPeriod"), fiveHours = say("Dash.fiveHours"), week = say("Dash.week"), limit = say("Dash.limit")
    static let accountColumn = say("Dash.accountColumn"), roomColumn = say("Dash.roomColumn"), resetUnknown = say("Dash.resetUnknown"), notReported = say("Dash.notReported"), showUsage = say("Dash.showUsage"), openAccounts = say("Dash.openAccounts")

    // MARK: Storage
    static let drive = say("Dash.drive")
    static let networkKind = say("Dash.networkKind"), externalKind = say("Dash.externalKind"), ssdKind = say("Dash.ssdKind"), hardDiskKind = say("Dash.hardDiskKind"), startupKind = say("Dash.startupKind"), internalKind = say("Dash.internalKind")
    static func ofTotal(_ s: String) -> String { say("Dash.ofTotal", s) }
    static let spaceAbove = say("Dash.spaceAbove")
    static func lowest(_ v: String, _ time: String) -> String { say("Dash.lowest", v, time) }
    static func neverShort(_ v: String, _ time: String) -> String { say("Dash.neverShort", v, time) }
    static let places = say("Dash.places"), inUse = say("Dash.inUse"), away = say("Dash.away"), originalKept = say("Dash.originalKept"), appFolder = say("Dash.appFolder"), notCounted = say("Dash.notCounted")
    static func lastSynced(_ t: String) -> String { say("Dash.lastSynced", t) }
    static func checkedTo(_ t: String) -> String { say("Dash.checkedTo", t) }
    static func finished(_ t: String) -> String { say("Dash.finished", t) }
    static func from(_ mac: String, _ what: String) -> String { "\(mac) · \(what)" }
    static func copiesUnknown(_ macs: String) -> String { say("Dash.copiesUnknown", macs) }
    static func firstHits(_ n: Int) -> String { say("Dash.firstHits", n) }

    // MARK: Reviews

    // MARK: History
    static let changedTitle = say("Dash.changedTitle"), savedReviews = say("Dash.savedReviews"), limits = say("Dash.limits"), blockedTitle = say("Dash.blockedTitle")
    static func days(_ d: RunDays) -> String { Figures.whole(hours: d == .day ? 24 : d.rawValue * 24) }
    static let searchMessages = say("Dash.searchMessages")
    static func messagesWith(_ q: String) -> String { say("Dash.messagesWith", PanelWords.quote(q)) }
    static let agentHistory = say("Dash.agentHistory"), copiesOff = say("Dash.copiesOff"), copiesPaused = say("Dash.copiesPaused"), noFolder = say("Dash.noFolder"), copyingNow = say("Dash.copyingNow"), copiesWait = say("Dash.copiesWait"), copiesChecked = say("Dash.copiesChecked"), copiesIncomplete = say("Dash.copiesIncomplete"), changingFolder = say("Dash.changingFolder")
    static let choose = say("Dash.choose")
    static let chooseCopies = say("Dash.chooseCopies"), copyNow = say("Dash.copyNow"), pause = say("Dash.pause"), resume = say("Dash.resume"), pauseHelp = say("Dash.pauseHelp")
    static let lastChecked = say("Dash.lastChecked.lastChecked"), notYetChecked = say("Dash.notYetChecked"), nextCopy = say("Dash.nextCopy"), folder = say("Dash.folder"), keeping = say("Dash.keeping"), noneChecked = say("Dash.noneChecked"), copyAway = say("Dash.copyAway"), copiesFailed = say("Dash.copiesFailed")
    static let notKept = say("Dash.notKept")
    static func notCopiedSince(_ t: String, _ why: String) -> String { say("Dash.notCopiedSince", t, why) }
    static func gap(_ a: String, _ b: String, _ why: String) -> String { say("Dash.gap", a, b, why) }
    static func copyInterrupted(_ t: String) -> String { say("Dash.copyInterrupted", t) }
    static func copyStopped(_ t: String) -> String { say("Dash.copyStopped", t) }
    static func stagedHere(_ n: Int) -> String { say("Dash.stagedHere", n) }
    static func expired(_ n: Int, _ days: Int) -> String { say("Dash.expired", n, Figures.number(days)) }
    static let savedChats = say("Dash.savedChats"), noSaved = say("Dash.noSaved"), searchedWhat = say("Dash.searchedWhat"), savedPartial = say("Dash.savedPartial")
    static func savedWith(_ q: String) -> String { say("Dash.savedWith", PanelWords.quote(q)) }
    static let backToHistory = say("Dash.backToHistory"), searching = say("Dash.searching"), noMessages = say("Dash.noMessages"), searchFailed = say("Dash.searchFailed"), searchPartial = say("Dash.searchPartial")
    static let stopsFailed = say("Dash.stopsFailed")
    static let notCheckedSince = say("Dash.notCheckedSince")
    static func whileRunning(_ c: String) -> String { say("Dash.whileRunning", c) }
    static func lastOn(_ t: String) -> String { say("Dash.lastOn", t) }
    /// Of an error. A Mac that replied last is another matter, and in two languages another word.
    static func lastReported(_ t: String) -> String { say("Dash.lastReported", t) }
    static let readingEvents = say("Dash.readingEvents"), eventsFailed = say("Dash.eventsFailed"), noEvents = say("Dash.noEvents"), eventsCut = say("Dash.eventsCut")
    static let nothingSlow = say("Dash.nothingSlow")
    static func usesMost(_ who: String, _ what: String) -> String { say("Dash.usesMost", who, what) }
    static let using = say("Dash.using")
    static let oneCoreHelp = say("Dash.oneCoreHelp"), noAgentsOpen = say("Dash.noAgentsOpen"), thisMac = say("Dash.thisMac"), notRead = say("Dash.notRead"), shownNow = say("Dash.shownNow"), hiddenNow = say("Dash.hiddenNow")
    static let program = say("Dash.program"), memoryColumn = say("Dash.memoryColumn")
    static let othersGroup = say("Dash.othersGroup"), leftGroup = say("Dash.leftGroup")
    static func leftBy(_ tool: String, _ project: String?, _ time: String) -> String { project.map { say("Dash.leftBy.project", tool, PanelWords.quote($0), time) } ?? say("Dash.leftBy", tool, time) }
    static func ports(_ p: [Int]) -> String { p.count == 1 ? say("Dash.ports.one", String(p[0])) : say("Dash.ports.more", PanelWords.list(p.prefix(3).map(String.init))) }
    static let copyForAgent = say("Dash.copyForAgent"), copyForAgentHelp = say("Dash.copyForAgentHelp")
    static func leftRequest(_ mac: String, _ lines: [String]) -> String { say("Dash.leftRequest", mac) + "\n" + lines.map { "- \($0)" }.joined(separator: "\n") }
    static func drops(_ span: String) -> String { say("Dash.drops", span) }
    static let disk = say("Dash.disk"), battery = say("Dash.battery"), simulators = say("Dash.simulators"), lowPower = say("Dash.lowPower")
    static func free(_ f: String, _ of: String) -> String { say("Dash.free", f, of) }
    static func percentOnBattery(_ n: Int) -> String { say("Dash.percentOnBattery", percent(Double(n))) }
    static let noReplyDetail = say("Dash.noReplyDetail")
    static let graphFailed = say("Dash.graphFailed")
    /// One decimal under 100 GB, so 14.6 against a minimum of 15 does not read as 15.
    static func size(_ b: Int64) -> String { Figures.bytes(b, fine: true) }
    static func gigabytes(_ v: Double) -> String { Figures.bytes(v * 1e9, fine: true) }
    static func rate(_ v: Double) -> String { v < 0.05 ? say("Dash.rate.none") : say("Dash.rate", Figures.size(v, .megabytes, v < 10 ? 1 : 0)) }
    static func share(_ d: Double) -> String { d > 0 && d < 0.005 ? "<" + Figures.percent(0.01) : Figures.percent(abs(d)) }
    static func percent(_ v: Double) -> String { Figures.percent(v / 100) }
    static func memory(_ b: Int64) -> String { Figures.memory(b) }
    static func ofOneCore(_ v: Double) -> String { say("Dash.ofOneCore", percent(v)) }
    static func running(_ n: Int) -> String { say("Dash.running", n) }
    static let works = say("Dash.works"), worksNote = say("Dash.worksNote")
    static func passes(_ n: Int) -> String { say("Dash.passes", n) }
    static let allWork = say("Dash.allWork"), notChecked = say("Dash.notChecked")
    static let doesNotWork = say("Dash.doesNotWork"), notConfirmed = say("Dash.notConfirmed"), worksHere = say("Dash.worksHere")

    // MARK: New models
    static let review = say("Dash.review")
    static func group(_ g: ModelsPicture.Group) -> String { switch g { case .breaks: say("Dash.group.breaks"); case .conflict: say("Dash.group.conflict"); case .stale: say("Dash.group.stale"); case .info: say("Dash.group.info"); case .keep: say("Dash.group.keep") } }
    static func groupNote(_ g: ModelsPicture.Group) -> String {
        switch g {
        case .breaks: say("Dash.groupNote.breaks")
        case .conflict: say("Dash.groupNote.conflict")
        case .stale: say("Dash.groupNote.stale")
        case .info: say("Dash.groupNote.info")
        case .keep: say("Dash.groupNote.keep")
        }
    }
    static func groupEmpty(_ g: ModelsPicture.Group) -> String { switch g { case .breaks: say("Dash.groupEmpty.breaks"); case .conflict: say("Dash.groupEmpty.conflict"); case .stale: say("Dash.groupEmpty.stale"); case .info: say("Dash.groupEmpty.info"); case .keep: say("Dash.groupEmpty.keep") } }
    static func line(_ n: Int) -> String { say("Dash.line", n) }
    static let wholeFile = say("Dash.wholeFile")
    static func openAt(_ app: String) -> String { say("Dash.openAt", app) }
    static func openFile(_ line: Int?) -> String { line.map { say("Dash.openFile", $0) } ?? say("Dash.openFile.openTheFile") }
    static let fileGone = say("Dash.fileGone")
    static func alsoIn(_ p: [String]) -> String { p.count > 3 ? say("Dash.alsoIn.more", p.count - 3, p.prefix(3).formatted(.list(type: .and, width: .narrow).locale(Figures.locale))) : say("Dash.alsoIn", PanelWords.list(p)) }
    static func makersPage(_ host: String, _ day: String?) -> String { PanelWords.join([host, day]) }
    static func readFiles(_ files: Int, _ projects: Int, _ time: String) -> String { say("Dash.readFiles", say("Dash.readFiles.files", files), say("Dash.readFiles.projects", projects), time) }
    static func couldNotRead(_ n: Int) -> String { say("Dash.couldNotRead", n) }
    static let scanning = say("Dash.scanning"), scanAgain = say("Dash.scanAgain"), scanFailed = say("Dash.scanFailed")
    static let copyFindingsHelp = say("Dash.copyFindingsHelp")
    static func findingsRequest(_ g: String, _ lines: [String]) -> String { say("Dash.findingsRequest", g) + "\n" + lines.map { "- \($0)" }.joined(separator: "\n") }
    static func changes(_ n: Int) -> String { say("Dash.changes.count", n) }
    static func toCheck(_ n: Int) -> String { say("Dash.check.count", n) }
    static let changedNote = say("Dash.changedNote")
    static let noChanges = say("Dash.noChanges")
    static let changesMissing = say("Dash.changesMissing")
    static func recordFrom(_ time: String) -> String { say("Dash.recordFrom", time) }
    static let noRecord = say("Dash.noRecord")
    static func changedTimes(_ n: Int) -> String { say("Dash.changedTimes", n) }
    static func changedTo(_ was: String?, _ now: String?, installed: Bool) -> String { switch (was, now) { case (nil, let n?): installed ? say("Dash.n", n) : say("Dash.n.setTo", n); case (let w?, nil): installed ? say("Dash.w") : say("Dash.w.removed", w); case (let w?, let n?): say("Dash.n.to", w, n); default: wasChanged } }
    static func firstUse(_ s: String) -> String { say("Dash.firstUse", s) }
    static let wasAdded = say("Dash.wasAdded"), wasRemoved = say("Dash.wasRemoved"), wasChanged = say("Dash.wasChanged"), newInstructions = say("Dash.newInstructions")
    static func effortOf(_ s: String) -> String { say("Dash.effortOf", s) }
    static let setNow = say("Dash.setNow")
    static let makers = say("Dash.makers")
    static let runThese = say("Dash.runThese")
    static let copy = say("Dash.copy")
    static func paste(_ tool: String) -> String { say("Dash.paste", tool) }
}
