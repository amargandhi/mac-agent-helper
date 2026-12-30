import CoreAudio
import CoreWLAN
import CoreBluetooth
import Foundation
import HelperCore
import IOBluetooth
import IOKit
import IOKit.usb
import SystemConfiguration

// Each of these reads one thing and says when it changes. It listens only while a rule or a session waits for it: `use(false)` takes every listener away again.

/// Where the sound goes, and whether there is any. The sound service of macOS can stop answering, and Keep awake must not stop with it:
/// `look` is asked through a `LateAnswer`, and listening is begun and ended on a queue of its own.
final class AwakeAudio: @unchecked Sendable {
    struct Output: Equatable, Sendable { var id: AudioDeviceID, uid: String, name: String, external: Bool, playing: Bool? }
    struct Look: Equatable, Sendable { var said: Bool, now: Output?, all: [Output] }      // said: macOS told us; with no `now` there is no output at all
    var changed: (@Sendable () -> Void)?
    private let lock = NSLock(), queue = DispatchQueue(label: "agenthelper.awake.audio"), work = DispatchQueue(label: "agenthelper.awake.audio.listen", qos: .utility); private var followed: AudioDeviceID?, isOn = false
    private static let running = address(kAudioDevicePropertyDeviceIsRunningSomewhere), outputs = [address(kAudioHardwarePropertyDefaultOutputDevice), address(kAudioHardwarePropertyDevices)]
    private lazy var heard: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.follow(); self?.changed?() }
    private lazy var played: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.changed?() }
    var isListening: Bool { lock.withLock { isOn } }

    func use(_ on: Bool) {
        guard lock.withLock({ if isOn == on { return false }; isOn = on; return true }) else { return }
        work.async { [self] in listen(on); if on { changed?() } }      // looked at once more when it listens: something may have changed just before
    }
    private func listen(_ on: Bool) {
        for a in Self.outputs { var a = a; _ = on ? AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, queue, heard) : AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, queue, heard) }
        follow()
    }
    /// Listens to the device in use now, and no longer to the one before.
    private func follow() {
        let now = isListening ? Self.current() : nil
        let (old, new) = lock.withLock { let o = followed; followed = now; return (o, now) }; guard old != new else { return }
        var a = Self.running; if let old { AudioObjectRemovePropertyListenerBlock(old, &a, queue, played) }; if let new { AudioObjectAddPropertyListenerBlock(new, &a, queue, played) }
    }
    static func look() -> Look { let id = current(); return Look(said: id != nil, now: id.flatMap { $0 == kAudioObjectUnknown ? nil : output($0) }, all: all()) }
    private static func all() -> [Output] {
        var a = address(kAudioHardwarePropertyDevices), n: UInt32 = 0; let me = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(me, &a, 0, nil, &n) == noErr, n > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(n) / MemoryLayout<AudioDeviceID>.size); guard AudioObjectGetPropertyData(me, &a, 0, nil, &n, &ids) == noErr else { return [] }
        return ids.prefix(Int(n) / MemoryLayout<AudioDeviceID>.size).filter { id in var s = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput), n: UInt32 = 0; return AudioObjectGetPropertyDataSize(id, &s, 0, nil, &n) == noErr && n > 0 }.compactMap(output)
    }
    private static func address(_ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: scope, mElement: kAudioObjectPropertyElementMain) }
    private static func number(_ id: AudioObjectID, _ s: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var a = address(s, scope), v: UInt32 = 0, n = UInt32(MemoryLayout<UInt32>.size); return AudioObjectGetPropertyData(id, &a, 0, nil, &n, &v) == noErr ? v : nil
    }
    private static func text(_ id: AudioObjectID, _ s: AudioObjectPropertySelector) -> String? {
        var a = address(s), v: Unmanaged<CFString>?, n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size); return AudioObjectGetPropertyData(id, &a, 0, nil, &n, &v) == noErr ? v?.takeRetainedValue() as String? : nil
    }
    private static func current() -> AudioDeviceID? { number(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice) }
    private static func output(_ id: AudioDeviceID) -> Output? {
        guard let uid = text(id, kAudioDevicePropertyDeviceUID) else { return nil }
        // The headphone socket is built in too, so it is told apart by what is plugged in.
        let own = number(id, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn, socket = number(id, kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput) == 0x6864_706E /* hdpn */ || uid.contains("Headphone")
        return Output(id: id, uid: Text.safe(uid, max: 250), name: Text.safe(text(id, kAudioObjectPropertyName) ?? "Sound output", max: 50), external: !own || socket, playing: number(id, kAudioDevicePropertyDeviceIsRunningSomewhere).map { $0 != 0 })
    }
    deinit { if isOn { isOn = false; listen(false) } }
}

