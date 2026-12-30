import Foundation
import Testing
@testable import AppUI
@testable import HelperCore

@Suite struct RemoveRunTests {
    private func run(_ text: String, settingsToo: Bool = false) async throws -> RemoveRun.Result {
        let f = FileManager.default.temporaryDirectory.appending(path: "ah-remove-\(UUID().uuidString).sh"); try Data(text.utf8).write(to: f); defer { try? FileManager.default.removeItem(at: f) }
        return RemoveRun.told(await LocalRemoval.run(f, settingsToo: settingsToo))
    }
    @Test func itSaysWhatStayedOrWhatWentWrong() async throws {
        #expect(try await run("print -rl -- 'Removed Mac Agent Helper.' 'Your chats stay.' ${1:-plain}; print -u2 aside") == .init(removed: true, lines: ["Removed Mac Agent Helper.", "Your chats stay.", "plain"]))
        #expect(try await run("print -r -- $1", settingsToo: true).lines == ["--settings-too"])
        #expect(try await run("print half; print -u2 'Quit it first. Nothing was removed.'; exit 1") == .init(removed: false, lines: ["Quit it first. Nothing was removed."]))
        let cut = try await run("kill -9 $$"); #expect(!cut.removed && cut.lines.count == 1)
        let none = RemoveRun.told(await LocalRemoval.run(URL(fileURLWithPath: "/nowhere/uninstall.sh"), settingsToo: false)); #expect(!none.removed && none.lines.first?.contains("Nothing was removed") == true)
        #expect(!RemoveRun.isPossible)      // this is a test, not the installed app
    }
}
