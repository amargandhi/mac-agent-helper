// swift-tools-version: 6.2
import PackageDescription
let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]
func kit(_ n: String, _ d: [Target.Dependency] = ["HelperCore"]) -> [Target] {
    [.target(name: n, dependencies: d, swiftSettings: v5), .testTarget(name: n + "Tests", dependencies: [.byName(name: n), "HelperCore"], swiftSettings: v5)]
}
let kits = ["UsageKit", "MacKit", "PowerKit", "StorageKit", "SyncKit", "BackupKit", "HistoryKit", "ProxyKit", "LinkKit"]
let package = Package(
    name: "AgentHelper", defaultLocalization: "en-GB", platforms: [.macOS("26.0")],
    products: [.executable(name: "AgentHelperApp", targets: ["AgentHelperApp"]), .executable(name: "agent-helperd", targets: ["agent-helperd"]), .executable(name: "agentbar", targets: ["agentbar"])],
    targets: [
        // Zstandard's compressor, so a masked Codex chat is packed again on a Mac without a zstd program.
        .target(name: "CZstd", exclude: ["README.md", "LICENSE", "SHA256SUMS"], cSettings: [.define("XXH_NAMESPACE", to: "ZSTD_"), .define("ZSTD_LEGACY_SUPPORT", to: "0"), .define("DEBUGLEVEL", to: "0")]),
        .target(name: "HelperLink", swiftSettings: v5),
        .target(name: "HelperCore", dependencies: ["HelperLink"], swiftSettings: v5, linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "HelperCoreTests", dependencies: ["HelperCore"], swiftSettings: v5),
        .target(name: "HelperFacts", dependencies: ["HelperCore", "HelperLink"], swiftSettings: v5),
        .executableTarget(name: "HelperTerminal", dependencies: ["HelperLink"], swiftSettings: v5),
        .testTarget(name: "HelperLinkTests", dependencies: ["HelperLink", "HelperTerminal", "HelperCore"], swiftSettings: v5),
        .target(name: "HelperCollection", dependencies: ["HelperCore"], swiftSettings: v5),
        .target(name: "HelperIntelligence", dependencies: ["HelperCore"], swiftSettings: v5),
        .target(name: "HelperOperations", dependencies: ["HelperCore"], swiftSettings: v5),
        .target(name: "HelperServer", dependencies: ["HelperCollection", "HelperIntelligence", "HelperOperations", "HelperCore", "HelperFacts"], swiftSettings: v5),
        .testTarget(name: "HelperServerTests", dependencies: ["HelperCollection", "HelperIntelligence", "HelperOperations", "HelperServer", "HelperCore", "BackupKit", "HistoryKit", "SyncKit", "HelperLink", "HelperFacts"], swiftSettings: v5),
        .executableTarget(name: "agent-helperd", dependencies: ["HelperCore", "HelperServer"] + kits.map { .byName(name: $0) }, swiftSettings: v5),
        .target(name: "ReplayKit", dependencies: ["HelperCore"], swiftSettings: v5),
        .testTarget(name: "ReplayKitTests", dependencies: ["ReplayKit", "HelperCore"], swiftSettings: v5),
        .executableTarget(name: "agentbar", dependencies: ["HelperCore", "ReplayKit"], swiftSettings: v5),
        .testTarget(name: "AgentbarTests", dependencies: ["agentbar", "HelperCore", "ReplayKit"], swiftSettings: v5),
        .target(name: "AppUI", dependencies: ["HelperCore", "HelperFacts", "ReplayKit"], resources: [.process("Languages"), .copy("Settings/Setup/Film/Films")], swiftSettings: v5),
        .testTarget(name: "AppUITests", dependencies: ["AppUI", "HelperCore", "ReplayKit"], resources: [.process("Languages")], swiftSettings: v5),
        .executableTarget(name: "AgentHelperApp", dependencies: ["AppUI", "HelperCore"], swiftSettings: v5),
    ] + kits.flatMap { kit($0, $0 == "BackupKit" ? ["HelperCore", "CZstd"] : ["HelperCore"]) })
