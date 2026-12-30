import Foundation

package struct LocalUpdate: Sendable {
    private let folder: URL, kept: URL, log: URL
    package init(base: URL = Paths.base) {
        folder = base.appending(path: "updates")
        kept = folder.appending(path: "was.app"); log = folder.appending(path: "installer.jsonl")
    }

    package var was: String? {
        (try? Data(contentsOf: kept.appending(path: "Contents/Info.plist"))).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }?["CFBundleVersion"] as? String
    }
    package func forget() { try? FileManager.default.removeItem(at: kept) }

    /// One try. The app decides whether to ask again.
    package func run(_ app: URL, withWas: Bool, sleep: () async -> Void = { try? await Task.sleep(for: .seconds(1)) }) async -> InstallerEnd? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]); try? FileManager.default.removeItem(at: log)
        guard InstallerRun.start(app, options: withWas ? ["--was", kept.path] : [], log: log) else { return nil }
        for _ in 0..<300 {
            await sleep()
            if let end = (try? String(contentsOf: log, encoding: .utf8)).flatMap(InstallerEnd.read) { return end }
        }
        return nil
    }
}
