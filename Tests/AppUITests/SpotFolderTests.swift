import Testing
import HelperCore
@testable import AppUI

/// A folder chosen on a drive is known as that folder, not only as the drive.
@Suite struct SpotFolderTests {
    @Test func aSubfolderOnADriveHasItsName() {
        func spot(_ kind: DriveInfo.Kind, _ tail: String) -> Spot { Spot(value: "/Volumes/Made-up" + tail, kind: kind, title: "Made-up", drive: "net:example.com/made-up", medium: nil, free: nil, tail: tail) }
        #expect(spot(.network, "/Agent History").folder == "Agent History" && spot(.external, "/a/b/").folder == "b")
        #expect(spot(.network, "").folder == nil && spot(.network, "/").folder == nil && spot(.internal, "/Users/me/History").folder == nil)
    }
    /// Such a folder is named as its drive, then the folder; a drive itself, or this Mac's own disk, as before.
    @Test func aSubfolderIsNamedWithItsDrive() {
        func spot(_ kind: DriveInfo.Kind, _ tail: String, title: String? = "Made-up") -> Spot { Spot(value: "/Volumes/Made-up" + tail, kind: kind, title: title, drive: "net:example.com/made-up", medium: nil, free: nil, tail: tail) }
        #expect(SetupWord.name(spot(.network, "/Agent History")) == SetupWord.inFolder("Made-up", "Agent History") && SetupWord.name(spot(.network, "")) == "Made-up" && SetupWord.name(spot(.internal, "/Users/me/History", title: nil)) == nil)
        #expect(Language("en-GB").text("Setup.place.inFolder", ["UNAS", "Agent History"]) == "UNAS › Agent History")
    }
    /// History in Settings names the chosen folder the same way; with no folder chosen there is nothing to name.
    @MainActor @Test func historyNamesTheChosenFolderWithItsDrive() throws {
        let s = SettingsStore(model: .preview(.calm), preview: .ready), spot = try #require(s.chosenFolder), drive = try #require(spot.title)
        #expect(spot.folder == "AgentHelper" && SetupWord.name(spot) == SetupWord.inFolder(drive, "AgentHelper"))
        #expect(SettingsStore(model: .preview(.calm), preview: .first).chosenFolder == nil)
    }
}
