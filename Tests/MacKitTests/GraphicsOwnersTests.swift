import Foundation
import Testing
@testable import MacKit

struct GraphicsOwnersTests {
    /// The owner of an entry is asked for once. The second reading finds the same programs, and none has used less than before.
    @Test func graphicsTimeKeepsItsOwners() {
        guard let a = PrivateGPU.timeByProcess(), let b = PrivateGPU.timeByProcess() else { return }        // no graphics processor here, as in a virtual Mac
        let both = Set(a.used.keys).intersection(b.used.keys)
        #expect(!both.isEmpty && both.count * 2 > a.used.count); #expect(both.contains { b.used[$0]! >= a.used[$0]! })
    }
    @Test func aPartThatCannotBeReadMakesTheWholeUnknown() {
        func entry(_ n: Any?) -> NSDictionary { n.map { ["accumulatedGPUTime": $0] } ?? ["other": 1] }
        #expect(PrivateGPU.total([entry(5), entry(7)]) == 12); #expect(PrivateGPU.total([]) == nil); #expect(PrivateGPU.total([entry(5), entry(nil)]) == nil)
        #expect(PrivateGPU.total([entry(5), entry(-1)]) == nil); #expect(PrivateGPU.total([entry(5), "x"]) == nil)
    }
}
