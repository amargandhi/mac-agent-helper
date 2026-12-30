import HelperCore

/// Shared folder names and paths are part of the exchange between Macs.
enum ProviderStores {
    static let usual = ProviderSpec.all.flatMap(\.chatFolders).map { ChatStore(id: $0.id, path: $0.path) }

    static func kind(_ id: String) -> String {
        ProviderSpec.storePrefixes.first(where: id.hasPrefix) ?? id
    }
}
