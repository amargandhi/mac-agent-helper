import SwiftUI
import HelperCore
import struct SwiftUI.Text

enum SettingsAim: Hashable {
    case here, mac(String), all

    var far: String? { if case .mac(let id) = self { id } else { nil } }
    var args: [String: JSONValue] { far.map { ["on": .string($0), "on_exact": true] } ?? [:] }
    func key(_ verb: String) -> String { far.map { verb + "@" + $0 } ?? verb }
}

extension FleetSettings.About {
    var key: String { "fleet/" + rawValue }
    var report: String { self == .awake ? "awake" : "vpn-state" }
}

struct FleetSaid {
    let outcome: FleetOutcome, verb: String, args: [String: JSONValue]
    func result(_ id: String) -> FleetOutcome.Mac? { outcome.macs.first { $0.id == id } }
}

extension SettingsStore {
    var far: String? { aim.far }
    func leavePage() { aim = .here }
    func clearAimNotes() {
        for key in Set(problems.keys).union(notes.keys) where Self.aimed(key) { clear(key) }
    }
    static func aimed(_ key: String) -> Bool {
        ["awake", "vpn", "field/awake.", "field/vpn.", "hold/", "fleet/"].contains { key.hasPrefix($0) }
    }

    /// The address comes from the question, even if the picker has moved by the time the answer arrives.
    static func reportKey(_ verb: String, _ args: [String: JSONValue]) -> String {
        if verb == "fleet-settings", let about = args["about"]?.string { return "fleet/" + about }
        if verb == "awake" || verb == "vpn-state", let id = args["on"]?.string { return SettingsAim.mac(id).key(verb) }
        return verb
    }
    func watchPage(_ about: FleetSettings.About, on target: SettingsAim) async {
        if target == .all { await watch("fleet-settings", ["about": .string(about.rawValue)]) }
        else { await watch(about.report, target.args.merging(about == .awake ? ["choices": true] : [:]) { $1 }) }
    }

    @discardableResult
    func vpn(_ key: String, _ args: [String: JSONValue], reloads: Bool = true, on picked: SettingsAim? = nil) async -> Answer? {
        let target = picked ?? aim
        guard target != .all else { return nil }
        let answer = await run(key, "vpn", args.merging(target.args) { $1 }, reloads: reloads && target == .here)
        await look("vpn-state", target.args)
        return answer
    }

    func settings(_ about: FleetSettings.About) -> FleetSettings? {
        guard let data = live[about.key], let f = try? Wire.decode(FleetSettings.self, from: data), f.about == about else { return nil }
        return f
    }

    /// An error for the act as a whole can still tell us what happened on every Mac.
    func combinedAnswer(_ verb: String, _ args: [String: JSONValue]) async throws -> Answer {
        // The helper can spend up to 45 seconds forwarding an act.
        let a = model.pretends(verb, args) ? preview.answer(verb, args) : try await model.reply(to: model.request(verb, args), timeout: max(60, AppModel.patience(verb)))
        if case .array(let macs)? = a.data?["macs"], !macs.isEmpty { return a }
        if let error = a.error { throw error }
        throw Failure(a.outcome == .unconfirmed ? .unconfirmed : .failed, a.text.isEmpty ? SettingsWords.notDone : HelperCore.Text.safe(a.text, max: 300))
    }

    @discardableResult
    func fleet(_ value: FleetValue, to new: JSONValue) async -> Bool {
        await changeFleet(value.act.verb, value.act.args(new, on: .all), key: value.id)
    }
    /// Adding something new has no existing value to supply an act.
    @discardableResult
    func fleet(_ verb: String, _ args: [String: JSONValue], key: String) async -> Bool {
        await changeFleet(verb, args.merging(FleetTarget.all.args) { $1 }, key: key)
    }
    /// One answer replaces the whole page. Keep changes in the order they were made.
    @discardableResult
    private func changeFleet(_ verb: String, _ request: [String: JSONValue], key: String) async -> Bool {
        let about: FleetSettings.About = verb == "awake-set" ? .awake : .vpn
        return await inTurn(about.key) {
            guard let a = await run(key, verb, request, reloads: false, combined: true) else { return false }
            guard let outcome = FleetOutcome(a) else { fail(key, a.error ?? Failure(.failed, SettingsWords.cantReadSettings)); return false }
            Motion.run(Motion.move) {
                fleetSaid[about] = FleetSaid(outcome: outcome, verb: verb, args: request)
                if let f = outcome.settings, f.about == about { live[about.key] = Wire.value(f) }
            }
            return true
        }
    }
    func tryAgain(_ about: FleetSettings.About) async {
        guard let last = fleetSaid[about], !last.outcome.again.isEmpty else { return }
        let target = FleetTarget.macs(last.outcome.again)
        await changeFleet(last.verb, last.args.merging(target.args) { $1 }, key: about.key)
    }
}
