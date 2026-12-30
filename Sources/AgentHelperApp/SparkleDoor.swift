import AppUI
import Darwin
import Foundation

/// Opens Frameworks/libUpdateDoor.dylib, and Sparkle with it, when a person clicks Update and not before. See packaging/door.
@MainActor enum SparkleDoor {
    private typealias Says = @convention(c) (Int32, UnsafePointer<CChar>?) -> Void
    private typealias Open = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, Says) -> Int32
    private static var said: (@MainActor (UpdateFlow.DoorSaid) -> Void)?
    static func hang() {
        guard let f = Bundle.main.privateFrameworksURL?.appending(path: "libUpdateDoor.dylib"), FileManager.default.fileExists(atPath: f.path) else { return }
        UpdateFlow.one.door = { build, signature, said in
            guard let h = dlopen(f.path, RTLD_NOW | RTLD_LOCAL), let o = dlsym(h, "update_door_open") else { return false }
            Self.said = said; let open = unsafeBitCast(o, to: Open.self)
            return open(build, signature) { event, _ in MainActor.assumeIsolated { SparkleDoor.said?(event == 1 ? .mayItGoIn : event == 3 ? .goesIn : .ended) } } != 2
        }
        UpdateFlow.one.goIn = { if let h = dlopen(f.path, RTLD_NOW | RTLD_NOLOAD), let g = dlsym(h, "update_door_go") { unsafeBitCast(g, to: (@convention(c) () -> Void).self)() } }
    }
}
