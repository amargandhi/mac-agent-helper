import SwiftUI

/// The scrolling part over the footer. The part above gives way first, so the footer is always on show, and while the
/// window grows or shrinks it rides on its lower edge.
struct PanelStack: Layout {
    var maxHeight: CGFloat, width: CGFloat
    /// While a place in the list opens or closes the footer stands right under the list. Should the window's edge come a moment late, the footer stays whole at the edge and the list goes under it.
    var isTied = false
    private func heights(_ s: Subviews) -> (middle: CGFloat, bottom: CGFloat) {
        let p = ProposedViewSize(width: width, height: nil), bottom = s[1].sizeThatFits(p).height
        return (min(s[0].sizeThatFits(p).height, max(80, maxHeight - bottom)), bottom)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let h = heights(subviews)
        guard let offered = proposal.height, offered.isFinite, offered > h.bottom else { return CGSize(width: width, height: h.middle + h.bottom) }
        return CGSize(width: width, height: offered)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let h = heights(subviews), bottom = h.bottom, room = max(0, b.height - bottom), middle = isTied ? min(h.middle, room) : room
        subviews[0].place(at: b.origin, proposal: .init(width: b.width, height: middle))
        subviews[1].place(at: .init(x: b.minX, y: b.minY + middle), proposal: .init(width: b.width, height: bottom))
    }
}
