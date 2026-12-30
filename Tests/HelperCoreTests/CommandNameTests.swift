import Foundation
import HelperCore
import Testing

struct CommandNameTests {
    @Test func bothNamesAreOursAndNoOther() {
        #expect(CommandName.now == "MacAgentHelper" && CommandName.earlier == "agentbar")
        for name in CommandName.all { #expect(CommandName.starts("\(name) show") && !CommandName.starts("\(name)show") && !CommandName.starts("x \(name) show") && CommandName.has("Run \(name) show.", " show") && !CommandName.has("Run \(name) help.", " show")) }
        for other in ["macagenthelper show", "MacAgentHelpers show", "agentbars show", "AgentBar show"] { #expect(!CommandName.starts(other)) }
    }
    /// The name people see comes first. An app from before has only the earlier one.
    @Test func theCommandInsideAnApp() throws {
        let fm = FileManager.default, folder = fm.temporaryDirectory.appending(path: UUID().uuidString); defer { try? fm.removeItem(at: folder) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(CommandName.inside(folder) == nil)
        try fm.copyItem(at: URL(filePath: "/usr/bin/true"), to: folder.appending(path: "agentbar")); #expect(CommandName.inside(folder) == folder.appending(path: "agentbar").path)
        try fm.createSymbolicLink(atPath: folder.appending(path: "MacAgentHelper").path, withDestinationPath: "agentbar"); #expect(CommandName.inside(folder) == folder.appending(path: "MacAgentHelper").path)
    }
}
