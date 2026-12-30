import Foundation
import Testing
import HelperCore
@testable import MacKit

struct MediumTests {
    private func m(_ from: String, _ path: String, _ type: String = "apfs", hidden: Bool = false) -> Mount { Mount(from: from, path: path, type: type, hidden: hidden, total: 1_000_000_000_000, free: 412_000_000_000) }
    @Test func whatADriveIsMadeOfIsSaidOnlyWhenMacOSSaysIt() {
        #expect(DriveReader.medium(["Solid State"]) == .ssd && DriveReader.medium(["Rotational"]) == .hdd)
        #expect(DriveReader.medium([]) == nil && DriveReader.medium(["Rotational", "Solid State"]) == nil && DriveReader.medium(["Tape"]) == nil)
        #expect(DriveReader.mediumTypes("/dev/disk999s9").isEmpty)
        func made(_ x: DriveInfo.Medium?) -> VolumeFacts { VolumeFacts(uuid: "\(String(describing: x))", name: "D", isInternal: false, isImage: false, medium: x) }
        let d = DriveReader.drives([m("/dev/disk1s1", "/Volumes/A"), m("/dev/disk2s1", "/Volumes/B"), m("/dev/disk4s1", "/Volumes/C"), m("//a@nas/Share", "/Volumes/Share", "smbfs"), m("/dev/disk3s5", "/System/Volumes/Data", hidden: true)], labels: [:], defaultFloorGB: 15) { ["/dev/disk1s1": made(.ssd), "/dev/disk2s1": made(.hdd), "/dev/disk4s1": made(nil), "/dev/disk3s5": VolumeFacts(uuid: "I", name: "HD", isInternal: true, isImage: false, medium: .ssd)][$0] }
        #expect(Dictionary(uniqueKeysWithValues: d.map { ($0.mountPath ?? "", $0.medium) }) == ["/": .ssd, "/Volumes/A": .ssd, "/Volumes/B": .hdd, "/Volumes/C": nil, "/Volumes/Share": nil])
    }
}
