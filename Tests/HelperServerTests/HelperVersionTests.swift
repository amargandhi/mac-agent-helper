import Foundation
import Testing
@testable import HelperServer

/// The helper tells other Macs which version it is. It must say the version the app says, or every Mac looks behind after an update.
struct HelperVersionTests {
    @Test func theHelperSaysTheAppsVersion() throws {
        let plist = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "packaging/Info.plist")
        let info = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
        #expect(HelperServer.version == info["CFBundleShortVersionString"] as? String)
    }
}
