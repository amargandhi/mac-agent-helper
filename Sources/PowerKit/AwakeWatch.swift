import AppKit
import CoreLocation
import Foundation
import HelperCore
import IOKit.ps
import Network

/// Reads this Mac for the conditions in use, and says when something changed. Tests use a made-up one.
protocol AwakeWatching: Sendable {
    /// Where the claims go, and the clock they run on.
    var mac: MacClaims { get }
    func start(_ changed: @escaping @Sendable () -> Void)
    /// `using`: the conditions somebody waits for. Nothing else is read.
    func world(using: Set<AwakeCondition>) -> AwakeWorld
    func choices() -> [AwakeChoice]
    /// Goes up when something that `choices` lists may have changed. Making that list anew is dear, so nobody does it while this stands still.
    var moved: Int { get }
    /// The same list with what changes by itself, without a word from macOS: how long nobody used the Mac.
    func again(_ list: [AwakeChoice]) -> [AwakeChoice]
    func sleepReading() -> (power: AwakeWorld.Power?, heat: AwakeWorld.Heat)
    /// The lid and the other displays at this moment.
    func lidNow() -> AwakeLid?
    var screenSession: Bool { get }
    func screenOffAfter() -> Double?
    @MainActor func saver() throws
    @MainActor func lockScreen() throws
    func processes(named q: String) -> [AwakeChoice]
    func transfers(in folder: URL) async -> [AwakeChoice]
    func feed(_ f: AwakeFeed)
    func askForLocation()
    func askForBluetooth()
    /// The drives that must not go to sleep now. Empty: none, and nothing is left behind on them.
    func keep(drives: [String])
    /// A helper that was stopped in the middle could not take its files off them.
    func tidy(drives: [String])
    func drive(_ id: String) -> AwakeDrive
    func file(ofJob id: String) -> String?
    func remember(job id: String, file: String)
}

extension AwakeWatching { var mac: MacClaims { .real }; func tidy(drives: [String]) {}; func lidNow() -> AwakeLid? { world(using: []).lid } }

/// macOS tells us about these, except displays: see `AwakeScreens`. The 15 second round reads them again, in case a message was missed.
final class AwakeWatch: AwakeWatching, @unchecked Sendable {
    private let lock = NSLock(), jobs = AwakeJobs(), vpn = AwakeVPN(), audio = AwakeAudio(), usb = AwakeUSB(), net = AwakeNet(), bluetooth = AwakeBluetooth(), screens = AwakeScreens(), wifi = AwakeWiFi.wifiName(), sound = LateAnswer { AwakeAudio.look() }, alive = AwakeDrives(markers: AwakeDriveMarker()), paths = NWPathMonitor()
    private var tell: (@Sendable () -> Void)?, tokens: [NSObjectProtocol] = [], path: NWPath?, drives: [String: DriveInfo]?, gone: [String: (at: Date, path: String)] = [:], own: [AwakeFeed.Job] = [], location: CLLocationManager?, names: [String: String] = [:], using: Set<String> = [], meter = AwakeMeter(), moves = 0
    private var changed: @Sendable () -> Void { { [weak self] in self?.lock.withLock { self?.moves += 1; return self?.tell }?() } }
    var moved: Int { lock.withLock { moves } }

