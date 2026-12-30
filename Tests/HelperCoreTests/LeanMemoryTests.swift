import Darwin
import Testing
@testable import HelperCore

@Suite(.serialized) struct LeanMemoryTests {
    private func value(_ name: String) -> String? { getenv(name).map { String(cString: $0) } }

    @Test func theSecondStartGoesOnAndHandsNothingToOtherPrograms() {
        setenv(LeanMemory.setting, "1", 1); setenv(LeanMemory.mark, String(getpid()), 1)
        LeanMemory.start()
        #expect(value(LeanMemory.setting) == nil && value(LeanMemory.mark) == nil)
    }
    @Test func aSettingThatIsAlreadyThereIsLeftAlone() {
        setenv(LeanMemory.setting, "0", 1); setenv(LeanMemory.mark, "another program", 1); defer { unsetenv(LeanMemory.setting); unsetenv(LeanMemory.mark) }
        LeanMemory.start()
        #expect(value(LeanMemory.setting) == "0")
    }
    @Test func theAppHandsItToNoOtherProgram() {
        setenv(LeanMemory.setting, "1", 1); LeanMemory.keepFromOthers()
        #expect(value(LeanMemory.setting) == nil)
    }
}
