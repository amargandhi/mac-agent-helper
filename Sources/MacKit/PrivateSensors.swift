import Foundation
import HelperCore
import IOKit

/// PRIVATE. Apple publishes no way to read temperatures, fans or power. Two ways are used here, both without administrator rights and both only for reading:
/// the controller that runs the fans (AppleSMC), and the sensors the system lists as input devices, for the processor when the first way does not answer.
/// The names are Apple's own and can change with any Mac or macOS update. Everything about them stays in this file, next to `PrivateGPU`.
/// A name, a symbol or an answer that is missing gives nil, shown as "unknown", never 0, and never ends the program.
/// Checked on 28 December 2026: Mac16,10 (M4, macOS 27.3), Mac16,12 (M4, 27.2.1, no fan) and MacBookPro18,4 (M1 Max, 27.2, two fans).
final class PrivateSensors {
    struct Look: Equatable { var cpu, gpu, ssd, battery: Double?; var fans: [LiveStats.Fan]?; var watts: Double? }
    /// What the controller is asked, so that a test can answer in its place.
    protocol Source { func number(_ key: String) -> Answer; func names(from: String) -> [String] }
    enum Answer: Equatable { case value(Double), missing, silent }

    private let smc: any Source, others: () -> Double?
    private lazy var graphics = smc.names(from: "Tg")
    /// `cpuElsewhere`: the hottest part of the chip by the second way.
    init(_ smc: any Source, cpuElsewhere: @escaping () -> Double?) { self.smc = smc; others = cpuElsewhere }
    /// Opens the way to the sensors. Nothing goes on while it is open, and it is closed when this is let go.
    convenience init() {
        let hid = Lazy { HIDTemperatures() }
        self.init(SMC(), cpuElsewhere: { hid.value?.hottestDie() })
    }
    private final class Lazy<T> { private let make: () -> T?; init(_ m: @escaping () -> T?) { make = m }; lazy var value: T? = make() }

    /// The hottest part of the processor, alone: one question.
    func processor() -> Double? { warm("TCMb") ?? others() }
    func look() -> Look {
        var l = Look()
        l.cpu = processor()
        // A graphics processor that is switched off answers with a few degrees. That is no temperature.
        l.gpu = graphics.compactMap(warm).max()
        l.ssd = warm("TH0x")
        l.battery = ["TB0T", "TB1T", "TB2T"].compactMap(warm).max()
        l.fans = fans()
        if case .value(let w) = smc.number("PSTR"), w > 0, w < 2000 { l.watts = (w * 10).rounded() / 10 }
        return l
    }
    private func warm(_ key: String) -> Double? {
        guard case .value(let c) = smc.number(key), c >= 10, c <= 130 else { return nil }
        return (c * 10).rounded() / 10
    }
    /// No fan is known only when the controller answers and has no such thing. One that stands still turns 0 times, which is a reading.
    private func fans() -> [LiveStats.Fan]? {
        switch smc.number("FNum") {
        case .silent: return nil
        case .missing: if case .value = smc.number("#KEY") { return [] }; return nil
        case .value(let n):
            guard (0...8).contains(n) else { return nil }
            var all: [LiveStats.Fan] = []
            for i in 0..<Int(n) {
                guard case .value(let rpm) = smc.number("F\(i)Ac"), (0...20_000).contains(rpm) else { return nil }
                var most: Int?; if case .value(let m) = smc.number("F\(i)Mx"), (1...20_000).contains(m) { most = Int(m) }
                all.append(.init(rpm: Int(rpm.rounded()), most: most))
            }
            return all
        }
    }
}

/// The controller. Only its three questions are used: what is there, of what kind, and how much. The one that sets something is not in here.
private final class SMC: PrivateSensors.Source {
    private var port: io_connect_t = 0
    private var kinds: [UInt32: (size: UInt32, type: UInt32)] = [:]
    private static let length = 80, ask: UInt8 = 5, name: UInt8 = 8, kind: UInt8 = 9, absent: UInt8 = 0x84
    init() {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC")); guard s != 0 else { return }
        defer { IOObjectRelease(s) }
        if IOServiceOpen(s, mach_task_self_, 0, &port) != KERN_SUCCESS { port = 0 }
    }
    deinit { if port != 0 { IOServiceClose(port) } }

