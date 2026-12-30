/// The SHA-256 of the engine and of its sandbox rules, from the build that was reviewed (Engine/tunnel/SHA256SUMS), and the hash macOS gives the engine's code (`codesign -dvvv`, CDHash). Signing the engine again changes the first and the last.
enum EngineSum {
    static let engine: String? = "f8b048fd2163052d7ec7fa496831a51c7f7864c625edc127fa2f88d4eb32fff5", rules: String? = "4cb4f971e6d08d7d0be37c5fbb8fab3246cd06b49876712b17b3d7a9a5d1a298"
    static let code: String? = "9c27bb9296d2172d5fc293b101bdde06191c4bb5"
}
