import Foundation
import HelperCore
import Testing
@testable import agentbar

struct CanSSHTests {
    private func home() throws -> String {
        let h = "/private/tmp/cs-" + UUID().uuidString.prefix(8); for c in ["claude", "codex"] { let u = URL(fileURLWithPath: h + "/.local/bin/" + c); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); try Data("#!/bin/sh\n".utf8).write(to: u); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path) }
        return h
    }
    @Test func eachWayInSaysWhatItMissesWhyAndWhatToDo() throws {
        let h = try home(); defer { try? FileManager.default.removeItem(atPath: h) }; let both = ["claude": h + "/.local/bin/claude", "codex": h + "/.local/bin/codex"]
        let c = CanProbe.ssh(home: h, shell: "/bin/zsh", folders: ["~/.local/bin"]) { $0 == .login ? both : $0 == .sh ? ["codex": "/x/codex"] : [:] }
        #expect(c.map(\.answer) == [.no, .no, .yes] && c.map(\.id) == ["ssh/plain", "ssh/sh", "ssh/login"] && c[0].ids == ["claude", "codex"])
        #expect(c[0].why == "Finds none of them. Installed but not found: claude and codex. ~/.local/bin is not in the PATH this way."); #expect(c[0].next == "Send it through a login shell: ssh MAC 'zsh -lc \"claude\"'. The owner can add ~/.local/bin to PATH in ~/.zshenv.")
        #expect(c[1].why.hasPrefix("Finds codex. Installed but not found: claude.") && c[1].next?.hasSuffix("in ~/.profile.") == true && c[2].why == "Finds claude and codex.")
        #expect(!String(decoding: Wire.bytes(c), as: UTF8.self).contains(h))        // no path of the person's own is said
        let u = CanProbe.ssh(home: h, shell: "/bin/zsh", folders: ["~/.local/bin"]) { $0 == .plain ? nil : both }; #expect(u.map(\.answer) == [.unknown, .yes, .yes])
        let none = CanProbe.ssh(home: h + "/none", shell: "/bin/zsh", folders: ["~/.local/bin"]) { _ in [:] }; #expect(none.allSatisfy { $0.answer == .unknown && $0.next == nil })
    }
    @Test func itRunsOnlyWhenNamed() throws {
        #expect(CanCommand.place(nil).topics == CanCheck.topics && !CanCheck.topics.contains("ssh") && CanCommand.place("SSH").topics == ["ssh"])
        let words = try CanCommand.words([CanCheck("ssh", "plain", "A command sent over SSH", .no, "Finds none.", next: "Do this.")], asked: "ssh", id: "x"); #expect(words.text == "No · A command sent over SSH: Finds none.\n  Next: Do this.")
    }
    @Test func theBuiltCommandAnswers() throws {
        let tool = Bundle(for: Here.self).bundleURL.deletingLastPathComponent().appending(path: "agentbar"); try #require(FileManager.default.isExecutableFile(atPath: tool.path))
        let r = Abandon.run(tool.path, ["can", "ssh", "--json"], limit: 30); let a = try Wire.decoder().decode(Answer.self, from: Data(r.out.utf8)); #expect(r.ok && a.error == nil && (a.facts.count == 3 || a.facts.first?.state == .unknown), "\(r.out)")
        let s = Abandon.run("/usr/bin/sandbox-exec", ["-p", "(version 1)(allow default)(deny network*)", tool.path, "can", "ssh"], limit: 30); #expect(s.ok && s.out.hasPrefix("Unknown"), "\(s.out)")
    }
}
private final class Here {}
