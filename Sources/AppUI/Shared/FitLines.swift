import AppKit
import SwiftUI

/// Text that ends at a whole word where only so many lines are shown. The system cuts in the middle of one.
enum FitLines {
    /// The text itself when it fits, or when the width is not known yet.
    static func cut(_ s: String, lines: Int, width: CGFloat, size: CGFloat = 13, spacing: CGFloat = 2, end: String = "…") -> String {
        guard width > 40, !fits(s, lines, width, size, spacing) else { return s }
        var ends: [String.Index] = []; let last = s.index(s.startIndex, offsetBy: min(s.count, Int(width / size * 3) * lines))
        s.enumerateSubstrings(in: s.startIndex..<last, options: [.byWords, .substringNotRequired]) { _, r, _, _ in ends.append(r.upperBound) }
        func most(_ n: Int, _ at: (Int) -> String.Index) -> Int { var lo = 0, hi = n; while lo < hi { let k = (lo + hi) / 2; if fits(String(s[..<at(k)]) + end, lines, width, size, spacing) { lo = k + 1 } else { hi = k } }; return lo }      // the first that does not fit
        let words = most(ends.count) { ends[$0] }; if words > 0 { return String(s[..<ends[words - 1]]) + end }
        // One word that is longer than the room.
        let n = most(s.distance(from: s.startIndex, to: last)) { s.index(s.startIndex, offsetBy: $0 + 1) }; return String(s.prefix(n)) + end
    }
    private static func fits(_ s: String, _ lines: Int, _ width: CGFloat, _ size: CGFloat, _ spacing: CGFloat) -> Bool {
        let p = NSMutableParagraphStyle(); p.lineSpacing = spacing; let font = NSFont.systemFont(ofSize: size), one = high("Ag國", font, p, 10_000)
        return high(s, font, p, width - 1) <= one * CGFloat(lines) + spacing * CGFloat(lines) + 1
    }
    private static func high(_ s: String, _ f: NSFont, _ p: NSParagraphStyle, _ width: CGFloat) -> CGFloat {
        NSAttributedString(string: s, attributes: [.font: f, .paragraphStyle: p]).boundingRect(with: .init(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).height
    }
}
/// Opens what was cut, and closes it again.
struct MoreButton: View {
    @Binding var isWhole: Bool
    var body: some View { Button { Motion.run(Motion.move) { isWhole.toggle() } } label: { Text(say(isWhole ? "Chats.less" : "Chats.whole")).font(ChartType.small).frame(minHeight: 28).contentShape(.rect) }.buttonStyle(.link).fixedSize().padding(.vertical, -6) }
}
