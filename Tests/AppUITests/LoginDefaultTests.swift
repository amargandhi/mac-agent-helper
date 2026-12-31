import Foundation
import ServiceManagement
import Testing
@testable import AppUI

struct LoginDefaultTests {
    @Test func onlyANewUnchosenLoginItemIsRegistered() {
        for first in [false, true] {
            for status in [SMAppService.Status.notRegistered, .enabled, .requiresApproval, .notFound] {
                for chosen: Bool? in [nil, false, true] {
                    let register = LoginDefault.shouldRegister(firstRun: first, status: status, chosen: chosen)
                    #expect(register == (first && status == .notRegistered && chosen == nil))
                }
            }
        }
    }

    @Test func installationIsConsumedOnlyOnceAndOnlyWhenEmpty() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let mark = folder.appending(path: ".first-login-default")
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(!LoginDefault.consume(in: folder))
        try FileManager.default.createDirectory(at: mark, withIntermediateDirectories: true)
        #expect(LoginDefault.consume(in: folder))
        #expect(!LoginDefault.consume(in: folder))
        try Data([1]).write(to: mark)
        #expect(!LoginDefault.consume(in: folder))
        #expect(try Data(contentsOf: mark) == Data([1]))
    }
}
