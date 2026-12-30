import SwiftUI
import HelperCore

/// The screen while this Mac is kept awake. It going dark is not the Mac going to sleep, so that is said first.
struct ScreenCard: View {
    let r: JSONValue, target: SettingsAim
    @Environment(SettingsStore.self) private var store

    var body: some View {
        // An older helper says nothing of the screen. Its one switch stays among the safeguards.
        if let s = r["screen"].flatMap({ try? Wire.decode(AwakeScreen.self, from: $0) }) {
            SettingsCard(say("AwakeMore.screen"), note: say("AwakeMore.screenNote")) {
                SettingsLine(say("AwakeScreen.title"), Self.detail(s), keys: ["awake/screen"], icon: { LineSymbol("display") }) {
                    HelperMenu(say("AwakeScreen.title"), value: s.want, choices: AwakeScreen.Want.allCases.map { ($0, Self.word($0)) }) {
                        await store.awake("awake/screen", "set", ["name": "screen", "value": .string($0.rawValue)], on: target)
                    }
                }
                CardFoot {
                    ActButton(say("AwakeMore.saver"), key: "awake/saver") { await store.awake("awake/saver", "saver", [:], on: target) }
                    ActButton(say("AwakeMore.lock"), key: "awake/lock") { await store.awake("awake/lock", "lock", [:], on: target) }
                }
                ForEach(["awake/saver", "awake/lock"], id: \.self) { key in
                    if let p = store.problems[key] { ProblemNote(p).padding(SettingsLook.pad) }
                }
            }
        }
    }
    static func word(_ w: AwakeScreen.Want) -> String {
        switch w { case .off: say("AwakeScreen.off"); case .work: say("AwakeScreen.work"); case .on: say("AwakeScreen.on") }
    }
    static func detail(_ s: AwakeScreen) -> String {
        if s.want == .work { return say("AwakeScreen.workDetail") }
        if s.want == .on { return say("AwakeScreen.onDetail") }
        guard let after = s.offAfter, after >= 0, let seconds = Int(exactly: after.rounded(.towardZero)) else { return say("AwakeScreen.offDetail") }
        return after > 0 ? say("AwakeScreen.offAfter", SettingsWords.length(minutes: seconds / 60)) : say("AwakeScreen.offNever")
    }
}
