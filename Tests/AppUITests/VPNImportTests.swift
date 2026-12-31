import Foundation
import Testing
import HelperCore
@testable import AppUI

/// The app reads the file the person chose and sends its bytes: macOS lets the app open it, not the helper.
@Suite struct VPNImportTests {
    @Test func theAppSendsWhatItRead() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "vpn-import-" + UUID().uuidString.prefix(6)); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: dir) }
        let small = dir.appending(path: "made-up.conf"), big = dir.appending(path: "big.conf"), text = Data("[Interface]\nAddress = 10.0.0.2/32\n".utf8)
        try text.write(to: small); try Data(count: VPNImport.most + 1).write(to: big)
        let a = await VPNImport.args(small)
        #expect(a["content"]?.string.flatMap { Data(base64Encoded: $0) } == text && a["name"] == "made-up.conf" && a["path"] == nil)
        #expect(await VPNImport.args(big) == ["path": .string(big.path(percentEncoded: false))])      // too large to be one: the helper says what is wrong
        #expect(await VPNImport.args(dir.appending(path: "gone.conf"))["path"] != nil)
    }
}
