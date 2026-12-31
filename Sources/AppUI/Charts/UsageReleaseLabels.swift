import SwiftUI
import HelperCore
import struct SwiftUI.Text

/// Keep a label on its date, clamping only at the edges. Try the other row before
/// grouping neighbours. Re-measure after each merge, including the count.
struct ReleaseLabel: Identifiable {
    struct Item {
        let model: UsageRelease, date: Date, index: Int, x: CGFloat
        var brand: Brand { Brand.maker(ofModel: model.name) ?? Brand.of(model.provider) }
        var detail: String { PanelWords.join([date.formatted(Figures.date.day().month(.abbreviated).year()), model.name]) }
    }
    let items: [Item], frame: CGRect
    var id: String { items[0].model.id }
    var title: String { Self.title(items) }
    private static func title(_ items: [Item]) -> String {
        items[0].model.name + (items.count > 1 ? " +\(items.count - 1)" : "")
    }

    static func place(_ marks: [UsageRelease.Mark], stops: [Double], width: CGFloat) -> [Self] {
        guard width > 0 else { return [] }
        var groups = marks.flatMap { mark -> [[Item]] in
            guard stops.indices.contains(mark.index), (0...1).contains(stops[mark.index]) else { return [] }
            return mark.models.map { [Item(model: $0, date: mark.date, index: mark.index, x: width * stops[mark.index])] }
        }
        var result: [Self] = []
        var i = 0
        while i < groups.count {
            let group = groups[i]
            let w = min(width, ChartType.width(title(group)) + 34)
            let left = min(width - w, max(0, group[0].x - w / 2))
            let frames = [26, 0].map { CGRect(x: left, y: CGFloat($0), width: w, height: 22) }
            if let frame = frames.first(where: { rect in
                !result.contains { $0.frame.insetBy(dx: -6, dy: 0).intersects(rect) }
            }) {
                result.append(Self(items: group, frame: frame))
                i += 1
            } else {
                let extra = groups.remove(at: i)
                i -= 1
                groups[i] += extra
                result.removeLast()
            }
        }
        return result
    }
}

/// The labels sit outside ChartInput's hit area, so hovering a model never
/// covers it with a value tooltip. Each dot stays at its own date.
struct UsageReleaseLabels: View {
    let labels: [ReleaseLabel], select: (Int) -> Void
    static func height(for labels: [ReleaseLabel]) -> CGFloat {
        labels.isEmpty ? 0 : labels.contains { $0.frame.minY == 0 } ? 58 : 32
    }
    var height: CGFloat { Self.height(for: labels) }

    var body: some View {
        GeometryReader { g in
            ForEach(labels) { label in
                ForEach(label.items, id: \.model.id) { item in
                    Circle().fill(.secondary).frame(width: 5, height: 5)
                        .position(x: item.x, y: g.size.height - 3).accessibilityHidden(true)
                }
                ReleaseBadge(label: label, select: select)
                    .position(x: label.frame.midX, y: label.frame.midY + height - 58)
            }
        }
        .frame(height: height)
    }
}

private struct ReleaseBadge: View {
    let label: ReleaseLabel, select: (Int) -> Void
    @State private var open = false

    var body: some View {
        let first = label.items[0], detail = label.items.map(\.detail).joined(separator: "\n")
        Button {
            if label.items.count == 1 { select(first.index) } else { open.toggle() }
        } label: {
            HStack(spacing: 5) {
                BrandIcon(brand: first.brand, size: 16).allowsHitTesting(false)
                Text(verbatim: label.title).font(ChartType.small).monospacedDigit().lineLimit(1)
            }
            .frame(width: label.frame.width, height: label.frame.height)
            .background(.primary.opacity(0.06), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(PanelWords.join([say("Usage.announcements"), detail]))
        .help(detail)
        .keyboardPopover(isPresented: $open, arrowEdge: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(label.items, id: \.model.id) { item in
                        Button {
                            select(item.index)
                            open = false
                        } label: {
                            HStack {
                                BrandIcon(brand: item.brand, size: 16)
                                Text(verbatim: item.detail)
                            }.frame(minHeight: 24).contentShape(.rect)
                        }.buttonStyle(.plain).accessibilityLabel(item.detail)
                    }
                }
            }.frame(width: 300, height: min(250, CGFloat(label.items.count) * 28)).padding(12)
        }
    }
}
