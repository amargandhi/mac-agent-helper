import Foundation

/// One reading in the menu bar, as a line of plain words: `kind of look window`, such as `used claude/ab12 ring week` or `cpu me`.
/// What stands at its first value is left out from the end, and `-` holds the place of one that is left out in the middle.
public struct StripItem: Hashable, Sendable, Identifiable {
    /// A new kind is one word here, one line in `about`, and its reading in the app's `StripFacts`.
    public enum Kind: String, Sendable, CaseIterable { case face, used, left, reset, pace, tokens, cost, agents, cpu, gpu, memory, temperature, free, battery, awake, vpn
        public enum About: Sendable { case all, limit, mac }
        /// Whose reading it is: everything together, an account or provider, or a Mac.
        public var about: About {
            switch self {
            case .face, .tokens, .cost, .agents: .all
            case .used, .left, .reset, .pace: .limit
            case .cpu, .gpu, .memory, .temperature, .free, .battery, .awake, .vpn: .mac
            }
        }
        /// It has a share of a whole, so it can be a bar or a ring as well.
        public var hasShare: Bool { switch self { case .used, .left, .reset, .pace, .cpu, .gpu, .memory, .temperature, .free, .battery: true; default: false } }
        /// It moves with every look at the processor, every 15 seconds while something works.
        public var isQuick: Bool { [.cpu, .gpu, .memory, .temperature].contains(self) }
    }
    public enum Look: String, Sendable, CaseIterable { case text, bar, ring }
    /// Which limit of an account. `most`: the one that is used most.
    public enum Window: String, Sendable, CaseIterable { case most, hours, week }
    public var kind: Kind
    /// An account id, a provider or `highest` for a limit, and a Mac id or `me` for a Mac. `me` is the Mac whose menu bar it is, so one choice is right on each.
    public var of: String
    public var look: Look, window: Window
    public static let me = "me", highest = "highest"
    public init(_ kind: Kind, of: String? = nil, look: Look = .text, window: Window = .most) {
        self.kind = kind; self.look = kind.hasShare ? look : .text; self.window = kind.about == .limit ? window : .most
        self.of = switch kind.about { case .all: ""; case .limit: of ?? Self.highest; case .mac: of ?? Self.me }
    }
    /// Nil: a kind or a word from a newer version. It is not drawn, and stays in the list.
    public init?(_ words: String) {
        let w = words.split(separator: " ", omittingEmptySubsequences: true).map { $0 == "-" ? nil : String($0) }
        func at(_ i: Int) -> String? { i < w.count ? w[i] : nil }
        guard (1...4).contains(w.count), let kind = at(0).flatMap(Kind.init) else { return nil }
        let look = at(2).map(Look.init) ?? .text, window = at(3).map(Window.init) ?? .most
        guard let look, let window, look == .text || kind.hasShare, window == .most || kind.about == .limit, kind.about != .all || w.count == 1 else { return nil }
        self.init(kind, of: at(1), look: look, window: window)
    }
    public var words: String {
        let first = kind.about == .limit ? Self.highest : Self.me
        var w = kind.about == .all ? [kind.rawValue] : [kind.rawValue, of == first ? "-" : of, look == .text ? "-" : look.rawValue, window == .most ? "-" : window.rawValue]
        while w.last == "-" { w.removeLast() }
        return w.joined(separator: " ")
    }
    public var id: String { words }
    public var isFace: Bool { kind == .face }
}

/// The row of readings in the menu bar, in the owner's order. The first one matters most: where there is no room, the last ones go first.
public struct MenuStrip: Codable, Sendable, Equatable {
    /// Kept as words, so an item of a newer version comes through an older one whole.
    public var words: [String]
    /// Two small lines instead of one. Nil is no.
    public var twoLines: Bool?
    /// Each provider in the owner's own colour. Nil is no: one colour, the menu bar's.
    public var coloured: Bool?
    public static let most = 24
    public init(_ items: [StripItem] = [StripItem(.face)], twoLines: Bool = false, coloured: Bool = false) { words = items.map(\.words); self.twoLines = twoLines ? true : nil; self.coloured = coloured ? true : nil }
    enum CodingKeys: String, CodingKey { case words = "items", twoLines = "two_lines", coloured }
    public var items: [StripItem] {
        get { var seen = Set<StripItem>(); return words.compactMap(StripItem.init).filter { seen.insert($0).inserted } }
        /// Those that this version does not know stay, behind the rest.
        set { let unknown = words.filter { StripItem($0) == nil }; words = newValue.map(\.words) + unknown }
    }
    /// The face alone, as it always was.
    public var isPlain: Bool { items == [StripItem(.face)] || items.isEmpty }
    /// Something in it comes from today's report, so the report is kept fresh for it, also while the panel is closed.
    public var needsToday: Bool { items.contains { [.tokens, .cost].contains($0.kind) } }

    /// `isOwn`: made here, so every word has to be known. Of one from another Mac or a newer version only the form is looked at.
    static func check(_ s: MenuStrip, isOwn: Bool, had: [String] = []) throws {
        guard (1...most).contains(s.words.count), Set(s.words).count == s.words.count else { throw CatalogueRules.no("Choose 1 to \(most) different items for the menu bar.") }
        for w in s.words {
            let parts = w.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            guard w.utf8.count <= 120, (1...8).contains(parts.count), parts.allSatisfy(CatalogueRules.panelID) else { throw CatalogueRules.no("\(CatalogueRules.q(w)) is not an item of the menu bar.") }
            if isOwn, StripItem(w) == nil, !had.contains(w) {
                throw CatalogueRules.no("\(CatalogueRules.q(w)) is not an item of the menu bar. An item is KIND OF LOOK WINDOW. KIND: \(StripItem.Kind.allCases.map(\.rawValue).joined(separator: ", ")). OF: an account id, a provider or highest for a limit, a Mac id or me for a Mac. LOOK: text, bar or ring. WINDOW: most, hours or week. A - keeps the first value.")
            }
        }
    }
}

extension CataloguePanel {
    /// Nil is not chosen: the face, and beside it what an earlier version called `beside`.
    public var strip: MenuStrip? {
        get { chart?.strip }
        set { var c = chart ?? .init(); c.strip = newValue; if newValue != nil { c.beside = nil }; keep(c) }
    }
    /// What the menu bar shows.
    public var menuStrip: MenuStrip {
        if let strip { return strip }
        let more: StripItem? = switch beside {
        case nil: nil
        case "highest": .init(.used)
        case "tokens": .init(.tokens)
        case let b?: b.hasPrefix("account:") ? .init(.used, of: String(b.dropFirst(8))) : nil
        }
        return MenuStrip([.init(.face)] + (more.map { [$0] } ?? []))
    }
}
