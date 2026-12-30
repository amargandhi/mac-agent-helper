import Foundation

/// One place a person can look for: a page, a part of one or a setting. It is a plain list, made once in the reader's language, and any screen can search it.
public struct FindEntry: Codable, Sendable, Hashable, Identifiable {
    /// What a link says, the same names as `--open` and the notifications use.
    public var link: String
    public var title: String
    /// Where it is, such as "Settings" or "Extras".
    public var place: String
    /// Usual words for it that are not in its title.
    public var words: [String]
    /// A setting on a page. It comes after the pages.
    public var isSetting: Bool
    public var id: String { link + "|" + title }
    public init(link: String, title: String, place: String, words: [String] = [], isSetting: Bool = false) { self.link = link; self.title = title; self.place = place; self.words = words; self.isSetting = isSetting }
}
public enum FindIndex {
    /// Without case, accents or width, so ＶＰＮ and vpn are one.
    static func plain(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Every word that was typed has to be there. The title counts first, then its other words, then where it is. The same page is not said twice for one title.
    public static func search(_ text: String, in all: [FindEntry], most: Int = 20) -> [FindEntry] {
        let asked = plain(text).split(whereSeparator: \.isWhitespace).map(String.init); guard !asked.isEmpty else { return [] }
        func rank(_ e: FindEntry) -> Int? {
            let title = plain(e.title), words = e.words.map(plain), place = plain(e.place); var worst = 0
            for a in asked {
                let isLong = a.count > (a.allSatisfy(\.isASCII) ? 2 : 1)      // two signs are a whole word in Chinese and Japanese
                let r: Int? = title == a ? 0 : title.hasPrefix(a) ? 1 : title.contains(" " + a) ? 2 : words.contains { $0 == a } ? 3 : words.contains { $0.hasPrefix(a) } ? 4 : title.contains(a) ? 5 : isLong && words.contains { $0.contains(a) } ? 6 : isLong && place.contains(a) ? 7 : nil
                guard let r else { return nil }; worst = max(worst, r)
            }
            return worst * 2 + (e.isSetting ? 7 : 0)      // a setting comes after a page that is called so or known by that word
        }
        var seen = Set<String>()
        return all.enumerated().compactMap { i, e in rank(e).map { ($0, i, e) } }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2).filter { seen.insert($0.id).inserted }.prefix(most).map(\.self)
    }
}
