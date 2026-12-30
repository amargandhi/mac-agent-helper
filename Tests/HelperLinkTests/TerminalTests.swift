import Foundation
import Testing
import HelperLink
@testable import HelperTerminal

@Suite struct TerminalTests {
    @Test func onlyColumnsAndSafeIDs() {
        let t = Date(timeIntervalSince1970: 0), address = "secret@example.test", long = String(repeating: "a", count: 64)
        func mac(_ id: String, _ room: String?) -> Summary.Mac {
            .init(id: id, title: "Title\n\(address)", state: .unknown, takenAt: t, agents: nil, working: nil, room: room, awake: nil, health: .unknown)
        }
        let s = Summary(me: address, macs: [mac(address, "yes\ntrap"), mac("abc\t", "unknown"), mac(long + "b", nil),
            .init(id: long, title: "Hidden", state: .live, takenAt: t, agents: 2, working: 0, room: "tight", awake: true, health: .warning),
            mac("192.168.1.24", nil), mac("123", nil), mac("::1", nil)],
            allowances: [.init(id: "a\rname", provider: address, name: address, state: .unknown, at: nil, windows: [
                .init(id: address, used: nil, resetsAt: nil), .init(id: "é", used: 1.5, resetsAt: t), .init(id: long + "c", used: 0, resetsAt: nil)]),
                .init(id: "a_B-9./x", provider: "private", name: "Name", state: .live, at: t, windows: [
                    .init(id: "5h", used: 10, resetsAt: t), .init(id: "week", used: 75, resetsAt: nil, readAt: t.addingTimeInterval(-60))]),
                .init(id: "", provider: address, name: nil, state: .unknown, at: nil, windows: [])],
            needs: .init(pending: 9, snoozed: 7, lastKnown: 8, silent: [address]))
        #expect(lines(s) == [
            "Mac\tStatus\tAgents\tWorking\tRoom", "mac-1\t?\t?\t?\t?", "mac-2\t?\t?\t?\t?", "mac-3\t?\t?\t?\t?", "\(long)\tlive\t2\t0\ttight",
            "mac-5\t?\t?\t?\t?", "mac-6\t?\t?\t?\t?", "mac-7\t?\t?\t?\t?",
            "Account\tPeriod\tStatus\tUsed\tResets (UTC)", "account-1\twindow-1\t?\t?\t?", "account-1\twindow-2\t?\t1.5%\t1970-01-01T00:00:00Z",
            "account-1\twindow-3\t?\t0%\t?", "a_B-9./x\t5h\tlive\t10%\t1970-01-01T00:00:00Z", "a_B-9./x\tweek\tlast_known\t75%\t?", "account-3\t?\t?\t?\t?"
        ])
    }
}
