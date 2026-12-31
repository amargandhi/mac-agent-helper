/// The SHA-256 of the engine and of its sandbox rules, from the build that was reviewed (Engine/tunnel/SHA256SUMS), and the hash macOS gives the engine's code (`codesign -dvvv`, CDHash). Signing the engine again changes the first and the last.
enum EngineSum {
    static let engine: String? = "3f5c25253da54b9a8b9ba2230451edf14bde29e055ff202c51825797dc86f940", rules: String? = "4cb4f971e6d08d7d0be37c5fbb8fab3246cd06b49876712b17b3d7a9a5d1a298"
    static let code: String? = "1de7c2b5b3e7e404048cb9fa8311943be8b73a8b"
}
