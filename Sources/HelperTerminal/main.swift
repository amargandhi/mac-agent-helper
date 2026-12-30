import Darwin
import HelperLink

/// The second UI. It uses nothing but the public part of HelperLink, and shows states and limits only.
func stop(_ line: String, _ code: Int32) -> Never { fputs(line + "\n", stderr); exit(code) }
func word(_ p: Problem) -> String { p.code.rawValue + " " + p.reason.rawValue }

let client = Client()
do {
    switch Array(CommandLine.arguments.dropFirst()) {
    case []:
        let reply = try await client.read(.summary)
        if let p = reply.problem { throw p }
        if let picture = reply.value { for line in lines(picture) { print(line) } }
    case ["--watch"]:
        for try await reply in client.changes(.summary) {
            // One that can pass is said once, and the picture comes again when the helper does.
            if let p = reply.problem { fputs(word(p) + "\n", stderr) }
            else if let picture = reply.value { for line in lines(picture) { print(line) }; fflush(stdout) }
        }
    default: stop("Usage: HelperTerminal [--watch]", 2)
    }
} catch let p as Problem { stop(word(p), p.code.exit)
} catch { stop(ErrorCode.failed.rawValue + " " + Reason.unreadable.rawValue, ErrorCode.failed.exit) }
