import Foundation

/// The plain name of a common error, found in what the agent wrote about it. What is not known for certain keeps the agent's own words.
enum StopKind: String, CaseIterable, Sendable {
    case signin, signing, disk, memory, permission, busy, conflict, command, file, timeout, network, tests, build
    /// The first that fits. Those that name one cause come before those that only say what did not work.
    private var signs: [String] {
        switch self {
        case .signin: ["publickey", "401 unauthorized", "not logged in", "not signed in", "login required", "authentication failed", "invalid api key", "token has expired"]
        case .signing: ["signing certificate", "signing identity", "code signing", "codesign", "provisioning profile", "errsecinternalcomponent"]
        case .disk: ["no space left", "disk full", "disk is full", "enospc", "not enough disk space"]
        case .memory: ["out of memory", "cannot allocate memory", "javascript heap"]
        case .permission: ["operation not permitted", "permission denied", "read-only file system", "eacces", "eperm"]
        case .busy: ["resource busy", "address already in use", "eaddrinuse", "database is locked", "index.lock"]
        case .conflict: ["merge conflict", "conflict (content)"]
        case .command: ["command not found", "no such command", "executable file not found"]
        case .file: ["no such file", "file not found", "enoent"]
        case .timeout: ["timed out", "deadline exceeded", "etimedout"]
        case .network: ["connection refused", "connection reset", "could not resolve host", "network is unreachable", "econnrefused", "econnreset", "enotfound", "host is down"]
        case .tests: ["tests failed", "test failed", "test suite failed", "failing tests"]
        case .build: ["build failed", "compilation failed", "failed to build", "does not compile", "compile error"]
        }
    }
    static func of(_ text: String) -> StopKind? { let t = text.lowercased(); return allCases.first { k in k.signs.contains(where: t.contains) } }
    var name: String {
        switch self {
        case .signin: say("Chats.error.signin"); case .signing: say("Chats.error.signing"); case .disk: say("Chats.error.disk"); case .memory: say("Chats.error.memory")
        case .permission: say("Chats.error.permission"); case .busy: say("Chats.error.busy"); case .conflict: say("Chats.error.conflict"); case .command: say("Chats.error.command")
        case .file: say("Chats.error.file"); case .timeout: say("Chats.error.timeout"); case .network: say("Chats.error.network"); case .tests: say("Chats.error.tests"); case .build: say("Chats.error.build")
        }
    }
}