    private enum Reply { case bytes([UInt8]), missing, silent }
    /// One question of 80 bytes: the key at 0, the size and kind of a value at 28 and 32, what is asked at 42, a number at 44, and the value itself from 48. The answer says at 40 how it went.
    private func call(_ what: UInt8, key: UInt32 = 0, size: UInt32 = 0, index: UInt32 = 0) -> Reply {
        guard port != 0 else { return .silent }
        var into = [UInt8](repeating: 0, count: Self.length), out = into, n = Self.length
        into.withUnsafeMutableBytes { b in
            b.storeBytes(of: key, toByteOffset: 0, as: UInt32.self); b.storeBytes(of: size, toByteOffset: 28, as: UInt32.self)
            b[42] = what; b.storeBytes(of: index, toByteOffset: 44, as: UInt32.self)
        }
        guard IOConnectCallStructMethod(port, 2, into, Self.length, &out, &n) == KERN_SUCCESS, n == Self.length else { return .silent }
        return out[40] == 0 ? .bytes(out) : out[40] == Self.absent ? .missing : .silent
    }
    private static func word(_ b: [UInt8], _ at: Int) -> UInt32 { b.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self) } }
    private static func code(_ s: String) -> UInt32 { s.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) } }
    private static func text(_ c: UInt32) -> String { String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: c >> $0) }, as: UTF8.self) }

    func number(_ key: String) -> PrivateSensors.Answer {
        let k = Self.code(key)
        if kinds[k] == nil {
            switch call(Self.kind, key: k) {
            case .bytes(let b): kinds[k] = (Self.word(b, 28), Self.word(b, 32))
            case .missing: return .missing
            case .silent: return .silent
            }
        }
        guard let kind = kinds[k], kind.size <= 32, case .bytes(let b) = call(Self.ask, key: k, size: kind.size) else { return .silent }
        let v = b[48...].map { $0 }
        switch Self.text(kind.type) {
        case "flt " where kind.size == 4: let f = Double(Float(bitPattern: Self.word(v, 0))); return f.isFinite ? .value(f) : .silent
        case "ui8 " where kind.size == 1: return .value(Double(v[0]))
        case "ui16" where kind.size == 2: return .value(Double(UInt16(v[0]) << 8 | UInt16(v[1])))
        case "ui32" where kind.size == 4: return .value(Double(UInt32(bigEndian: Self.word(v, 0))))
        default: return .silent
        }
    }
    /// The keys are in order, so the first one that begins so is found by halves, and not by reading some two thousand.
    func names(from begin: String) -> [String] {
        guard case .value(let n) = number("#KEY"), n > 0, n < 20_000 else { return [] }
        func at(_ i: Int) -> String? { if case .bytes(let b) = call(Self.name, index: UInt32(i)) { return Self.text(Self.word(b, 0)) }; return nil }
        var low = 0, high = Int(n)
        while low < high { let mid = (low + high) / 2; guard let k = at(mid) else { return [] }; if k < begin { low = mid + 1 } else { high = mid } }
        var out: [String] = []
        while low < Int(n), out.count < 64, let k = at(low), k.hasPrefix(begin) { out.append(k); low += 1 }
        return out
    }
}

/// The sensors that macOS lists beside keyboards and mice. Their calls are not in the public headers, so each is looked up by name, and without all of them there are none.
private final class HIDTemperatures {
    private typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias Match = @convention(c) (CFTypeRef, CFDictionary) -> Void
    private typealias Services = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias Property = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias Event = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias Number = @convention(c) (CFTypeRef, Int32) -> Double
    private static let page = 0xff00, usage = 5, kind: Int64 = 15
    private let client: CFTypeRef, sensors: [CFTypeRef], event: Event, number: Number

    init?() {
        guard let lib = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else { return nil }
        func find<T>(_ name: String, _: T.Type) -> T? { dlsym(lib, name).map { unsafeBitCast($0, to: T.self) } }
        guard let create = find("IOHIDEventSystemClientCreate", Create.self), let match = find("IOHIDEventSystemClientSetMatching", Match.self),
              let services = find("IOHIDEventSystemClientCopyServices", Services.self), let property = find("IOHIDServiceClientCopyProperty", Property.self),
              let event = find("IOHIDServiceClientCopyEvent", Event.self), let number = find("IOHIDEventGetFloatValue", Number.self),
              let client = create(nil)?.takeRetainedValue() else { return nil }
        match(client, ["PrimaryUsagePage": Self.page, "PrimaryUsage": Self.usage] as CFDictionary)
        let all = services(client)?.takeRetainedValue() as? [CFTypeRef] ?? []
        // On the chip itself. The first two names are of older chips. The others are batteries, drives and boards.
        sensors = all.filter { s in (property(s, "Product" as CFString)?.takeRetainedValue() as? String).map { n in ["pACC", "eACC"].contains { n.hasPrefix($0) } || n.contains("tdie") } ?? false }
        self.client = client; self.event = event; self.number = number
        if sensors.isEmpty { return nil }
    }
    func hottestDie() -> Double? {
        sensors.compactMap { s -> Double? in
            guard let e = event(s, Self.kind, 0, 0)?.takeRetainedValue() else { return nil }
            let c = number(e, Int32(Self.kind << 16)); return c.isFinite && c >= 10 && c <= 130 ? c : nil
        }.max().map { ($0 * 10).rounded() / 10 }
    }
}
