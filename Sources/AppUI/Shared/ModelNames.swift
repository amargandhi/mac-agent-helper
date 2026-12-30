import Foundation

/// A model as its maker writes it, from the ID in the logs: "claude-opus-5-5" is Claude Opus 5.5. An ID of any other form stays as it is, and so do two that would read the same.
enum ModelNames {
    static func short(_ ids: [String]) -> [String: String] {
        let all = Dictionary(ids.map { ($0, name($0)) }) { a, _ in a }, times = all.values.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        return Dictionary(uniqueKeysWithValues: all.map { ($0, times[$1] == 1 ? $1 : $0) })
    }
    static func name(_ id: String) -> String {
        if let m = id.wholeMatch(of: #/claude-([a-z]+)-(\d{1,2})(?:-(\d{1,2}))?(?:-\d{8})?/#) { return "Claude \(m.1.capitalized) \(m.2)" + (m.3.map { "." + $0 } ?? "") }
        if let m = id.wholeMatch(of: #/claude-(\d)(?:-(\d))?-([a-z]+)(?:-\d{8})?/#) { return "Claude \(m.1)" + (m.2.map { "." + $0 } ?? "") + " " + m.3.capitalized }
        if let m = id.wholeMatch(of: #/gpt-(\d+(?:\.\d+)?)((?:-[a-z]+)*)/#) { return "GPT-\(m.1)" + words(m.2) }
        if let m = id.wholeMatch(of: #/(gemini|grok)-(\d+(?:\.\d+)?)((?:-[a-z]+)*)/#) { return "\(m.1.capitalized) \(m.2)" + words(m.3) }
        return id
    }
    private static func words(_ s: Substring) -> String { s.split(separator: "-").map { " " + $0.capitalized }.joined() }
}
