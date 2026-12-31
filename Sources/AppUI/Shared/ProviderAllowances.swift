import SwiftUI
import HelperCore

/// Rows stay local to the Mac that answered. Two signed-in tools might
/// represent one subscription, so there is deliberately no sum across Macs.
struct AllowanceRow: Identifiable, Equatable {
    let macID: String, mac: String, reading: ProviderAllowance, live: Bool
    let current: [LimitWindow], reset: Set<String>
    var id: String { macID + "/" + reading.id }
    var brand: Brand { Self.provider(of: reading.product).map(Brand.of) ?? Brand[reading.product] ?? .unknown(reading.title) }
    var icon: Brand { Self.provider(of: reading.product).map(Brand.icon(of:)) ?? brand }
    var title: String {
        let name = reading.title + (reading.slot > 1 ? " · \(reading.slot)" : "")
        return PanelWords.join([name, reading.plan.map { HelperCore.Text.safe($0, max: 32) }])
    }
    var leading: LimitWindow? { current.first { $0.id == "overall" } ?? current.max { ($0.usedPercent ?? 0) < ($1.usedPercent ?? 0) } }
    /// The provider whose own allowance this is. Every product read so far is one now: this second-class row is only for one that is not.
    static func provider(of product: String) -> Provider? { Provider(rawValue: product) }
    /// Not for a provider that is drawn first-class: once it has accounts, its allowance is in them, with bars and graphs, and is never shown twice.
    /// Hidden providers have no rows: `ProvidersShown.fleet` has taken them out already.
    static func rows(_ fleet: FleetSnapshot?, down: Bool, now: Date) -> [Self] {
        guard let fleet else { return [] }
        let drawn = Set(fleet.accounts.map(\.provider))
        return fleet.macs.flatMap { m in
            let live = !down && m.state == .live
            return (m.allowances ?? []).filter { provider(of: $0.product).map { !drawn.contains($0) } ?? true }.map { row in
                Self(macID: m.id, mac: HelperCore.Text.safe(m.title), reading: row, live: live,
                     current: live ? row.windows.filter { row.isCurrent($0, at: now) } : [],
                     reset: Set(row.windows.filter { $0.resetPassed(at: now) }.map(\.id)))
            }
        }
    }

    var note: String {
        if !live { return say("Allowance.offline") }
        if reading.source == "cli" {
            if reading.product == "grok" { return say("Allowance.grok") }
            if reading.product == "muse" { return say("Allowance.muse") }
        }
        return say("Allowance.t3")
    }

    static func label(_ window: LimitWindow) -> String {
        switch window.id {
        case "weekly": say("Allowance.weekly")
        case "session": say("Allowance.session")
        case "monthly": say("Allowance.monthly")
        case "overall": say("Allowance.overall")
        case "auto": "Auto"
        case "api": "API"
        case "chat": say("Allowance.chat")
        case "premium": say("Allowance.premium")
        default: say("Allowance.plan")
        }
    }

    static func time(_ at: Date) -> String {
        at.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(Figures.locale))
    }

    var detail: String {
        let source = reading.source == "t3" ? "T3 Code" : "CLI"
        guard let at = reading.checkedAt else { return mac }
        return PanelWords.join([mac, source, Self.time(at)])
    }
}

struct ProviderAllowances: View {
    let rows: [AllowanceRow], left: Bool
    @State private var expanded = true

    var body: some View {
        if !rows.isEmpty {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(rows) { row in
                        Divider()
                        HStack(alignment: .top, spacing: 10) {
                            BrandIcon(brand: row.icon, size: 24).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: row.title).font(.body.weight(.medium))
                                Text(verbatim: row.detail).foregroundStyle(PanelLook.quiet).font(ChartType.small)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            VStack(alignment: .leading, spacing: 6) {
                                if row.reading.windows.isEmpty {
                                    Text(row.note).foregroundStyle(PanelLook.quiet).fixedSize(horizontal: false, vertical: true)
                                }
                                ForEach(row.reading.windows) { w in meter(row, w) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.accessibilityElement(children: .combine)
                    }
                }.padding(.top, 4)
            } label: {
                HStack {
                    Text(say("Allowance.title")).font(.headline)
                    if !expanded {
                        Text(verbatim: Figures.list(Array(Set(rows.map { $0.reading.title })).sorted()))
                            .foregroundStyle(PanelLook.quiet).lineLimit(1)
                    }
                    Spacer()
                    if expanded && rows.contains(where: { !$0.reading.windows.isEmpty }) {
                        Text(left ? PanelWords.leftColumn : PanelWords.usedColumn).font(ChartType.small).foregroundStyle(PanelLook.quiet)
                    }
                }
            }
            .padding(12).background(Look.ground, in: .rect(cornerRadius: 12, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.09)) }
        }
    }

    private func meter(_ row: AllowanceRow, _ w: LimitWindow) -> some View {
        let current = row.current.contains(w)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(AllowanceRow.label(w)).frame(minWidth: 65, alignment: .leading)
                if current, let percent = w.usedPercent {
                    ProgressView(value: left ? 100 - percent : percent, total: 100).tint(Hue.of(brand: row.brand.id).solid).accessibilityHidden(true)
                    Text(PanelWords.percent(left ? 100 - percent : percent)).monospacedDigit().frame(minWidth: 46, alignment: .trailing)
                } else {
                    Spacer()
                    Text(row.reset.contains(w.id) ? say("Allowance.reset") : say("Allowance.stale")).foregroundStyle(PanelLook.quiet)
                }
            }
            if let reset = w.resetsAt, current {
                Text(PanelWords.resets(AllowanceRow.time(reset))).font(ChartType.small).foregroundStyle(PanelLook.quiet)
            }
        }
    }
}

struct PanelAllowances: View {
    let rows: [AllowanceRow], left: Bool
    var body: some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                PanelHeading(say("Allowance.title"), end: left ? PanelWords.leftColumn : PanelWords.usedColumn)
                ForEach(rows) { row in
                    if let w = row.leading, let used = w.usedPercent {
                        HStack(spacing: 8) {
                            BrandIcon(brand: row.icon, size: 18).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: row.title).lineLimit(1)
                                Text(verbatim: PanelWords.join([row.mac, AllowanceRow.label(w)])).font(.caption).foregroundStyle(PanelLook.quiet).lineLimit(1)
                            }
                            Spacer()
                            Text(PanelWords.percent(left ? 100 - used : used)).monospacedDigit()
                        }.padding(.horizontal, PanelLook.pad).accessibilityElement(children: .combine).help(row.detail)
                    }
                }
            }
        }
    }
}