/// The name of the Wi-Fi network. Keep awake must never wait for the Wi-Fi service of macOS, which can take for ever.
typealias AwakeWiFi = LateAnswer<String>
extension LateAnswer<String> { static func wifiName() -> AwakeWiFi { AwakeWiFi { CWWiFiClient.shared().interface()?.ssid() } } }

/// Displays that come and go. macOS calls back about them only in a program that takes events as an app does (NSApp.run). The helper does not, and without that the call never came.
/// So they are counted every three seconds, which asks no display anything, and only while somebody waits for one. With no `every` there is no timer: `count` is called on a beat that is there anyway.
final class AwakeScreens: @unchecked Sendable {
    var changed: (@Sendable () -> Void)?
    let every: TimeInterval?; private let lock = NSLock(), read: @Sendable () -> AwakeWorld.Screens?, queue = DispatchQueue(label: "agenthelper.awake.screens", qos: .utility)
    private var timer: DispatchSourceTimer?, last: AwakeWorld.Screens?, isOn = false, isAsked = false
    init(every: TimeInterval? = 3, read: @escaping @Sendable () -> AwakeWorld.Screens? = AwakeWatch.screens) { self.every = every; self.read = read }
    var isListening: Bool { lock.withLock { isOn } }
    var isCounting: Bool { lock.withLock { isAsked } }

    func use(_ on: Bool) {
        guard on != isListening else { return }; let now = on ? read() : nil
        lock.withLock {
            guard on else { timer?.cancel(); timer = nil; last = nil; isOn = false; return }; guard !isOn else { return }
            last = now; isOn = true; guard let every else { return }; let t = DispatchSource.makeTimerSource(queue: .global(qos: .utility)); t.schedule(deadline: .now() + every, repeating: every, leeway: .milliseconds(Int(every * 200)))
            t.setEventHandler { [weak self] in self?.look() }; t.resume(); timer = t
        }
    }
    /// On a queue of its own, one at a time: a display service that does not answer holds nobody up.
    func count() {
        guard lock.withLock({ if !isOn || isAsked { return false }; isAsked = true; return true }) else { return }
        queue.async { [weak self] in guard let self else { return }; look(); lock.withLock { self.isAsked = false } }
    }
    private func look() { let now = read(); if lock.withLock({ defer { last = now }; return isOn && last != now }) { changed?() } }
    deinit { timer?.cancel() }
}

/// The USB devices that are plugged in.
final class AwakeUSB: @unchecked Sendable {
    var changed: (@Sendable () -> Void)?
    private let lock = NSLock(), queue = DispatchQueue(label: "agenthelper.awake.usb"); private var port: IONotificationPortRef?, iterators: [io_iterator_t] = []
    var isListening: Bool { lock.withLock { port != nil } }

