import Foundation
import IOKit.pwr_mgt
import HelperCore

/// One real claim with macOS, for the Mac, its display, dark wake or disks. macOS drops it when the time is up, or at once if this process dies.
/// It lasts ten minutes at most and is renewed, so a stuck helper cannot keep a Mac awake for ever.
final class Assertion {
    enum Kind: CaseIterable, Sendable, Hashable {
        case system, display, network, disk
        var type: String {
            switch self {
            case .system: kIOPMAssertPreventUserIdleSystemSleep
            case .display: kIOPMAssertPreventUserIdleDisplaySleep
            case .network: kIOPMAssertNetworkClientActive
            case .disk: kIOPMAssertPreventDiskIdle
            }
        }
    }
    let kind: Kind
    static let longest: TimeInterval = 600
    let id: IOPMAssertionID, name: String, ends: Double, mac: MacClaims      // ends: on a clock nobody can set, as macOS counts it

    init(reason: String, seconds: TimeInterval, kind: Kind = .system, mac: MacClaims = .real) throws {
        self.kind = kind; self.mac = mac
        name = "Mac Agent Helper: " + Text.safe(reason); let s = min(Self.longest, max(1, seconds)); ends = mac.steady() + s
        let (rc, id) = mac.make(kind, name, s); self.id = id
        guard rc == kIOReturnSuccess else { throw Failure(.failed, "macOS refused the request (code \(rc)). This Mac may sleep.", fix: "Try again.", retry: "safe") }
    }
    /// Still right for something that is wanted for this much longer? It is renewed with four minutes to spare.
    func serves(_ seconds: TimeInterval, _ reason: String) -> Bool {
        let left = ends - mac.steady(); return name == "Mac Agent Helper: " + Text.safe(reason) && left > 0 && left <= seconds + 1 && (left >= 240 || left >= seconds - 1)
    }
    var isLive: Bool { mac.steady() < ends }
    deinit { if id != 0 { mac.drop(id) } }
}
/// What one reason holds.
typealias Held = [Assertion.Kind: Assertion]
