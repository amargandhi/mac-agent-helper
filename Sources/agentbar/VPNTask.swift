import Foundation
import HelperCore

/// The command and its arguments stay in this process. Only a normal VPN check goes to the helper.
enum VPNTask {
    static func launch(_ args: [String], ask: (Request) throws -> Answer,
                       portFor: (UInt16) throws -> UInt16,
                       start: ([String], [String: String]) throws -> Void) throws {
        guard args.count >= 3, let app = VPNApp(rawValue: args[0].lowercased()), app.takesVariables,
              args[1] == "--", !args[2].isEmpty, !args[2].hasPrefix("-") else {
            throw usage("Name the app whose choices to use, then -- and the command.", "MacAgentHelper vpn task claude -- claude")
        }
        let request = Request(verb: "vpn", args: ["action": "check", "timeout_s": 30],
                              caller: Caller(agent: "agent-helper", pid: getpid()))
        let answer = try ask(request)
        if let error = answer.error { throw error }
        guard [.complete, .partial].contains(answer.outcome),
              let data = answer.data, let report = try? Wire.decode(VPNReport.self, from: data),
              report.on, report.listening, [.on, .unknown].contains(report.state),
              let exit = report.exit, exit.same == false, exit.code == "US", exit.address != nil,
              (0...30).contains(Date().timeIntervalSince(exit.at)) else {
            throw Failure(.notMet, "No fresh, distinct US exit was confirmed. Nothing was started.", fix: "MacAgentHelper vpn check")
        }
        guard let selected = report.apps.first(where: { $0.id == app.id }), selected.chosen,
              let number = selected.port, let regular = UInt16(exactly: number), regular > 0 else {
            throw Failure(.notMet, "No VPN port is selected for \(app.title). Nothing was started.", fix: "MacAgentHelper vpn app \(app.id) on")
        }
        // A browser may be unconfirmed independently. A conflicting observation for this app matters.
        for check in report.checks where check.app == app.id && check.seenBy == "vendor" {
            guard check.through, check.route == .vpn, check.code == "US", check.address == exit.address else {
                throw Failure(.notMet, "The US route to \(check.vendor.title) was not confirmed. Nothing was started.", fix: "MacAgentHelper vpn check")
            }
        }
        let port = try portFor(regular)
        guard port != 0, !report.apps.contains(where: { $0.port == Int(port) }) else { throw unavailable }
        var env = VPNLaunch.variables(port: Int(port))
        for key in ["NO_PROXY", "no_proxy"] { env[key] = "" }
        for key in ["ALL_PROXY", "all_proxy"] { env[key] = env["HTTPS_PROXY"] }
        env["NODE_USE_ENV_PROXY"] = "1"
        try start(["/usr/bin/sandbox-exec", "-p", profile(port)] + args.dropFirst(2), env)
    }

    /// Restrict new outbound sockets in this process tree even if a client ignores its proxy.
    /// The only interpolated value is a port number. sandbox-exec fails closed if macOS refuses the profile.
    static func profile(_ port: UInt16) -> String {
        #"(version 1)(allow default)(deny network-outbound)(allow network-outbound (remote tcp "localhost:\#(port)"))"#
    }

    private static var unavailable: Failure {
        Failure(.notMet, "The helper did not provide a US task port. Nothing was started.", fix: "Check that the helper and command both support vpn task.")
    }

    static func portFor(_ regular: UInt16) throws -> UInt16 {
        let reply = Abandon.run("/usr/bin/curl", ["-qfsS", "--noproxy", "*", "--max-time", "3", "--max-filesize", "32",
            "http://127.0.0.1:\(regular)/us-task-port"], limit: 4, env: [:], errors: false)
        let prefix = "us-task-v1 "
        guard reply.ok, reply.out.hasPrefix(prefix), let port = UInt16(reply.out.dropFirst(prefix.count)) else { throw unavailable }
        return port
    }
}