    func use(_ on: Bool) {
        lock.withLock {
            if !on { for i in iterators { IOObjectRelease(i) }; iterators = []; if let port { IONotificationPortDestroy(port) }; port = nil; return }
            guard port == nil, let p = IONotificationPortCreate(kIOMainPortDefault) else { return }
            port = p; IONotificationPortSetDispatchQueue(p, queue); let me = Unmanaged.passUnretained(self).toOpaque()
            for n in [kIOFirstMatchNotification, kIOTerminatedNotification] {
                var i: io_iterator_t = 0
                guard IOServiceAddMatchingNotification(p, n, IOServiceMatching("IOUSBHostDevice"), { c, i in AwakeUSB.drain(i); if let c { Unmanaged<AwakeUSB>.fromOpaque(c).takeUnretainedValue().changed?() } }, me, &i) == KERN_SUCCESS else { continue }
                Self.drain(i); iterators.append(i)      // has to be emptied before the next one is reported
            }
        }
    }
    private static func drain(_ i: io_iterator_t) { while case let x = IOIteratorNext(i), x != 0 { IOObjectRelease(x) } }
    /// maker-product → name. nil: could not be read.
    func read() -> [String: String]? {
        var i: io_iterator_t = 0; guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &i) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(i) }; var out: [String: String] = [:]
        while case let x = IOIteratorNext(i), x != 0 {
            defer { IOObjectRelease(x) }
            func value(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(x, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
            guard let v = value("idVendor") as? Int, let p = value("idProduct") as? Int else { continue }
            out[String(format: "%04x-%04x", v, p)] = Text.safe((value("USB Product Name") as? String)?.trimmingCharacters(in: .whitespaces) ?? "USB device", max: 50)
        }
        return out
    }
    deinit { use(false) }
}

/// This Mac's own addresses and the name servers it uses.
final class AwakeNet: @unchecked Sendable {
    struct Names: Equatable, Sendable { var addresses: [String], dns: [String] }
    var changed: (@Sendable () -> Void)?
    private let lock = NSLock(), queue = DispatchQueue(label: "agenthelper.awake.net"); private var store: SCDynamicStore?
    private static let patterns = ["State:/Network/Interface/.*/IPv4", "State:/Network/Interface/.*/IPv6", "State:/Network/Service/.*/DNS", "State:/Network/Global/DNS"]
    var isListening: Bool { lock.withLock { store != nil } }

    func use(_ on: Bool) {
        lock.withLock {
            if !on { if let store { SCDynamicStoreSetDispatchQueue(store, nil) }; store = nil; return }
            guard store == nil else { return }
            var c = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
            guard let s = SCDynamicStoreCreate(nil, "Mac Agent Helper" as CFString, { _, _, c in if let c { Unmanaged<AwakeNet>.fromOpaque(c).takeUnretainedValue().changed?() } }, &c) else { return }
            SCDynamicStoreSetNotificationKeys(s, nil, Self.patterns as CFArray); SCDynamicStoreSetDispatchQueue(s, queue); store = s
        }
    }
    func read() -> Names? {
        guard let s = SCDynamicStoreCreate(nil, "Mac Agent Helper" as CFString, nil, nil), let all = SCDynamicStoreCopyMultiple(s, nil, Self.patterns as CFArray) as? [String: [String: Any]] else { return nil }
        var ip: Set<String> = [], dns: Set<String> = []
        for (k, v) in all {
            if k.hasSuffix("/DNS") { dns.formUnion(v["ServerAddresses"] as? [String] ?? []); dns.formUnion(v["SearchDomains"] as? [String] ?? []); if let d = v["DomainName"] as? String { dns.insert(d) } } else if !k.contains("/lo0/") { ip.formUnion(v["Addresses"] as? [String] ?? []) }
        }
        return Names(addresses: ip.sorted(), dns: Set(dns.map { $0.lowercased() }).sorted())
    }
    deinit { use(false) }
}

/// Bluetooth devices that are paired. macOS asks the owner once, and only after somebody chose this.
final class AwakeBluetooth: NSObject, @unchecked Sendable {
    struct One: Equatable { var name: String, connected: Bool }
    var changed: (@Sendable () -> Void)?
    private let lock = NSLock(); private var seen: [String: One]?, note: IOBluetoothUserNotification?, ends: [IOBluetoothUserNotification] = [], asking: CBCentralManager?, isOn = false, looking = false
    /// macOS stops a program that asks without a text to show. A build outside the app has none, so there it is never asked.
    static var canAsk: Bool { Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil }
    static var allowed: Bool? { switch CBCentralManager.authorization { case .allowedAlways: true; case .notDetermined: nil; default: false } }
    var isListening: Bool { lock.withLock { isOn } }

