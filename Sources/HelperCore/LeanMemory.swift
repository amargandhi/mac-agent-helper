import Darwin
import MachO

/// macOS keeps large blocks that a program gave back, up to a few hundred MB, and `malloc_zone_pressure_relief` frees none of them (macOS 27: it answers 0).
/// The setting that stops this is read once, when a program starts. So the helper starts itself again with it, in the same process, before it has opened anything.
/// A macOS that does not know the setting ignores it.
public enum LeanMemory {
    static let setting = "MallocSpaceEfficient", mark = "AGENTHELPER_LEAN"
    /// The app has the setting from LSEnvironment in its Info.plist: macOS gives it whenever it opens the app, so the app never starts itself again. Programs it starts are not to have it.
    public static func keepFromOthers() { unsetenv(setting) }
    /// Comes back at once the second time, and also when the program could not be started again: then it only uses more memory.
    public static func start() {
        let me = String(getpid())
        if getenv(mark).map({ String(cString: $0) }) == me { unsetenv(setting); return _ = unsetenv(mark) }        // programs we start are not to have it
        guard getenv(setting) == nil else { return }
        var size: UInt32 = 0; _NSGetExecutablePath(nil, &size)
        var path = [CChar](repeating: 0, count: Int(size)); guard _NSGetExecutablePath(&path, &size) == 0 else { return }
        setenv(setting, "1", 1); setenv(mark, me, 1)
        execv(path, CommandLine.unsafeArgv)
        unsetenv(setting); unsetenv(mark)
    }
}
