import Foundation
import HelperCore

/// Names and IDs from a chat file, a shared drive or another Mac, as an agent reads them. One that looks like a name or an ID stands as it is.
/// Anything else is in quotes, like all outside text, so a sentence in its place is never read as one of ours. An older version on another Mac
/// may still send one, so this is done here, where it is said.
extension Say {
    static func id(_ s: String) -> String { Text.plainID(s, slash: true) ?? quote(s, max: 80) }
    /// A program, a model, a limit or a version: "T3 Code", "gpt-6.3-astra", "Week Opus", "27.3 (26D12)". At most two words, not counting those with a digit, or `words`.
    static func name(_ s: String, max: Int = 24, words: Int = 2) -> String {
        let t = Text.safe(s, max: max), parts = t.split(separator: " ")
        let fits = !t.isEmpty && t.utf8.allSatisfy { (97...122).contains($0 | 32) || (48...57).contains($0) || " -_.+():/,".utf8.contains($0) } && t.first?.isPunctuation == false
        return fits && parts.filter { !$0.contains(where: \.isNumber) }.count <= words ? t : quote(s, max: max)
    }
}