    func start(_ changed: @escaping @Sendable () -> Void) {
        guard lock.withLock({ if tell != nil { return false }; tell = changed; return true }) else { return }
        let say = self.changed, ws = NSWorkspace.shared.notificationCenter, nc = NotificationCenter.default
        func on(_ c: NotificationCenter, _ n: Notification.Name, _ f: (@Sendable (Notification) -> Void)? = nil) { tokens.append(c.addObserver(forName: n, object: nil, queue: nil) { f?($0); say() }) }
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didActivateApplicationNotification] { tokens.append(ws.addObserver(forName: n, object: nil, queue: nil) { [weak self] _ in if self?.lock.withLock({ self?.moves += 1; return self?.using.contains("app") }) == true { say() } }) }     // people change app all the time: only when somebody waits for one
        for n in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] { on(ws, n) }
        on(ws, NSWorkspace.didUnmountNotification) { [weak self] n in if let p = (n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path { self?.lost(p) } }
        on(ws, NSWorkspace.didMountNotification) { [weak self] n in if let p = (n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path { self?.back(p) } }
        for n in [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange, .NSCalendarDayChanged] { on(nc, n) }
        _ = ProcessInfo.processInfo.thermalState      // has to be read once before macOS reports changes
        paths.pathUpdateHandler = { [weak self] p in self?.lock.withLock { self?.path = p }; say() }; paths.start(queue: DispatchQueue(label: "agenthelper.awake.path"))
        let me = Unmanaged.passUnretained(self).toOpaque()        // lives as long as the helper; taken back in deinit
        if let s = IOPSNotificationCreateRunLoopSource({ c in if let c { Unmanaged<AwakeWatch>.fromOpaque(c).takeUnretainedValue().changed() } }, me)?.takeRetainedValue() { CFRunLoopAddSource(CFRunLoopGetMain(), s, .commonModes); power = s }
        jobs.changed = say; vpn.changed = say; audio.changed = say; usb.changed = say; net.changed = say; bluetooth.changed = say; screens.changed = say; wifi.changed = { _ in say() }; sound.changed = { _ in say() }; alive.changed = say
    }
    private var power: CFRunLoopSource?
    deinit {
        guard tell != nil else { return }
        for t in tokens { NSWorkspace.shared.notificationCenter.removeObserver(t); NotificationCenter.default.removeObserver(t) }
        if let power { CFRunLoopRemoveSource(CFRunLoopGetMain(), power, .commonModes) }
        paths.cancel()
    }

    // A last reading must not change which conditions we listen for.
    func sleepReading() -> (power: AwakeWorld.Power?, heat: AwakeWorld.Heat) { (Self.power(), Self.heat(ProcessInfo.processInfo.thermalState)) }
    func lidNow() -> AwakeLid? { MacPower.lidState() }
    var screenSession: Bool { Self.hasScreenSession }
    func screenOffAfter() -> Double? { MacPower.screenOffAfter() }
    @MainActor func saver() throws {
        let app = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
        guard NSWorkspace.shared.open(app) else { throw Failure(.failed, "The screen saver didn't start. Check Screen Saver in System Settings.") }
    }
    @MainActor func lockScreen() throws {
        let missing = Failure(.notMet, "This app can't lock the screen on this version of macOS. Use Lock Screen in the Apple menu.")
        guard let login = dlopen("/System/Library/PrivateFrameworks/login.framework/login", RTLD_LAZY | RTLD_LOCAL) else { throw missing }
        defer { dlclose(login) }
        guard let symbol = dlsym(login, "SACLockScreenImmediate") else { throw missing }
        let run = unsafeBitCast(symbol, to: (@convention(c) () -> Int32).self)
        guard run() == 0 else { throw Failure(.failed, "macOS couldn't lock the screen. Use Lock Screen in the Apple menu.") }
    }

    // MARK: Drives, from the part of the helper that reads them
    func feed(_ f: AwakeFeed) {
        lock.withLock {
            let was = offered; defer { if offered != was { moves += 1 } }
            own = f.jobs; names = f.driveNames; guard let d = f.drives else { drives = nil; return }      // the last reading failed: not known, which matches nothing
            let new = Dictionary(d.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            // A scan that began after a drive went and still lists it knows better. It takes ten seconds at most.
            if let at = f.drivesAt { gone = gone.filter { at < $0.value.at.addingTimeInterval(10) } }
            drives = new
        }
    }
    /// What `choices` says of drives and of our own jobs. How full a drive is changes all the time and is not in it.
    private var offered: Set<[String]> { Set((drives ?? [:]).values.map { ["drive", $0.id, $0.label ?? $0.name, $0.kind.rawValue, gone[$0.id] == nil ? "" : "gone"] } + own.map { ["job", $0.id] } + (drives == nil ? [["unread"]] : [])) }
    func lost(_ path: String) { lock.withLock { for (id, d) in drives ?? [:] where d.mountPath == path { gone[id] = (Date(), path) } } }
    /// By where it was: a scan in between may have taken it off the list, and one that is plugged in again within ten seconds must count at once.
    func back(_ path: String) { lock.withLock { gone = gone.filter { $0.value.path != path } } }

    // MARK: Reading
    func world(using c: Set<AwakeCondition>) -> AwakeWorld {
        let kinds = Set(c.map(\.kind)), named = Self.named(c); lock.withLock { using = kinds }
        // Every one of these listens only while somebody waits for it.
        audio.use(kinds.contains("audio")); usb.use(kinds.contains("usb")); bluetooth.use(kinds.contains("bluetooth")); net.use(named); screens.use(kinds.contains("screen"))
        var w = world(reading: c); for case .processor(_, let m) in c { w.busy[m] = busy(m) }
        if !kinds.contains("processor") { lock.withLock { if !meter.isEmpty { meter = .init() } } }
        return w
    }
    private static func named(_ c: Set<AwakeCondition>) -> Bool { c.contains { switch $0 { case .address, .dns: true; default: false } } }
    /// Reads without listening for anything, which is all the list of choices needs.
    private func world(reading c: Set<AwakeCondition>, open: [String: String] = [:]) -> AwakeWorld {
        var w = AwakeWorld(); let kinds = Set(c.map(\.kind)); read(kinds, Self.named(c), &w)
        w.power = Self.power(); w.lid = MacPower.lidState(); w.heat = Self.heat(ProcessInfo.processInfo.thermalState); w.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        if kinds.contains("app"), Self.hasScreenSession {
            w.apps = Set(NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.compactMap(\.bundleIdentifier)); w.front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier; w.frontKnown = true
            for case .app(let b) in c { w.titles["app:" + b] = (open[b] ?? Self.appName(b)).map { $0 + " open" } }
            for case .front(let b) in c { w.titles["front:" + b] = (open[b] ?? Self.appName(b)).map { $0 + " in front" } }
        }
        if kinds.contains("screen") { w.screens = Self.screens() }
        if kinds.contains("network") {
            w.net = network(); if c.contains(where: { if case .wifiName = $0 { true } else { false } }) { w.wifiName = wifi.now() }
        }
        if kinds.contains("vpn") { let all = vpn.read(); for case .vpn(let id) in c { w.vpns[id] = all[id]?.connected; w.titles["vpn:" + id] = all[id]?.title } }
        let (d, lost, mine, known) = lock.withLock { (drives, gone, own, names) }
        w.drives = d.map { Set($0.keys).subtracting(lost.keys) }
        for case .drive(let id) in c { w.titles["drive:" + id] = d?[id].map { $0.label ?? $0.name } ?? known[id] }
        if kinds.contains("job") {
            let running = jobs.running(wanted: Set(c.compactMap { if case .job(let j) = $0, j.hasPrefix("t_") { j } else { nil } }))
            var all = running.state; for j in ["move", "backup", "sync"] { all[j] = mine.contains { $0.id == j } }
            w.jobs = all; w.looking = running.looking; for (k, v) in running.titles { w.titles["job:" + k] = v }
        }
        for case .pid(let p) in c { w.titles["pid:\(p)"] = ProcessLook.path(p).map { ($0 as NSString).lastPathComponent } }
        return w
    }
    private func read(_ kinds: Set<String>, _ named: Bool, _ w: inout AwakeWorld) {
        if kinds.contains("audio"), let s = sound.now(), s.said { let o = s.now; w.audio = .init(external: o?.external ?? false, output: o?.uid, playing: o?.playing); for d in s.all { w.titles["audio:" + d.uid] = "Sound through " + d.name } }
        if kinds.contains("usb"), let all = usb.read() { w.usb = Set(all.keys); for (k, v) in all { w.titles["usb:" + k] = v } }
        if kinds.contains("bluetooth") { let all = bluetooth.read(); w.bluetooth = all.map { Set($0.filter(\.value.connected).keys) }; w.bluetoothNote = AwakeBluetooth.allowed == false ? "Allow Bluetooth for Mac Agent Helper in System Settings." : AwakeBluetooth.allowed == nil ? "Allow Bluetooth to match a device." : nil; for (k, v) in all ?? [:] { w.titles["bt:" + k] = v.name } }
        if named, let n = net.read() { w.addresses = n.addresses; w.dns = n.dns }
        if kinds.contains("idle") { w.idle = Self.idle() }
    }
    private func busy(_ minutes: Int) -> Double? { let t = AwakeMeter.ticks(), at = ProcessInfo.processInfo.systemUptime; return lock.withLock { if let t { meter.add(at: at, busy: t.busy, all: t.all) }; return meter.use(minutes: minutes) } }
    static func idle() -> TimeInterval? { hasScreenSession ? CGEventType(rawValue: ~0).map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) } : nil }
    /// What is being listened to, for tests: nothing at all when nobody waits for it.
    var listening: Set<String> { Set([("audio", audio.isListening), ("usb", usb.isListening), ("net", net.isListening), ("bluetooth", bluetooth.isListening), ("screens", screens.isListening), ("drives", alive.isRunning), ("processor", lock.withLock { !meter.isEmpty })].filter(\.1).map(\.0)) }

    // MARK: Drives that must stay awake
    func keep(drives ids: [String]) { alive.keep(here(ids)) }
    func tidy(drives ids: [String]) { alive.tidy(here(ids)) }
    private func here(_ ids: [String]) -> [String: String] {
        lock.withLock { (drives ?? [:]).filter { ids.contains($0.key) && gone[$0.key] == nil && $0.value.kind != .internal && $0.value.spaceKnown != false } }.compactMapValues(\.mountPath)      // one that no longer says how full it is has stopped answering
    }
    func drive(_ id: String) -> AwakeDrive {
        let (d, lost, known) = lock.withLock { (drives?[id], gone[id] != nil, names[id]) }, title = Text.safe(d.map { $0.label ?? $0.name } ?? known ?? id, max: 60)
        if d == nil || lost { return AwakeDrive(id: id, title: title, state: .waiting, note: "Not connected.") }
        if d?.spaceKnown == false { return AwakeDrive(id: id, title: title, state: .unavailable, note: "This drive is not answering. It is left alone until it does.") }
        let s = alive.state(id); return AwakeDrive(id: id, title: title, state: s?.state ?? .waiting, note: s?.note)
    }
    static func power() -> AwakeWorld.Power? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }; var unread = false
        for s in list {
            guard let d = IOPSGetPowerSourceDescription(blob, s)?.takeUnretainedValue() as? [String: Any], let kind = d[kIOPSTypeKey] as? String else { unread = true; continue }
            guard kind == kIOPSInternalBatteryType else { continue }
            let percent = (d[kIOPSCurrentCapacityKey] as? Int).flatMap { n in (d[kIOPSMaxCapacityKey] as? Int).flatMap { $0 > 0 ? n * 100 / $0 : nil } }
            let from = d[kIOPSPowerSourceStateKey] as? String
            return .init(battery: true, mains: from == kIOPSACPowerValue ? true : from == kIOPSBatteryPowerValue ? false : nil, charging: d[kIOPSIsChargingKey] as? Bool, percent: percent)
        }
        return unread ? nil : .init(battery: false, mains: true, charging: false, percent: nil)      // one that says nothing may be the battery
    }
    static func heat(_ t: ProcessInfo.ThermalState) -> AwakeWorld.Heat { switch t { case .nominal: .normal; case .fair: .warm; case .serious: .serious; case .critical: .critical; @unknown default: .serious } }
    /// Without a signed-in desktop there are no apps or displays to read: that is unknown, not none.
    static var hasScreenSession: Bool { CGSessionCopyCurrentDictionary() != nil }
    static func screens() -> AwakeWorld.Screens? {
        guard hasScreenSession else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: 32), n: UInt32 = 0
        guard CGGetOnlineDisplayList(32, &ids, &n) == .success else { return nil }
        let on = ids.prefix(Int(n)); return .init(count: on.count, external: on.contains { CGDisplayIsBuiltin($0) == 0 }, mirrored: on.contains { CGDisplayIsInMirrorSet($0) != 0 })
    }
    private func network() -> AwakeWorld.Net? {
        guard let p = lock.withLock({ path }) else { return nil }
        let on = p.status == .satisfied; return .init(wifi: on && p.usesInterfaceType(.wifi), ethernet: on && p.usesInterfaceType(.wiredEthernet))
    }
    private static func appName(_ bundle: String) -> String? {
        if let n = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.localizedName { return n }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle).map { $0.deletingPathExtension().lastPathComponent }
    }

    // MARK: What can be chosen
    func choices() -> [AwakeChoice] {
        var c: Set<AwakeCondition> = [.external, .mirror, .screens(2), .wifi, .ethernet, .mains, .battery, .charging, .job("move"), .job("backup"), .job("sync")]
        let apps = Self.hasScreenSession ? NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular } : []
        // Asking macOS for the name of each app again, by its id, was most of what this list cost.
        var open: [String: String] = [:]; for a in apps { if let b = a.bundleIdentifier { c.formUnion([.app(b), .front(b)]); if open[b] == nil { open[b] = a.localizedName } } }
        for d in lock.withLock({ drives ?? [:] }).values where d.kind != .internal { c.insert(.drive(d.id)) }     // the internal disk is always there
        for id in vpn.read().keys { c.insert(.vpn(id)) }
        let name = wifi.now(); if let name { c.insert(.wifiName(name)) }
        c.formUnion([.playing, .otherOutput, .idle(10), .used(10)]); for o in sound.now()?.all ?? [] { c.insert(.output(o.uid)) }
        for d in (usb.read() ?? [:]).keys { c.insert(.usb(d)) }; let paired = bluetooth.list(); for d in paired.keys { c.insert(.bluetooth(d)) }
        let names = net.read(); for a in names?.addresses ?? [] where !a.hasPrefix("fe80") { if let x = AwakeAddress(a) { c.insert(.address(x)) } }; for d in names?.dns ?? [] { c.insert(.dns(d)) }
        let w = world(reading: c, open: open), logic = AwakeLogic(), hasBattery = w.power?.battery != false
        var out = c.filter { hasBattery || ![.mains, .battery, .charging].contains($0) }.map { x -> AwakeChoice in let m = logic.match(x.id, w, now: Date(), started: ProcessLook.life); return AwakeChoice(id: x.id, kind: m.kind, title: m.title, now: m.match, note: m.note) }
        // Not measured until somebody waits for it, so there is nothing to say about now.
        for p in [AwakeCondition.processor(50, minutes: 5), .processor(80, minutes: 10)] { out.append(AwakeChoice(id: p.id, kind: p.kind, title: AwakeLogic.title(p, w), now: .unknown, note: "Measured only while a rule uses it.")) }
        if AwakeBluetooth.canAsk, AwakeBluetooth.allowed != true { out.append(AwakeChoice(id: "bt:", kind: "bluetooth", title: "One Bluetooth device", now: .unknown, note: AwakeBluetooth.allowed == nil ? "Allow Bluetooth to match a device." : "Allow Bluetooth for Mac Agent Helper in System Settings.", asks: "bluetooth")) }
        if name == nil { out.append(AwakeChoice(id: "net:", kind: "network", title: "One Wi-Fi network", now: .unknown, note: "Allow Location to match this Wi-Fi network.", asks: "location")) }
        return out
    }
    func again(_ list: [AwakeChoice]) -> [AwakeChoice] {
        var w = AwakeWorld(); w.idle = Self.idle(); let logic = AwakeLogic(), now = Date()
        return list.map { c in guard c.kind == "idle" else { return c }; let m = logic.match(c.id, w, now: now, started: ProcessLook.life); var c = c; c.now = m.match; c.note = m.note; return c }
    }
    /// The owner's own processes, by program name only. What they were started with is never read.
    func processes(named q: String) -> [AwakeChoice] {
        let low = q.lowercased()
        return ProcessLook.mine().compactMap { p -> (Int32, String)? in ProcessLook.path(p).map { (p, ($0 as NSString).lastPathComponent) } }.filter { low.isEmpty || $0.1.lowercased().contains(low) || String($0.0) == low }.sorted { ($0.1.lowercased(), $0.0) < ($1.1.lowercased(), $1.0) }.prefix(40)
            .map { AwakeChoice(id: "pid:\($0.0)", kind: "command", title: Text.safe($0.1, max: 60), now: .yes, note: "Process \($0.0)") }
    }
    func transfers(in folder: URL) async -> [AwakeChoice] { await jobs.list(folder) }
    func file(ofJob id: String) -> String? { jobs.file(id) }
    func remember(job id: String, file: String) { jobs.remember(id, file: file) }

    func askForBluetooth() { bluetooth.ask() }
    /// Only when somebody chooses one Wi-Fi network by name. macOS asks once.
    func askForLocation() {
        DispatchQueue.main.async { [self] in
            let m = CLLocationManager(); lock.withLock { location = m }
            if m.authorizationStatus == .notDetermined { m.requestWhenInUseAuthorization() }
        }
    }
}
extension ProcessLook {
    static func mine() -> [Int32] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())], n = 0
        guard sysctl(&mib, 4, nil, &n, nil, 0) == 0 else { return [] }
        var k = [kinfo_proc](repeating: kinfo_proc(), count: n / MemoryLayout<kinfo_proc>.stride + 32); n = k.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &k, &n, nil, 0) == 0 else { return [] }
        return k.prefix(n / MemoryLayout<kinfo_proc>.stride).filter { $0.kp_proc.p_stat != SZOMB && $0.kp_proc.p_pid > 1 }.map(\.kp_proc.p_pid)
    }
}
