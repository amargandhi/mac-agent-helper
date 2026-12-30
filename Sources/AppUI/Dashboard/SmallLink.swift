import SwiftUI

/// A link among small words. It looks as high as its line, and can be pressed a little above and below it.
struct SmallLink: View {
    let title: String, action: () -> Void
    init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }
    var body: some View {
        Button(action: action) { Text(title).font(ChartType.small).frame(minHeight: 28).contentShape(.rect) }.buttonStyle(.link).padding(.vertical, -6)
    }
}
