import AppKit

/// Looks at a window from the side while something is pressed: when its picture first changes, when it stops, and how long the main thread kept anybody waiting.
final class PressWatch: @unchecked Sendable {
    static func now() -> Double { ProcessInfo.processInfo.systemUptime }
    /// The picture in squares of 16 points, each as one number.
    typealias Tiles = [UInt64]
    private let lock = NSLock(), number: UInt32
    private var goes = true, still: Tiles = [], restless: Set<Int> = [], last: Tiles = [], pressedAt: Double?
    private var first: Double?, latest: Double?, changedAt = PressWatch.now(), worst = 0.0, asked: Double?
    init(_ w: NSWindow) {
        number = UInt32(w.windowNumber)
        for f in [look, ping] { let t = Thread { f() }; t.qualityOfService = .userInteractive; t.stackSize = 1 << 20; t.start() }
    }
    func stop() { lock.withLock { goes = false } }
    private var isOn: Bool { lock.withLock { goes } }

    private func look() {
        while isOn {
            autoreleasepool {
                guard let t = Self.tiles(number) else { return }; let at = Self.now()
                lock.withLock {
                    defer { last = t }
                    guard t.count == last.count else { if !last.isEmpty { changedAt = at; if pressedAt != nil { first = first ?? at; latest = at } }; return }
                    let new = t.indices.filter { t[$0] != last[$0] }; guard !new.isEmpty else { return }
                    if pressedAt == nil { changedAt = at; if at - began > 0.7 { restless.formUnion(new) } }      // it still moves long after it opened, so it always does
                    else if new.contains(where: { !restless.contains($0) }) { changedAt = at; first = first ?? at; latest = at }
                }
            }
            usleep(4000)
        }
    }
    private let began = PressWatch.now()
    private func ping() {
        while isOn {
            let sent = Self.now(), free = DispatchSemaphore(value: 0); DispatchQueue.main.async { free.signal() }; free.wait()
            // The check reads the whole window just before it presses, on the same thread. That wait began before the press and is not the app's.
            let got = Self.now(); lock.withLock { if let p = pressedAt { worst = max(worst, got - max(sent, p)) } }; usleep(3000)
        }
    }
    /// Nothing is drawn yet.
    var isBlank: Bool { lock.withLock { Set(last).count < 8 } }
    /// How long the picture has been the same.
    var quiet: Double { lock.withLock { Self.now() - changedAt } }
    func press() { lock.withLock { pressedAt = Self.now(); still = last; first = nil; latest = nil; worst = 0; changedAt = Self.now() } }
    var result: (first: Double?, latest: Double?, hang: Double, isOther: Bool) {
        lock.withLock { let p = pressedAt ?? 0; return (first.map { $0 - p }, latest.map { $0 - p }, worst, still.count != last.count || still.indices.contains { still[$0] != last[$0] && !restless.contains($0) }) }
    }
    private static let capture: (@convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?)? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage").map { unsafeBitCast($0, to: (@convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?).self) }
    /// One of our own windows, a pixel for a point.
    static func picture(_ n: UInt32, sharp: Bool = false) -> CGImage? { capture?(.null, 1 << 3, n, 1 | (sharp ? 1 << 3 : 1 << 4))?.takeRetainedValue() }
    private static func tiles(_ n: UInt32) -> Tiles? {
        guard let i = picture(n), let d = i.dataProvider?.data, let p = CFDataGetBytePtr(d) else { return nil }
        let row = i.bytesPerRow, wide = (i.width + 15) / 16, high = (i.height + 15) / 16; var out = Tiles(repeating: 14695981039346656037, count: wide * high)
        for y in 0..<i.height { let line = UnsafeRawPointer(p + y * row); for x in 0..<i.width {
            // The lowest bits are left out: glass and gradients shimmer there.
            let v = line.loadUnaligned(fromByteOffset: x * 4, as: UInt32.self) & 0xF8F8F8F8, k = (y / 16) * wide + x / 16; out[k] = (out[k] ^ UInt64(v)) &* 1099511628211
        } }
        return out
    }
}
