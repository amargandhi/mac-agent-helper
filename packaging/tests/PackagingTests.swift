import Foundation
import ImageIO
import Testing

struct PackagingTests {
    let app = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TEST_APP"]!)
    var contents: URL { app.appending(path: "Contents") }

    private func plist(_ data: Data) throws -> [String: Any] {
        let object = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try #require(object as? [String: Any])
    }

    private func run(_ tool: String, _ arguments: String...) throws -> Data {
        let command = Process()
        let pipe = Pipe()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/" + tool)
        command.arguments = arguments
        command.standardOutput = pipe
        command.standardError = pipe
        try command.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        command.waitUntilExit()
        try #require(command.terminationStatus == 0)
        return data
    }

    @Test func appMetadata() throws {
        let info = try plist(Data(contentsOf: contents.appending(path: "Info.plist")))
        #expect(info["CFBundleIdentifier"] as? String == "com.agenthelper.app")
        #expect(info["CFBundleExecutable"] as? String == "AgentHelperApp")
        #expect(info["CFBundleName"] as? String == "Mac Agent Helper")
        #expect(info["CFBundleDisplayName"] as? String == "Mac Agent Helper")
        #expect(info["CFBundleShortVersionString"] as? String == "1.0.1")
        #expect(info["LSMinimumSystemVersion"] as? String == "26.0")
        #expect(info["LSUIElement"] as? Bool == true)
        #expect(info["LSEnvironment"] as? [String: String] == ["MallocSpaceEfficient": "1"])
        #expect(info["CFBundleIconFile"] as? String == "AppIcon.icns")
        #expect(info["CFBundleIconName"] as? String == "AppIcon")
        #expect(info["AppIconIdea"] as? String == "Helper")
        #expect(info["AgentHelperBuildKind"] as? String == "Development build")
        let build = try #require(info["CFBundleVersion"] as? String)
        #expect(build.count == 12 && build.allSatisfy(\.isNumber))
    }

    @Test func helperIdentityAndPrivacy() throws {
        let helper = contents.appending(path: "MacOS/agent-helperd")
        let embedded = try plist(run("otool", "-X", "-P", helper.path))
        let main = try plist(Data(contentsOf: contents.appending(path: "Info.plist")))
        #expect(embedded["CFBundleIdentifier"] as? String == "com.agenthelper.helper")
        #expect(embedded["CFBundleExecutable"] as? String == "agent-helperd")
        #expect(embedded["CFBundleVersion"] as? String == main["CFBundleVersion"] as? String)
        for info in [embedded, main] {
            for resource in ["NetworkVolumes", "RemovableVolumes", "DocumentsFolder", "DesktopFolder", "LocalNetwork", "FileProviderDomain", "Location", "BluetoothAlways"] {
                let reason = try #require(info["NS\(resource)UsageDescription"] as? String)
                #expect(reason.hasPrefix("Mac Agent Helper "))
            }
            #expect(info["NSBonjourServices"] as? [String] == ["_ssh._tcp", "_mah-pair._tcp"])
            #expect(info["NSAppleEventsUsageDescription"] == nil)
        }
    }

