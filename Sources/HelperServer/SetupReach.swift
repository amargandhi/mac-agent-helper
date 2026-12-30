import Foundation
import HelperCore

/// Whether the helper may use a drive, found out by opening it once. That is the moment macOS asks the person, so the set-up explains it first and this comes after.
/// Nothing is written, read or kept, and saving stays as it is.
enum DriveDoor {
    /// The drive a path is on, for a path under /Volumes. nil: this Mac's own disk, which macOS asks nothing about.
    static func volume(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true); guard parts.count >= 2, parts[0] == "Volumes", !parts.contains("..") else { return nil }
        return "/Volumes/\(parts[1])"
    }
    /// `EPERM` is macOS, or the person who said no to it. Anything the drive itself refuses is said by the test before saving, in its own words.
    static func open(_ volume: String) -> PlaceReach {
        var here = stat(), all = stat(); guard stat(volume, &here) == 0 else { return errno == EPERM ? .refused : .away }
        // An unplugged drive can leave an empty folder behind.
        if stat("/Volumes", &all) == 0, here.st_dev == all.st_dev { return .away }
        guard let d = opendir(volume) else { return errno == EPERM ? .refused : errno == ENOENT ? .away : .ok }
        defer { closedir(d) }; errno = 0
        return readdir(d) == nil && errno == EPERM ? .refused : .ok
    }
}
extension Router {
    /// Waits while macOS is asking: a person needs a moment to read it.
    func reach(_ place: String, patience: Double = 150, open: @escaping @Sendable (String) -> PlaceReach = DriveDoor.open) async throws -> Answer {
        let path = place.hasPrefix("/") ? place : await ctx.config.value.roots.first { $0.id == place }?.path
        guard let path else { throw Failure(.notFound, "That folder is not on the list. Nothing was done.") }
        guard let volume = DriveDoor.volume(path) else { return Self.reached(.ok) }
        do { return Self.reached(try await within(patience, on: Lanes.look) { open(volume) }) } catch is DeadlinePassed { return Self.reached(.waiting) }
    }
    private static func reached(_ r: PlaceReach) -> Answer {
        let text = switch r { case .ok: "The drive can be used."; case .refused: "macOS does not let Mac Agent Helper use this drive."; case .away: "That drive is not connected."; case .waiting: "The drive has not replied yet." }
        return Answer(req: "", text: text, data: .object(["reach": .string(r.rawValue)]))
    }
}
