import ReplayKit
import SwiftUI

/// How a replay that is saved or shared looks. Kept on this Mac, as the choice belongs to its windows. `MacAgentHelper replay` has options of its own.
enum ReplayChoices {
    /// No dot in them: observing reads a dot as a path, and a button that is on the screen would not hear of a new choice.
    static let mascotKey = "replayShowsMascot", formatKey = "replayFormat"
    /// Until somebody chooses.
    static let showsMascot = true, automatic = ""
    /// What one click makes. Automatic, or anything unknown: an animation, and with Reduce Motion the still image.
    static func usual(_ kept: String, isStill: Bool) -> ReplayFormat { ReplayFormat(rawValue: kept) ?? (isStill ? .png : .gif) }
    /// Still read at the click and never before.
    static func card(_ read: @escaping @MainActor () throws -> ReplayCard, showsMascot: Bool) -> @MainActor () throws -> ReplayCard {
        return { var card = try read(); card.showsMascot = showsMascot; return card }
    }
}

struct ReplaysCard: View {
    @Environment(SettingsStore.self) private var store
    @AppStorage(ReplayChoices.mascotKey) private var showsMascot = ReplayChoices.showsMascot
    @AppStorage(ReplayChoices.formatKey) private var format = ReplayChoices.automatic
    var body: some View {
        let isPreview = store.model.isPreview, mascot = say("Settings.replay.mascot"), usual = say("Settings.replay.format")      // a picture shows what a new Mac has, and keeps nothing
        SettingsCard(say("Settings.replay")) {
            SettingsLine(mascot, icon: { EmptyView() }) {
                Toggle(mascot, isOn: isPreview ? .constant(ReplayChoices.showsMascot) : $showsMascot).toggleStyle(.switch).labelsHidden().controlSize(.small)
            }
            SettingsLine(usual, say("Settings.replay.format.what"), icon: { EmptyView() }) {
                Picker(usual, selection: isPreview ? .constant(ReplayChoices.automatic) : $format) {
                    Text(SettingsWords.automatic).tag(ReplayChoices.automatic)
                    Text(say("Settings.replay.format.moving")).tag(ReplayFormat.gif.rawValue)
                    Text(say("Settings.replay.format.still")).tag(ReplayFormat.png.rawValue)
                }.labelsHidden().fixedSize()
            }
        }
    }
}
