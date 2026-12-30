import Foundation
import HelperCore

/// Keep awake in the reader's language, made from the codes of the report. What somebody else wrote, and a code this app does not know, stay as the helper sent them.
enum AwakeSaid {
    static func word(_ state: AwakeReport.State?, _ reasons: [AwakeReason], sent: String?) -> String {
        switch state {
        case .off: return PanelWords.off
        case .idle: return PanelWords.automatic
        case .unknown: return PanelWords.unknown
        case .paused: return say("Helper.awake.paused")
        case .other: return say("Helper.awake.other")
        case .active:
            let on = reasons.filter { $0.state == .active }
            return on.count > 1 ? say("Helper.awake.reasons", on.count) : on.first.map { $0.quoted && !$0.title.isEmpty ? PanelWords.quote(Text.safe($0.title, max: 24)) : title($0) } ?? say("Helper.awake.awake")
        case nil: return sent.map { Text.safe($0, max: 40) } ?? PanelWords.unknown
        }
    }
    static func title(_ x: AwakeReason) -> String {
        if x.title.isEmpty { return say("Helper.awake.awake") }          // taken out for a reader that may not see it
        if x.quoted { return Text.safe(x.title, max: 60) }
        if let said = x.said {
            if said.values.isEmpty {
                switch said.code {
                case "awake.work.agents": return say("Helper.awake.work.agents.any")
                case "awake.work.answer": return say("Helper.awake.work.answer.any")
                case "awake.work.command": return say("Helper.awake.work.command.any")
                case "awake.work.finished": return say("Helper.awake.work.finished.any")
                default: break
                }
            }
            if said.code == "awake.work.agents", case .text(let list)? = said.values.first {
                let names = Provider.allCases.map(\.title).filter { list.contains($0) }
                if names.count > 1 { return say("Helper.awake.work.agents", Figures.list(names)) }
            }
            return said.words() ?? Text.safe(x.title, max: 60)
        }
        if let w = x.while { return condition(w.id, sent: x.title) }
        switch x.kind {
        case "always": return PanelWords.always
        case "timer": return say("Helper.awake.timer")
        case "automatic":
            // Names of products are the same in every language, so the names in the title are kept.
            let names = Provider(rawValue: x.by).map { [$0.title] } ?? Provider.allCases.map(\.title).filter { x.title.contains($0) }
            return names.isEmpty ? Text.safe(x.title, max: 60) : say("Helper.awake.agent", Figures.list(names))
        case "session", "request": return say(x.until == nil ? "Helper.awake.untilStopped" : "Helper.awake.timer")
        default: return Text.safe(x.title, max: 60)
        }
    }
    /// Its figure is in the helper's words and nowhere else.
    private static func percent(_ s: String) -> String? { s.firstMatch(of: #/(\d{1,3})%/#).flatMap { Double($0.1) }.map { Figures.percent($0 / 100) } }
    static func word(_ p: AwakePause) -> String {
        switch (p.why, percent(p.word)) {
        case ("heat", _): say("Helper.awake.pause.heat")
        case ("battery", let n?): say("Helper.awake.pause.battery", n)
        case ("battery_unknown", _): say("Helper.awake.pause.batteryUnknown")
        case ("low_power", _): say("Helper.awake.pause.lowPower")
        case ("mains", _): say("Helper.awake.pause.mains")
        default: Text.safe(p.word, max: 40)
        }
    }
    static func clears(_ p: AwakePause) -> String {
        switch (p.why, percent(p.clears)) {
        case ("heat", _): say("Helper.awake.clears.heat")
        case ("battery", let n?), ("battery_unknown", let n?): say("Helper.awake.clears.battery", n)
        case ("low_power", _): say("Helper.awake.clears.lowPower")
        case ("mains", _): say("Helper.awake.clears.mains")
        default: Text.safe(p.clears)
        }
    }
    static func condition(_ id: String?, sent: String) -> String {
        guard let id, let c = try? AwakeCondition(id) else { return Text.safe(sent, max: 60) }
        func percent(_ n: Int) -> String { Figures.percent(Double(n) / 100) }
        /// The device's own name is in the helper's words, and only there. Without one its number is shown.
        func name(_ d: String, _ lead: String) -> String { Text.safe(sent.hasPrefix(lead) ? String(sent.dropFirst(lead.count)) : sent.isEmpty ? d : sent, max: 40) }
        return switch c {
        case .agent(let t): t == "any" ? say("Helper.cond.agentAny") : say("Helper.cond.agent", Provider(rawValue: t)?.title ?? t)
        case .job("move"): say("Helper.cond.move")
        case .job("backup"): say("Helper.cond.backup")
        case .job("sync"): say("Helper.cond.sync")
        case .external: say("Helper.cond.external")
        case .mirror: say("Helper.cond.mirror")
        case .screens(let n): say("Helper.cond.screens", n)
        case .wifi: Connection.Kind.wifi.words
        case .ethernet: Connection.Kind.ethernet.words
        case .mains: say("Helper.cond.mains")
        case .battery: say("Helper.cond.battery")
        case .charging: say("Helper.cond.charging")
        case .above(let n): say("Helper.cond.above", percent(n))
        case .playing: say("Helper.cond.playing")
        case .otherOutput: say("Helper.cond.otherOutput")
        case .output(let d): say("Helper.cond.output", name(d, "Sound through "))
        case .processor(let n, let t): say("Helper.cond.processor", percent(n), Figures.number(t))
        case .idle(let n): say("Helper.cond.idle", Figures.number(n))
        case .used(let n): say("Helper.cond.used", Figures.number(n))
        case .address(let a): say(a.isRange ? "Helper.cond.addressRange" : "Helper.cond.address", a.text)
        default: Text.safe(sent, max: 60)          // the name of an app, a drive, a network or a device
        }
    }
    /// The choices that stand for one that is not known yet.
    static func choice(_ c: JSONValue) -> String {
        switch c["id"]?.string {
        case "bt:": say("Helper.cond.oneBluetooth")
        case "net:": say("Helper.cond.oneWifi")
        case let id: condition(id, sent: c["title"]?.string ?? "")
        }
    }
    static func note(_ said: [Said]?, sent: String?) -> String? {
        guard let said else { return sent.map { Text.safe($0) } }
        let all = said.map { $0.words() }; guard !all.contains(nil) else { return sent.map { Text.safe($0) } }
        return all.isEmpty ? nil : all.compactMap(\.self).joined(separator: Language.current.code.hasPrefix("en") ? " " : "")
    }
    static func problem(_ said: Said?, sent: String?) -> String? { sent.map { said?.words() ?? Text.safe($0) } }
}

/// A price of a model in the reader's language, from its figures.
enum PriceSaid {
    static func words(_ p: ModelPrice) -> String {
        func usd(_ d: Double) -> String { d.formatted(.currency(code: "USD").presentation(.narrow).precision(d == d.rounded() ? .fractionLength(0) : .fractionLength(2...6)).locale(Figures.locale)) }
        func rates(_ r: TokenRates) -> String {
            [("in", r.input as Double?), ("out", r.output), ("cacheRead", r.cacheRead), ("cacheWrite5m", r.cacheWrite5m), ("cacheWrite1h", r.cacheWrite1h)]
                .compactMap { k, v in v.map { say("Helper.price.\(k)", usd($0)) } }.formatted(.list(type: .and, width: .narrow).locale(Figures.locale))
        }
        return PanelWords.join([rates(p.rates), p.above.map { say("Helper.price.above", Figures.number($0.tokens), rates($0.rates)) }, say(p.basis == nil ? "Helper.price.from" : "Helper.price.firstSeen", day(p))])
    }
    /// Its first day has come, by the calendar here.
    static func hasBegun(_ p: ModelPrice, _ now: Date) -> Bool { (try? Date(p.from.text, strategy: .iso8601.year().month().day())).map { $0 <= now } ?? false }
    static func day(_ p: ModelPrice) -> String { (try? Date(p.from.text, strategy: .iso8601.year().month().day())).map { $0.formatted(Date.FormatStyle(locale: Figures.locale, timeZone: .gmt).day().month(.abbreviated).year()) } ?? p.from.text }
}
