import Foundation
import HelperCore

/// `--on all`, or a few Macs with commas between them, for Keep awake and the VPN. The helper decides what may be for several and says what became of each.
enum Fleet {
    static let acts: Set = ["awake-set", "awake-mode", "vpn"]
    static func aim(_ verb: inout String, _ args: inout Arguments, _ on: String) throws {
        let to = args["on"] ?? .null
        if acts.contains(verb), on.contains(",") {
            let macs = on.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard macs.allSatisfy(safeMac), !macs.contains("all") else { throw usage("Invalid Mac name.") }
            args["on"] = .array(macs.map(JSONValue.string))
        }
        // `awake --on all` asks how the settings stand on each, which is known here.
        if verb == "awake", to == "all" {
            guard Set(args.keys).isSubset(of: ["on", "choices"]) else { throw usage("That is about one Mac. Name it with --on.") }
            verb = "fleet-settings"; args["on"] = nil; args["about"] = "awake"
        }
    }
}
