// swift-tools-version: 6.2
import PackageDescription
// Sparkle, and the small door through which the app uses it. A package of its own, so that the app never links Sparkle: it opens the door
// only when a person clicks Update. Only tools/bundle.sh builds it. The version and its sum are fixed here; Sparkle/Package.swift of that release names the same sum.
let package = Package(
    name: "UpdateDoor", platforms: [.macOS("26.0")],
    products: [.library(name: "UpdateDoor", type: .dynamic, targets: ["UpdateDoor"])],
    targets: [
        .binaryTarget(name: "Sparkle", url: "https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/Sparkle-for-Swift-Package-Manager.zip",
                      checksum: "a2117a9371eae8058cee212525e16c0613b553ab068e66e70642e3b0a3ef9628"),
        .target(name: "UpdateDoor", dependencies: ["Sparkle"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ])
