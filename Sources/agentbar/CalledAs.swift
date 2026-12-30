import Foundation
import HelperCore

/// The name this program was started by. Two callers know only the first one: a Mac that has not been updated, and a start hook from before.
/// Both check what they get for that name, so they hear it. Everybody else reads the present name, whichever they typed.
enum CalledAs {
    static func isEarlier(_ path: String = CommandLine.arguments.first ?? "") -> Bool { (path as NSString).lastPathComponent == CommandName.earlier }
    static func earlier(_ s: String) -> String { s.replacingOccurrences(of: CommandName.now + " ", with: CommandName.earlier + " ") }
    /// An answer for another Mac. One that has not been updated has no command by the present name, and adds `--on` only to the earlier one. Without that a next step would change the wrong Mac.
    static func heard(_ a: Answer, by peer: String?, verb: String, asEarlier: Bool = isEarlier()) -> Answer {
        guard asEarlier, peer != nil else { return a }
        var a = a; a.text = earlier(a.text); a.next = a.next.map(earlier); if var e = a.error { e.message = earlier(e.message); e.fix = e.fix.map(earlier); a.error = e }
        if verb.hasPrefix("setup") || ["access", "activity"].contains(verb) { a.data = a.data.map(steps) }
        return a
    }
    private static func steps(_ v: JSONValue) -> JSONValue {
        switch v {
        case .array(let l): .array(l.map(steps))
        case .object(let o): .object(o.reduce(into: [:]) { out, e in out[e.key] = if ["next", "how", "undo"].contains(e.key), let s = e.value.string { .string(earlier(s)) } else { steps(e.value) } })
        default: v
        }
    }
}
