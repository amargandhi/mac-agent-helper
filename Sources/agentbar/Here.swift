import Foundation
import HelperCore

extension Options {
    /// `here` alone is a question: which Macs there are, with how long each was said to stay.
    mutating func hereCommand(_ now: Date) throws -> (verb: String, args: Arguments) {
        guard let word = pop() else { words = ["macs"]; return ("show", [:]) }
        switch word {
        case "end": return ("here", ["action": "end"])
        case "for": return ("here", ["action": "say", "for_s": .number(Double(try seconds(required("time", positional: true))))])
        case "until":
            let s = try required("time", positional: true), end = try isoTime(s, now: now, next: true)      // also checks it
            return ("here", ["action": "say"].merging(has("on") && s.count == 5 ? ["until_local": .string(s)] : ["until": .string(end)]) { a, _ in a })      // on another Mac it is that Mac's clock
        default: throw usage("Say until when.", "MacAgentHelper here until 16:00, here for 3h, or here end")
        }
    }
}
