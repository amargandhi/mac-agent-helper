import SwiftUI
import HelperCore

/// What a chart of the past asks for a provider's colour. The colours, and the choice in Settings, are in `Hue`.
enum ProviderInk {
    static func color(_ p: Provider?) -> Color { color(p.map { Hue.of($0) } ?? .plain) }
    /// A model made by somebody else than the tool it ran in has its maker's colour.
    static func color(_ brand: Brand?, _ p: Provider?) -> Color { color(Hue.of(brand: product(brand, p)?.id)) }
    static func product(_ brand: Brand?, _ p: Provider?) -> Brand? {
        let own = p.map(Brand.of); guard let brand, brand.isKnown, brand.maker != own?.maker else { return own }
        return brand.kind == .provider ? brand : Brand.providers.first { $0.maker == brand.maker } ?? own
    }
    /// Ink and grey belong to the total and to the period before. A maker whose own colour is black or grey has none of its own in a chart.
    static func isGrey(_ brand: Brand?, _ p: Provider?) -> Bool { let b = Colours.both(Hue.of(brand: product(brand, p)?.id)); return min(b.light.chroma, b.dark.chroma) < 0.05 }
    private static func color(_ h: Hue) -> Color { h.solid }
    static let pale = Hue.paleness
}
