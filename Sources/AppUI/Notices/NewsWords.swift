import Foundation
import HelperCore

/// A code and its values in the person's language. The only names are the tool's, the project's and the maker's, and they stand in the text, never in the title.
enum NewsWords {
    static func text(_ all: [Notice], now: Date = Date()) -> (title: String, body: String) {
        guard all.count != 1 else { return one(all[0], now) }
        return (say("News.many", all.count), lines(all, now))
    }
    /// One line for each, four at most.
    static func lines(_ all: [Notice], _ now: Date = Date()) -> String {
        let shown = all.count > 4 ? 3 : all.count
        return (all.prefix(shown).map { let t = one($0, now); return PanelWords.join([t.title, $0.known == .drive || $0.known == .mac ? nil : t.body]) } + (all.count > shown ? [say("News.more", all.count - shown)] : [])).joined(separator: "\n")
    }
    static func one(_ n: Notice, _ now: Date = Date()) -> (title: String, body: String) {
        let who = n.provider.flatMap(Provider.init)?.title ?? n.provider.map { Brand[$0]?.title ?? Text.safe($0, max: 30) }, period = n.window == "5h" ? say("Panel.period.fiveHours") : n.window == "week" ? say("Panel.period.week") : nil
        let resets = n.resetsAt.map { PanelWords.resets(PanelWords.when($0, now: now)) }
        switch n.known {
        case .finished:
            let title = switch n.code { case "finished": say("News.finished"); case "limit": say("News.finished.limit"); case "error": say("News.finished.error"); default: say("News.finished.stopped") }
            return (title, PanelWords.join([n.tool.map { Provider(rawValue: $0)?.title ?? Brand.app($0)?.title ?? Text.safe($0, max: 30) }, n.project.map { Text.safe($0, max: 40) }, n.minutes.map { PanelWords.span(Double($0) * 60) }]))
        case .expiring: return (say("News.expiring"), PanelWords.join([who, period, n.left.map { say("News.left", PanelWords.percent($0)) }, resets]))
        case .limits: return n.code == "reset" ? (say("News.limits.reset"), PanelWords.join([who, period])) : (say("News.limits.usedUp"), PanelWords.join([who, period, resets]))
        case .drive: return n.code == "low" ? (say("News.drive.low"), say("News.drive.low.body")) : (say("News.drive.missing"), say("News.drive.missing.body"))
        case .mac: return (say("News.mac"), say("News.mac.body"))
        case .provider: return (say("News.provider"), who ?? "")
        case .awake: return (say("Notifier.keepAwakePaused"), why(n.code))
        case .need, nil: return (AppName.current, "")
        }
    }
    private static func why(_ s: String) -> String { switch s { case "heat": say("Notifier.heat.thisMacIsHot"); case "battery": say("Notifier.battery.theBatteryIsLow"); case "battery_unknown": say("Notifier.battery_unknown.theBatteryLevelIs"); case "low_power": say("Notifier.low_power.lowPowerModeIs"); case "mains": say("Helper.awake.clears.mains"); default: say("Notifier.other.thisMacMaySleep") } }
}
