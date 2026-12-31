import Foundation
import Synchronization
import Testing
@testable import SyncKit

/// Where the SSH agent is, looked up without asking ssh or launchd.
struct AgentSocketTests {
    private final class Lookups: Sendable {
        let answers: Mutex<[String?]>, asked = Mutex(0), now = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
        init(_ answers: [String?]) { self.answers = Mutex(answers) }
        func next() -> String? { asked.withLock { $0 += 1 }; return answers.withLock { $0.count > 1 ? $0.removeFirst() : $0.first ?? nil } }
        func transport() -> SSHTransport {
            let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            return SSHTransport(base: dir, key: dir.appending(path: "k"), knownHosts: dir.appending(path: "h"), sshHome: dir.path, lookUpAgent: { self.next() }, clock: { self.now.withLock { $0 } })
        }
    }
    private let refused = LinkReply(status: 255, out: "", err: "sign_and_send_pubkey: signing failed for ED25519 \"made-up\" from agent: agent refused operation", timedOut: false)

    @Test func lookedUpOnceWhileOneIsThere() async {
        let l = Lookups(["/tmp/first.sock"]), t = l.transport()
        #expect(await t.env() == ["SSH_AUTH_SOCK": "/tmp/first.sock"])
        l.now.withLock { $0 += 3600 }
        _ = await t.env()
        #expect(l.asked.withLock { $0 } == 1)
    }

    @Test func anAgentThatStartsLaterIsFound() async {
        let l = Lookups([nil, "/tmp/later.sock"]), t = l.transport()
        #expect(await t.env().isEmpty)
        l.now.withLock { $0 += 30 }
        #expect(await t.env().isEmpty)
        l.now.withLock { $0 += 31 }
        #expect(await t.env() == ["SSH_AUTH_SOCK": "/tmp/later.sock"])
        #expect(l.asked.withLock { $0 } == 2)
    }

    @Test func afterARefusalAnotherAgentIsTriedOnce() async {
        let l = Lookups(["/tmp/first.sock", "/tmp/second.sock"]), t = l.transport()
        _ = await t.env()
        #expect(await t.agentChanged(after: refused))
        #expect(await t.env() == ["SSH_AUTH_SOCK": "/tmp/second.sock"])
        // The same agent again: it would only ask again, so there is no second try.
        #expect(await t.agentChanged(after: refused) == false)
        #expect(l.asked.withLock { $0 } == 3)
    }

    @Test func otherFailuresLookNoFurther() async {
        let l = Lookups(["/tmp/first.sock", "/tmp/second.sock"]), t = l.transport()
        _ = await t.env()
        #expect(await t.agentChanged(after: LinkReply(status: 255, out: "", err: "Permission denied (publickey).", timedOut: false)) == false)
        #expect(await t.agentChanged(after: LinkReply(status: 0, out: "ok", err: "", timedOut: false)) == false)
        #expect(await t.env() == ["SSH_AUTH_SOCK": "/tmp/first.sock"])
        #expect(l.asked.withLock { $0 } == 1)
    }
}
