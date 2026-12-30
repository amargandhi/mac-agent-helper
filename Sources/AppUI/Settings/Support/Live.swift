import Foundation
import HelperCore
import HelperFacts

/// Reports whose shape is in docs/CONTRACT.md, read by name so a helper that does not send them yet only leaves its lines out.
extension JSONValue {
    var items: [JSONValue] { if case .array(let a) = self { a } else { [] } }
    var date: Date? { try? Wire.decode(Date.self, from: self) }
    /// Text from outside, made safe and short.
    func words(_ key: String, max: Int = 160) -> String? { self[key]?.string.map { Text.safe($0, max: max) } }
}
extension SettingsStore {
    /// Asks for one report. While the helper is silent the last one stays, faded and with its time over it; one it answers without goes, so nothing out of date is shown as now.
    /// `fresh`: with every list made anew, for somebody who is about to choose from it.
    func look(_ verb: String, _ args: [String: JSONValue] = [:], watching: Bool = false, fresh: Bool = false) async {
        let key = Self.reportKey(verb, args), before = live[key]
        // What a rule can wait for is a long list. A helper that marks it need not make and send the one we have.
        let kept = !fresh && verb == "awake" && args["choices"] == true ? before?["choices"] : nil, mark = kept == nil ? nil : before?["choicesMark"]
        let args = mark.map { args.merging(["have": $0]) { $1 } } ?? args
        // A poll started before an act must not replace its newer answer.
        func current() -> Bool { !watching || !Task.isCancelled && live[key] == before }
        do {
            var d = try await ask(verb, args).data
            if let kept, let mark, d?["choicesMark"] == mark, d?["choices"] == nil, case .object(var o)? = d { o["choices"] = kept; d = .object(o) }
            guard current() else { return }
            live[key] = d == .null ? nil : d
        } catch {
            if current(), !isDown, Self.failure(error).code != .appDown { live[key] = nil }
        }
    }
    /// Looks again every few seconds while the page can be seen, and never while its window is hidden, also not the first time.
    /// While nobody is at the Mac it looks once a minute, but not at something that is under way, and not at the VPN: an old "connected" must not look like now.
    func watch(_ verb: String, _ args: [String: JSONValue] = [:]) async {
        let key = Self.reportKey(verb, args), isVPN = verb == "vpn-state" || args["about"]?.string == "vpn"
        while !Task.isCancelled, isWatched || model.isPreview {
            await look(verb, args, watching: true); if model.isPreview { return }
            await model.here.pause(5) { isVPN || live[key].map(PanelRules.isUnderWay) == true }
        }
    }
}
