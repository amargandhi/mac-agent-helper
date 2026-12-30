import SwiftUI

/// Every picture of the menu bar icon at its real size and four times larger. For pictures only.
public struct MenuBarSheet: View {
    public init() {}
    private static let all: [[(MenuBarDrawing, String)]] = [
        [(.mark(.idle), "At rest"), (.mark(.working), "Working"), (.mark(.unknown), "Not known"), (.mark(.attention), "Needs you")],
        [(.number(0), "0"), (.number(4), "4"), (.number(10), "More than 9"), (.ring(24, isPartial: false), "24%"), (.ring(97, isPartial: true), "97%, some unknown"), (.ring(nil, isPartial: true), "Unknown")],
    ]
    public var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(Self.all.indices, id: \.self) { i in HStack(alignment: .top, spacing: 26) { ForEach(Self.all[i], id: \.1) { d, name in VStack(spacing: 8) { both(d); Text(name).foregroundStyle(.secondary).fixedSize() } } } }
        }
        .font(.subheadline).padding(24)
    }
    private func both(_ d: MenuBarDrawing) -> some View {
        let i = MenuBarIcon.image(d)
        return HStack(spacing: 10) { ForEach([1.0, 4], id: \.self) { s in Image(nsImage: i).renderingMode(.template).resizable().scaledToFit().frame(width: 18 * s, height: 18 * s) } }.fixedSize()
    }
}
