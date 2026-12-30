import Foundation
import HelperCore

let newModelHelp = """
MacAgentHelper setup scan [FOLDER] [--include-shared] [--all] [--json]    old models, commands, paths and rules in your instruction files
MacAgentHelper changes [--days 30] [--local] [--json]    when tool versions, default models and Codex's model list changed, on each Mac. --local: only this one
MacAgentHelper switch [FOLDER] [--product NAME] [--from-model ID] [--to-model ID] [--include-shared] [--local] [--all] [--json]    what a move to a new model touches, with the makers' notes and checks
Products: claude-code, claude-api, codex, openai-api, antigravity, gemini-api. Use a model's own id, such as claude-opus-5-6: a name like opus can mean any of them.
With a folder only that folder is read, and no other Mac is asked. --include-shared adds your shared rules, skills and settings, and the folders above it.
They only read. Findings are questions for a person. Rules on money, publishing, deleting, logins, privacy and asking are marked keep.
What counts as old is data: MacAgentHelper catalogue show --section stale
"""

extension Options {
    /// A folder is where the caller stands, not where the helper runs.
    mutating func newModelArguments(_ verb: String, _ a: inout Arguments, json: Bool) throws {
        if verb == "changes" {
            if let d = take("days") { guard let n = Double(d), (1...365).contains(n) else { throw usage("--days must be from 1 to 365.") }; a["days"] = .number(n) }
            if try flag("local") { a["local"] = true }; return
        }
        var path: String?
        if let f = pop() { guard !f.allSatisfy(\.isWhitespace) else { throw usage("The folder has no name.") }; path = URL(fileURLWithPath: (f as NSString).expandingTildeInPath).standardizedFileURL.path }
        // Sent together as one value: a helper that does not know these refuses it, and never reads more than was asked for.
        var review: Arguments = [:]
        if try flag("include-shared") { review["include_shared"] = true }
        if verb == "switch" {
            if let p = take("product") { guard ToolProduct(rawValue: p) != nil else { throw usage("Unknown product.", "Choose \(ToolProduct.allCases.map(\.rawValue).joined(separator: ", ")).") }; review["product"] = .string(p) }
            for k in ["from-model", "to-model"] { if let m = take(k) { review[k.replacingOccurrences(of: "-", with: "_")] = .string(m) } }
            if try flag("local") { review["local"] = true }
        }
        if review["include_shared"] != nil, path == nil { throw usage("--include-shared goes with a folder. Without one the shared files are read anyway.") }
        if !review.isEmpty { review["path"] = path.map { .string($0) } ?? .null; a["folder"] = .object(review) } else if let path { a["folder"] = .string(path) }
        if try flag("all") { a["all"] = true }; if verb == "setup-scan", json { a["full"] = true }
        a["timeout_s"] = 60
    }
}
