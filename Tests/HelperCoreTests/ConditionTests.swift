import Foundation
import Testing
import HelperCore

struct ConditionTests {
    @Test func unknownIsSaidAsUnknownAndRaisesNothing() { let c = MacCondition(); for p in MacCondition.Part.allCases { #expect(c.word(p) == nil); #expect(MacCondition.words(p, nil).hasSuffix("not known")) }; #expect(c.concerns.isEmpty) }
    @Test func onlyWhatIsInTheWayIsAConcern() {
        var c = MacCondition(); c.screenLocked = false; c.lidClosed = true; c.displays = 2; c.otherDisplays = 2; c.onMains = true; c.batteryPercent = 80; #expect(c.concerns.isEmpty, "a closed lid with other displays is a desk"); #expect(c.word(.charging) == "ok" && c.word(.displays) == "2/2"); #expect(["2/1", "1/0", "1/1", "3", "0/0"].map { MacCondition.words(.displays, $0) } == ["2 displays, 1 external", "only the built-in display", "1 external display", "3 displays", "no display"])
        c.otherDisplays = 0; c.onMains = false; c.batteryPercent = 12; c.screenLocked = true; #expect(Set(c.concerns.keys) == ["lid", "power", "screen"]); #expect(c.concerns["power"]?.contains("12%") == true); c.displays = 0; #expect(c.concerns["displays"] != nil && c.concerns["lid"] == nil)
    }
    @Test func itTravelsAndMayBeMissing() throws {
        var m = MacSnapshot(id: "a", title: "A"); #expect(try Wire.decode(MacSnapshot.self, from: Wire.value(m)).condition == nil); var c = MacCondition(); c.macUpdate = "macOS 27.3.1"; c.since = ["screen": Date(timeIntervalSince1970: 5)]; m.condition = c; #expect(try Wire.decode(MacSnapshot.self, from: Wire.value(m)).condition == c)
    }
}
