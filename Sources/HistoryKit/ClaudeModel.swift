import Foundation
import HelperCore

/// These are spellings of the same model. Never price an unknown release as the nearest one.
enum ClaudeModel {
    private static let spelling = try! NSRegularExpression(pattern:
        #"^(?:(?:bedrock|vertex(?:_ai)?|anthropic|publishers/anthropic/models)[/:])*(?:(?:(?:us|eu|apac|global|au|jp)\.)?anthropic\.)?(?:claude-)?(fable|mythos)-5(?:[.-]([12]))?(?:[-@](20\d{6}|20\d\d-\d\d-\d\d))?(?:-v1:0)?(?:\[1m\]|-fast|\[fast\]|-(?:low|medium|high|xhigh|max|thinking))*$"#)
    static func resolve(_ raw: String) -> (name: String, fast: Bool)? {
        guard raw.utf8.count <= 256 else { return nil }
        var s = raw.lowercased()
        if let publisher = s.range(of: "/publishers/anthropic/models/") {
            s = String(s[publisher.upperBound...])
        } else if let foundation = s.range(of: ":foundation-model/"), s.hasPrefix("arn:aws:bedrock:") {
            s = String(s[foundation.upperBound...])
        }
        guard s.contains("fable") || s.contains("mythos"),
              let match = spelling.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let family = Range(match.range(at: 1), in: s) else { return nil }
        let minor = Range(match.range(at: 2), in: s).map { "-" + String(s[$0]) } ?? ""
        let name = "claude-\(s[family])-5" + minor
        // Another day is another release, at a price nobody has looked up.
        if let day = Range(match.range(at: 3), in: s), Catalogue.builtIn.model(name)?.prices.first?.from.text.filter(\.isNumber) != s[day].filter(\.isNumber) { return nil }
        return (name, s.contains("-fast") || s.contains("[fast]"))
    }
}
