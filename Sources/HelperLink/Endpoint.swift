import Foundation

public struct Endpoint: Sendable {
    public var home: URL
    private var given: URL?
    public var socket: URL { given ?? home.appending(path: "s") }
    public var signal: URL { home.appending(path: "signals/icon.json") }

    public init(home: URL) { self.home = home }
    package init(socket path: String) { let file = URL(filePath: path); home = file.deletingLastPathComponent(); given = file }
    public static var standard: Endpoint {
        if let h = ProcessInfo.processInfo.environment["AGENTHELPER_HOME"] { return Endpoint(home: URL(fileURLWithPath: h)) }
        return Endpoint(home: FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/AgentHelper"))
    }
}
