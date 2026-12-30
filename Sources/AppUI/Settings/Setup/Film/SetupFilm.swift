import SwiftUI

/// MAH, over a page of the set-up. Give it a width of 440 to 700 points: it takes the height that belongs to it, 380 to a width of 960.
/// Change `facts` and he goes on from where he is. It draws nothing behind him, so the window's own ground shows, and it takes no clicks.
/// In the scene "done" the picture grows over the whole window while the view keeps its place and size: put it above the page (`zIndex(1)`) and let nothing clip it.
struct SetupFilm: View {
    static let stage = CGSize(width: 960, height: 380), whole = CGSize(width: 960, height: 848)
    let facts: SetupFilmFacts
    /// One sentence for VoiceOver about this state.
    let says: String
    /// The film of this scene has come to its rest. For "done": he is in the menu bar, and the window can go.
    var rested: (SetupFilmFacts.Scene) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var isStill
    init(_ facts: SetupFilmFacts, says: String, rested: @escaping (SetupFilmFacts.Scene) -> Void = { _ in }) { self.facts = facts; self.says = says; self.rested = rested }
    var body: some View {
        FilmHost(facts: facts, isStill: isStill, rested: rested).aspectRatio(Self.stage.width / Self.stage.height, contentMode: .fit)
            .accessibilityElement(children: .ignore).accessibilityLabel(says).accessibilityAddTraits(.isImage).allowsHitTesting(false)
    }
}