    func ask() { guard Self.canAsk, Self.allowed == nil else { return }; DispatchQueue.main.async { [self] in let m = CBCentralManager(delegate: nil, queue: nil); lock.withLock { asking = m } } }
    func use(_ on: Bool) {
        guard !on || Self.canAsk && Self.allowed == true, lock.withLock({ if isOn == on { return false }; isOn = on; return true }) else { return }
        DispatchQueue.main.async { [self] in
            if on { let n = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(joined(_:device:))); lock.withLock { note = n }; look() } else { lock.withLock { note?.unregister(); note = nil; for e in ends { e.unregister() }; ends = []; seen = nil } }
        }
    }
    @objc private func joined(_ n: IOBluetoothUserNotification, device: IOBluetoothDevice) { if let e = device.register(forDisconnectNotification: self, selector: #selector(left(_:device:))) { lock.withLock { ends.append(e) } }; look() }
    @objc private func left(_ n: IOBluetoothUserNotification, device: IOBluetoothDevice) { n.unregister(); lock.withLock { ends.removeAll { $0 === n } }; look() }
    /// On the main thread, where macOS wants it. Everyone else gets what was last seen.
    private func look() {
        let all = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).compactMap { d in d.addressString.map { ($0.lowercased(), One(name: Text.safe(d.name ?? "Bluetooth device", max: 50), connected: d.isConnected())) } }
        let new = Dictionary(all, uniquingKeysWith: { a, _ in a }); if lock.withLock({ defer { seen = new }; return seen != new }) { changed?() }
    }
    /// nil: not allowed, or not looked at yet.
    func read() -> [String: One]? { guard Self.canAsk, Self.allowed == true else { return nil }; return lock.withLock { seen } }
    /// For the list of choices. Looks once when allowed.
    func list() -> [String: One] {
        guard Self.canAsk, Self.allowed == true else { return [:] }
        if let s = read() { return s }
        // A blocked main queue must never prevent an assertion renewal. look() tells the page when the list arrives.
        if Thread.isMainThread { look() }
        else if lock.withLock({ if looking { return false }; looking = true; return true }) {
            DispatchQueue.main.async { [self] in
                if Self.allowed == true { look() }
                lock.withLock { looking = false }
            }
        }
        return read() ?? [:]
    }
}

/// How busy the processor was over the last minutes. macOS sends no notice, so it is counted on the helper's own round, and only while somebody waits for it.
struct AwakeMeter: Sendable {
    private var kept: [(at: Double, busy: Double, all: Double)] = [], last: (busy: UInt32, all: UInt32)?
    static let gap = 120.0
    var isEmpty: Bool { kept.isEmpty }
    /// `at`: seconds that do not count sleep or a changed clock. The counters run over now and then, which the difference survives.
    mutating func add(at: Double, busy: UInt32, all: UInt32) {
        if let l = kept.last, at - l.at > Self.gap || at < l.at { self = .init() }      // nobody looked for a while: what came before says nothing about now
        if let l = kept.last, at - l.at < 4 { return }
        let b = last.map { Double(busy &- $0.busy) } ?? 0, a = last.map { Double(all &- $0.all) } ?? 0; last = (busy, all)
        kept.append((at, (kept.last?.busy ?? 0) + b, (kept.last?.all ?? 0) + a)); while kept.count > 2, at - kept[1].at >= 3600 { kept.removeFirst() }
    }
    /// Percent over the last minutes, or nil until it has been watched for that long.
    func use(minutes: Int) -> Double? {
        guard let l = kept.last, let f = kept.last(where: { l.at - $0.at >= Double(minutes) * 60 - 1 }), l.all > f.all else { return nil }
        return min(100, 100 * (l.busy - f.busy) / (l.all - f.all))
    }
    static func ticks() -> (busy: UInt32, all: UInt32)? {
        var i = host_cpu_load_info(), n = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride); let host = mach_host_self(); defer { mach_port_deallocate(mach_task_self_, host) }
        let ok = withUnsafeMutablePointer(to: &i) { p in p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &n) } }; guard ok == KERN_SUCCESS else { return nil }
        let t = i.cpu_ticks, busy = t.0 &+ t.1 &+ t.3; return (busy, busy &+ t.2)
    }
}
