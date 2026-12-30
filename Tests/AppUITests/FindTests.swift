import Testing
import HelperCore
@testable import AppUI

/// The choices that are no field of set-up are found as well, and lead to the page they stand on.
@Suite @MainActor struct FindChoicesTests {
    @Test(arguments: ["en-GB", "zh-Hans", "ja"]) func everyChoiceLeadsToItsPage(_ code: String) throws {
        let l = Language(code, in: .module, locale: .init(identifier: code)), all = AppFind.entries(l)
        for (key, tab) in [("Settings.celebrateResets", SettingsTab.menubar), ("Settings.order", .menubar), ("Settings.tokensTotal", .accounts)] {
            let title = try #require(l.text(key, [])); #expect(FindIndex.search(title, in: all).contains { $0.link == tab.rawValue && $0.title == title && $0.isSetting }, "\(title)")
        }
        #expect(Set(all.map(\.id)).count == all.count)
    }
    @Test func aWordOfTheSwitchIsEnough() { #expect(FindIndex.search("celebrate", in: AppFind.entries(.init("en-GB", in: .module, locale: .init(identifier: "en-GB")))).first?.link == "menubar") }
}
