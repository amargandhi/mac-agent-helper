import Foundation
@testable import PowerKit

extension HardHelper {
    /// Until everything that a timer set off is over.
    func settle() async { for _ in 0..<2 { await beside(); await e.turn {} } }
    /// The same while a turn is stuck: only what runs beside it.
    func beside() async {
        await withCheckedContinuation { c in e.own.async { c.resume() } }
        let s = await e.spare; await withCheckedContinuation { c in s.queue.async { c.resume() } }
    }
    /// `beside` without a wait, for when no thread is free.
    func besideNow() async -> () -> Void { let s = await e.spare, own = e.own; return { own.sync {}; own.sync {}; s.queue.sync {} } }
}