    @Test func executableLayoutAndSignatures() throws {
        let directory = contents.appending(path: "MacOS")
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(Set(files) == ["AgentHelperApp", "agent-helperd", "agentbar", "MacAgentHelper"])
        // The name people type is a second name of the same program, inside the app.
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: directory.appending(path: "MacAgentHelper").path) == "agentbar")
        for (file, id) in [("agentbar", "agentbar"), ("agent-helperd", "helper"), ("AgentHelperApp", "app")] {
            let binary = directory.appending(path: file)
            #expect(FileManager.default.isExecutableFile(atPath: binary.path))
            let arches = try run("lipo", "-archs", binary.path)
            #expect(String(decoding: arches, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "arm64")
            let signature = try run("codesign", "-dvv", file == "AgentHelperApp" ? app.path : binary.path)
            let details = String(decoding: signature, as: UTF8.self)
            #expect(details.contains("Identifier=com.agenthelper.\(id)\n"))
            #expect(details.contains("runtime"))
        }
        _ = try run("codesign", "--verify", "--deep", "--strict", app.path)
    }

    @Test func resources() throws {
        let folder = contents.appending(path: "Resources/agent")
        let files = try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix("skill") || $0.hasSuffix(".md") }
        #expect(Set(files) == ["README.md", "rules-line.md", "hook.sh", "codex.rules", "claude-settings.json", "codex-hooks.json",
                               "skill/agent-history-accounts-and-macs/SKILL.md"])
        for file in files {
            #expect(try String(contentsOf: folder.appending(path: file), encoding: .utf8) == "Fixture for the bundle check\n")
        }
        let icon = contents.appending(path: "Resources/AppIcon.icns")
        let source = try #require(CGImageSourceCreateWithURL(icon as CFURL, nil))
        let widths = try (0..<CGImageSourceGetCount(source)).map { index in
            let image = try #require(CGImageSourceCreateImageAtIndex(source, index, nil))
            #expect(image.width == image.height)
            #expect(try opacity(image, at: image.width / 2, image.width / 2) == 255)   // a drawn tile, not an empty picture
            return image.width
        }
        #expect(widths.sorted() == [16, 32, 32, 64, 128, 256, 256, 512, 512, 1024])
    }

    /// Everybody whose work is in the app is named in it, the VPN engine's libraries too.
    @Test func noticesTravel() throws {
        let folder = contents.appending(path: "Resources/notices"), text = try ["ThirdPartyNotices.md", "engine-licences.txt"].map { try String(contentsOf: folder.appending(path: $0), encoding: .utf8) }.joined()
        for name in ["CodexBar", "LiteLLM", "models.dev", "WireGuard for Go", "The Go Authors", "gVisor", "BTree for Go", "Apache License"] { #expect(text.contains(name), "\(name)") }
    }

    /// The hardened runtime stops a request for Location without it, and nothing else is asked for. A debugger's right would stop Apple's check.
    @Test func entitlements() throws {
        for (file, keys) in [("agent-helperd", ["com.apple.security.personal-information.location"]), ("agentbar", []), ("AgentHelperApp", [])] {
            let said = String(decoding: try run("codesign", "-d", "--entitlements", "-", "--xml", contents.appending(path: "MacOS/\(file)").path), as: UTF8.self)
            let found = said.matches(of: /<key>([^<]+)<\/key>/).map { String($0.1) }
            #expect(found == keys, "\(file): \(found)")
        }
    }

    private func opacity(_ image: CGImage, at x: Int, _ y: Int) throws -> UInt8 {
        var alpha = [UInt8](repeating: 0, count: image.width * image.height)
        let context = try #require(CGContext(data: &alpha, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return alpha[y * image.width + x]
    }

    @Test func layeredIconAndSymbol() throws {
        let catalogue = contents.appending(path: "Resources/Assets.car")
        let entries = try JSONSerialization.jsonObject(with: run("assetutil", "--info", catalogue.path)) as? [[String: Any]] ?? []
        let icon = entries.filter { $0["Name"] as? String == "AppIcon" }
        let looks = Set(icon.compactMap { $0["Appearance"] as? String })
        #expect(looks.isSuperset(of: ["NSAppearanceNameAqua", "NSAppearanceNameDarkAqua", "ISAppearanceTintable"]))
        #expect(icon.contains { $0["AssetType"] as? String == "IconImageStack" })
        let drawn = Set(entries.filter { $0["AssetType"] as? String == "Vector Glyph" }.compactMap { $0["Name"] as? String })
        #expect(drawn == ["part-agents", "part-vpn", "part-vpn-off", "part-vpn-problem", "drive-hdd", "mark-idle", "mark-working", "mark-attention", "mark-unknown"])
    }

    @Test func launchAgent() throws {
        let file = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TEST_PLIST"]!)
        let agent = try plist(Data(contentsOf: file))
        #expect(agent["Label"] as? String == "com.agenthelper.helper")
        #expect(agent["KeepAlive"] as? Bool == true)
        #expect(agent["RunAtLoad"] as? Bool == true)
        #expect(agent["ExitTimeOut"] as? Int == 20)
        #expect(agent["ProcessType"] as? String == "Interactive")
        #expect(agent["AssociatedBundleIdentifiers"] as? [String] == ["com.agenthelper.app"])
        let home = file.deletingLastPathComponent().path
        #expect(agent["ProgramArguments"] as? [String] == [home + "/Applications/Mac Agent Helper.app/Contents/MacOS/agent-helperd"])
        for key in ["StandardOutPath", "StandardErrorPath"] {
            let log = try #require(agent[key] as? String)
            #expect(log.hasPrefix(home + "/Library/Application Support/AgentHelper/logs/"))
        }
    }
}
