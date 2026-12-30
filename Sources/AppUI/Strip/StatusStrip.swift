import AppKit
import HelperCore

/// The row of readings in the real menu bar item. It draws when a shown value has changed and at no other time, and has no clock of its own.
@MainActor public final class StatusStrip {
    private let item: NSStatusItem, face: FacePlayer, model: AppModel
    private var shown = StripPicture(cells: [StripCell(item: .init(.face))]), last: (all: StripPicture, room: Double?)?, chosen: [StripItem] = [], stays = 0, loads: Task<Void, Never>?
    /// How often the readings changed what is in the menu bar. For the tests and the measuring run.
    public private(set) var drawings = 0
    /// Something that is not a reading made another drawing right: the product icons were found.
    public var needsAnother: (() -> Void)?
    public init(item: NSStatusItem, face: FacePlayer, model: AppModel) { self.item = item; self.face = face; self.model = model }

    /// A processor, memory or graphics reading is looked at with the helper's own 15 seconds. Everything else has the icon's minute.
    public static func every(_ p: CataloguePanel) -> TimeInterval { p.menuStrip.items.contains { $0.kind.isQuick } ? 15 : 65 }

    /// After each reading, before the face is told what to do. `words`: what the face says.
    /// `isHidden`: macOS does not show the item. If it has no place either, there was no room for all of it, and the first item is tried alone.
    public func draw(_ state: MenuBarState, now: Date = Date(), isHidden: Bool = false, room given: Double? = nil) {
        let all = StripFacts(model, now: now).picture, room = given ?? self.room ?? (isHidden ? 0 : nil)
        findIcons(all)
        if let button = item.button { Self.describe(button, state, all) }
        var next = shown
        if last?.all != all || last?.room != room { last = (all, room); next = fitted(all, room) }
        let isNew = next != shown, before = face.given; shown = next
        if isNew { settle() }
        face.show(state)
        if isNew, face.given == before { face.again() }
        if isNew { drawings += 1 }
    }
    /// Keep all chosen readings available even when only the first fits. AppKit can change either property independently.
    static func describe(_ button: NSButton, _ state: MenuBarState, _ all: StripPicture) {
        let words = all.isPlain ? state.words : PanelWords.join([state.words, all.spoken])
        if button.accessibilityLabel() != words { button.setAccessibilityLabel(words) }
        if button.toolTip != words { button.toolTip = words }
    }
    private func fitted(_ all: StripPicture, _ room: Double?) -> StripPicture {
        let items = all.cells.map(\.item), stay = StripRoom.fitting(items, room: room, now: items == chosen ? stays : nil) { Self.width(all.only($0)) }
        chosen = items; stays = stay.count
        if model.stripLeftOut != items.count - stays { model.stripLeftOut = items.count - stays }
        return all.only(stay)
    }
    private func settle() {
        let isPlain = shown.isPlain, p = shown
        face.frame = isPlain ? nil : { StripDrawing.image(p, face: $0) }; face.isAway = !p.hasFace
        let width = Self.width(p); if item.length != width { item.length = width }
    }
    /// The face alone keeps the width it always had. A row has the same space on both sides.
    static func width(_ p: StripPicture) -> CGFloat { p.isPlain ? MenuBarIcons.width : StripDrawing.layout(p).width + 6 }

    /// From the item's right end to the notch, on the screen where it is least. macOS gives an item with no room a place outside, and then nobody can say.
    private var room: Double? {
        guard let w = item.button?.window, w.frame.width > 0 else { return nil }
        return StripRoom.room(rightEnd: w.frame.maxX, screens: NSScreen.screens.map { s in .init(from: s.frame.minX, to: s.frame.maxX, notchEnds: s.auxiliaryTopRightArea.map { Double($0.minX) }) })
    }
    private func findIcons(_ p: StripPicture) {
        guard loads == nil, p.cells.contains(where: { if case .brand = $0.sign { true } else { false } }) else { return }
        loads = Task { [weak self] in await ProviderIcons.shared.prepare(); self?.needsAnother?() }
    }
}
extension StripPicture {
    func only(_ ids: [Int]) -> StripPicture { var p = self; p.cells = ids.map { cells[$0] }; return p }
}
