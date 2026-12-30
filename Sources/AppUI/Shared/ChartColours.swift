import Foundation
import HelperCore
import Observation
import Synchronization

struct ChartColours: Equatable, Sendable {
    var picked: [Hue.Family: UInt32] = [:]
    var accounts: [String: UInt32] = [:]

    init(_ values: [String: String]?) {
        for (key, value) in values ?? [:] {
            guard let rgb = Self.rgb(value) else { continue }
            if CatalogueRules.colourProducts.contains(key) {
                picked[Hue.Family(rawValue: key)] = rgb
            } else if key.hasPrefix("account:"), key.count > "account:".count {
                accounts[String(key.dropFirst("account:".count))] = rgb
            }
        }
    }

    static func rgb(_ value: String) -> UInt32? {
        guard value.utf8.count == 7, value.first == "#",
              value.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
        return UInt32(value.dropFirst(), radix: 16)
    }

    /// Every account's hue: a step of its provider's, the one it was given and keeps, whatever it is called and whoever comes after it.
    static func hues(_ accounts: [AccountUsage], own: [String: UInt32]) -> [String: Hue] {
        let steps = AccountShade.steps(accounts)
        return Dictionary(accounts.map { a in var hue = Hue.of(a.provider, steps[a.id] ?? 0); hue.own = own[a.id]; return (a.id, hue) }) { a, _ in a }
    }

    static func hex(_ rgb: UInt32) -> String { String(format: "#%06X", rgb) }
}

/// Chart data can be prepared off the main actor. Observe both maps as a single value
/// so a SwiftUI redraw always sees the provider and account choices from the same edit.
final class ChartColourStore: Observable, Sendable {
    private let observation = ObservationRegistrar()
    private let current = Mutex(ChartColours(nil))

    var value: ChartColours {
        observation.access(self, keyPath: \.value)
        return current.withLock { $0 }
    }

    @MainActor func replace(_ next: ChartColours) {
        guard current.withLock({ $0 != next }) else { return }
        observation.withMutation(of: self, keyPath: \.value) {
            current.withLock { $0 = next }
        }
    }
}
