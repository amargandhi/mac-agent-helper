import Testing
@testable import HelperCore

/// One network share, mounted by address on one Mac and by its Bonjour name on another. 30 December 2026.
struct DriveIdentityTests {
    func net(_ id: String, _ kind: DriveInfo.Kind = .network, total: Int64 = 1) -> DriveInfo { DriveInfo(id: id, name: "N", kind: kind, mountPath: "/Volumes/N", totalBytes: total, freeBytes: 1, keepFreeBytes: 0) }

    @Test func theSameShareMatchesAcrossHosts() {
        #expect(DriveIdentity.share("net:192.0.2.49/Team_Drive") == "team_drive" && DriveIdentity.share("net:nas") == nil && DriveIdentity.share("0A1B-UUID") == nil)
        #expect(DriveIdentity.sameShare("net:192.0.2.49/Team_Drive", size: 1, in: [net("net:nas-1._smb._tcp.local/team_drive")])?.id == "net:nas-1._smb._tcp.local/team_drive")
        // The very ID wins over a share of the same name.
        #expect(DriveIdentity.sameShare("NET:192.0.2.49/Team_Drive", size: 1, in: [net("net:nas-1.local/Team_Drive"), net("net:192.0.2.49/Team_Drive")])?.id == "net:192.0.2.49/Team_Drive")
    }
    @Test func twoDifferentSharesDoNotMatch() {
        #expect(DriveIdentity.sameShare("net:192.0.2.49/Team_Drive", size: 1, in: [net("net:192.0.2.49/Media")]) == nil)
        #expect(DriveIdentity.sameShare("net:192.0.2.49/Team_Drive", size: 1, in: [net("team_drive", .external)]) == nil)
        #expect(DriveIdentity.sameShare("0A1B", size: 1, in: [net("0a1c", .external)]) == nil)
    }
    @Test func twoSharesOfThatNameAreNotGuessed() {
        #expect(DriveIdentity.sameShare("net:192.0.2.49/Team_Drive", size: 1, in: [net("net:nas-1.local/Team_Drive"), net("net:nas-2.local/team_drive")]) == nil)
    }
    /// Found in review: two servers with a share of the same name are two drives. The size is the second sign; without it nothing is matched by name.
    @Test func anotherServerWithThatShareNameIsNotIt() {
        #expect(DriveIdentity.sameShare("net:nas-1/Media", size: 1, in: [net("net:nas-2/Media", total: 2)]) == nil)
        #expect(DriveIdentity.sameShare("net:nas-1/Media", size: nil, in: [net("net:nas-2/Media")]) == nil)
        var unknown = net("net:nas-2/Media"); unknown.spaceKnown = false
        #expect(DriveIdentity.sameShare("net:nas-1/Media", size: 1, in: [unknown]) == nil)
        #expect(DriveIdentity.sameShare(net("net:nas-1/Media", total: 7), in: [net("net:192.0.2.5/media", total: 7)])?.id == "net:192.0.2.5/media")
    }
}
