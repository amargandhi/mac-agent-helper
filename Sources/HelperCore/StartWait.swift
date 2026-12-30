import Darwin
import Foundation

/// What stops a start, damaged settings above all, is still there ten seconds later, when launchd tries again. So the next start waits first,
/// and longer each time. It has opened nothing by then but its lock, and ends at once when it is told to.
public enum StartWait {
    public enum Told: Sendable { case stop, tryNow }
    /// After one failure at once, then 1, 2, 4 and 8 minutes, then every 10.
    public static func seconds(after givenUp: Int) -> Int { givenUp < 2 ? 0 : min(600, 60 << min(givenUp - 2, 4)) }

    private struct Look: Equatable { var inode: UInt64 = 0, bytes: Int64 = -1, sec = 0, nsec = 0 }
    private static func look(_ u: URL) -> Look {
        var st = stat(); guard lstat(u.path, &st) == 0 else { return Look() }
        return Look(inode: st.st_ino, bytes: st.st_size, sec: st.st_mtimespec.tv_sec, nsec: st.st_mtimespec.tv_nsec)
    }
    /// Until the time is over, a person asks for another try, or the settings were changed or moved away. False: it was told to stop.
    public static func hold(_ seconds: Double, watching file: URL, every: Duration = .seconds(1), told: @Sendable () -> Told?) async -> Bool {
        let first = look(file), until = ContinuousClock.now.advanced(by: .seconds(seconds))
        while ContinuousClock.now < until {
            switch told() { case .stop: return false; case .tryNow: return true; case nil: break }
            if look(file) != first { return true }
            // A cancelled sleep throws immediately. Do not spin through the rest of a ten-minute wait.
            do { try await Task.sleep(until: min(until, ContinuousClock.now + every), clock: .continuous) }
            catch { return false }
        }
        return told() != .stop
    }

    // MARK: Why it did not start, for the app to say beside its button
    private static func note(_ base: URL) -> URL { base.appending(path: "start.why") }
    public static func say(_ why: String, base: URL = Paths.base) { try? WholeFile.save(Data(why.utf8), to: note(base)) }
    public static func started(base: URL = Paths.base) { unlink(note(base).path) }
    public static func why(base: URL = Paths.base) -> String? {
        guard let h = try? FileHandle(forReadingFrom: note(base)), let d = try? h.read(upToCount: 2000), !d.isEmpty else { return nil }
        return Text.safe(String(decoding: d, as: UTF8.self), max: 300)
    }
}
