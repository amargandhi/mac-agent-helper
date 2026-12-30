import Darwin
import Foundation

/// `raw --only-on ID` came to another Mac than the one that was meant. The command ends with 96 and says nothing, as if it had not been there.
struct OtherMac: Error { static let exit: Int32 = 96 }

/// The hardware id of this Mac, the same one the others have on their list. macOS gives it at once, without starting a program.
enum ThisMac {
    static func has(_ id: String) -> Bool {
        var own = [UInt8](repeating: 0, count: 16), wait = timespec(tv_sec: 2, tv_nsec: 0)
        guard let asked = UUID(uuidString: id), gethostuuid(&own, &wait) == 0 else { return false }
        return withUnsafeBytes(of: asked.uuid) { $0.elementsEqual(own) }
    }
}
