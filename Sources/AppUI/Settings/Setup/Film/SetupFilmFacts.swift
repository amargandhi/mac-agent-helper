import Foundation

/// What is true now. The pages say it and the film only shows it: a light goes on when that Mac answers, and he is glad when set-up is finished.
struct SetupFilmFacts: Equatable, Sendable {
    /// Which picture stands over the page. Going from one to the next, or back, is played by the film itself.
    enum Scene: String, CaseIterable, Sendable { case hello, macs, copies, agents, done, away }
    enum Shape: String, CaseIterable, Sendable { case macBook, mini, studio, iMac }
    struct Mac: Equatable, Identifiable, Sendable {
        var id: String, shape: Shape
        /// Its light. This Mac's is always on.
        var answers: Bool
    }
    /// One place for all, a place on each, or only this Mac in the picture.
    enum Place: String, CaseIterable, Sendable { case together, each, onlyThisMac }
    /// What the film "away" waits for.
    enum Missing: Equatable, Sendable { case drive, mac(Shape) }

    var scene: Scene
    /// This Mac first, then the others in the order they were found. Only those that take part: a Mac that is not ticked is not in the list. Five at most are drawn.
    var macs: [Mac] = [.init(id: "this", shape: .macBook, answers: true)]
    var place = Place.together
    /// 0 read only, 1 run tasks, 2 manage.
    var level = 1
    /// Set-up is really finished. The film "done" waits for it.
    var isFinished = false
    /// Install was pressed: in "hello" he nods and waits beside the chats.
    var isInstalling = false
    /// Copies are kept, so a first copy goes into the drive in the film "done". Without it he only says goodbye and moves to the menu bar.
    var keeps = true
    var missing = Missing.drive
    /// What was missing is there again.
    var isBack = false
    init(_ scene: Scene) { self.scene = scene }
}
extension SetupFilmFacts.Shape {
    /// From the symbol the rest of the app knows a Mac by.
    init(symbol: String) { self = symbol == Symbols.macMini ? .mini : symbol == Symbols.macStudio || symbol == Symbols.macPro ? .studio : symbol == Symbols.laptop ? .macBook : .iMac }
}
