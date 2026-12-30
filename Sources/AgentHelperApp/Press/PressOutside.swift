import AppKit
import ServiceManagement
import AppUI
import HelperCore

/// What a press would do outside this app (open a page, start a program, copy, quit) is written down and not done. Set up once, only for `--press`.
@MainActor enum PressOutside {
    /// What was asked for since the last look, with its time.
    private(set) static var heard: [(what: String, at: Double)] = []
    static func forget() { heard = [] }
    static func note(_ what: String) { heard.append((what, PressWatch.now())) }
    nonisolated static func say(_ what: String) { if Thread.isMainThread { MainActor.assumeIsolated { note(what) } } else { DispatchQueue.main.async { note(what) } } }

    /// A menu that opened: its items are read, one of them can be picked, and it closes at once.
    private(set) static var menus: [(menu: NSMenu, at: Double)] = []
    static var picking: ((NSMenu) -> Void)?
    static func forgetMenus() { menus = [] }

    static func start() {
        AppModel.heard = { verb, args in
            let words = args.sorted { $0.key < $1.key }.map { k, v in "\(k)=\(String(decoding: (try? JSONEncoder().encode(v)) ?? Data(), as: UTF8.self).prefix(90))" }
            note("asks: \(verb) \(words.joined(separator: " "))")
        }
        SettingsLinker.opener = { note("opens Settings: \($0.isEmpty ? "as it was left" : $0)") }
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
            guard let m = n.object as? NSMenu, m.supermenu == nil else { return }
            MainActor.assumeIsolated {
                menus.append((m, PressWatch.now())); let pick = picking; picking = nil
                RunLoop.main.perform(inModes: [.eventTracking, .common]) { MainActor.assumeIsolated { m.cancelTrackingWithoutAnimation(); pick?(m) } }
            }
        }
        workspace(); clipboard(); app(); panels(); programs()
    }
    private static func swap(_ c: AnyClass?, _ name: String, isStatic: Bool = false, _ block: Any) {
        let s = Selector(name)
        guard let c, let m = isStatic ? class_getClassMethod(c, s) : class_getInstanceMethod(c, s) else { return print("--   \(name) is not there, so it is not held back") }
        method_setImplementation(m, imp_implementationWithBlock(block))
    }
    private static func workspace() {
        typealias Done = @convention(block) (NSRunningApplication?, NSError?) -> Void
        let w = NSWorkspace.self
        swap(w, "openURL:", { _, u in say("opens \(u.absoluteString ?? "")"); return true } as @convention(block) (AnyObject, NSURL) -> Bool)
        swap(w, "openURL:configuration:completionHandler:", { _, u, _, done in say("opens \(u.absoluteString ?? "")"); done?(.current, nil) } as @convention(block) (AnyObject, NSURL, AnyObject, Done?) -> Void)
        swap(w, "openURLs:withApplicationAtURL:configuration:completionHandler:", { _, _, u, _, done in say("opens files with \(u.lastPathComponent ?? "")"); done?(.current, nil) } as @convention(block) (AnyObject, NSArray, NSURL, AnyObject, Done?) -> Void)
        swap(w, "openApplicationAtURL:configuration:completionHandler:", { _, u, _, done in say("opens the app \(u.lastPathComponent ?? "")"); done?(.current, nil) } as @convention(block) (AnyObject, NSURL, AnyObject, Done?) -> Void)
        swap(w, "activateFileViewerSelectingURLs:", { _, u in say("shows in Finder: \(u.compactMap { ($0 as? URL)?.lastPathComponent }.joined(separator: ", "))") } as @convention(block) (AnyObject, NSArray) -> Void)
        swap(w, "selectFile:inFileViewerRootedAtPath:", { _, f, _ in say("shows in Finder: \(f ?? "")"); return true } as @convention(block) (AnyObject, NSString?, NSString) -> Bool)
        swap(NSRunningApplication.self, "activateWithOptions:", { a, _ in say("brings \((a as? NSRunningApplication)?.localizedName ?? "an app") to the front"); return true } as @convention(block) (AnyObject, UInt) -> Bool)
        swap(SMAppService.self, "openSystemSettingsLoginItems", isStatic: true, { _ in say("opens System Settings, Login Items") } as @convention(block) (AnyObject) -> Void)
        swap(SMAppService.self, "registerAndReturnError:", { _, _ in say("asks macOS to open the app at login"); return true } as @convention(block) (AnyObject, UnsafeMutablePointer<NSError?>?) -> Bool)
        swap(SMAppService.self, "unregisterAndReturnError:", { _, _ in say("asks macOS not to open the app at login"); return true } as @convention(block) (AnyObject, UnsafeMutablePointer<NSError?>?) -> Bool)
        swap(SMAppService.self, "unregisterWithCompletionHandler:", { _, done in say("asks macOS not to open the app at login"); done(nil) } as @convention(block) (AnyObject, @convention(block) (NSError?) -> Void) -> Void)
    }
    private static func clipboard() {
        // Only the clipboard people share. Text fields and drags have pasteboards of their own.
        let c = NSPasteboard.self, general = ObjectIdentifier(NSPasteboard.general)
        typealias Clear = @convention(c) (AnyObject, Selector) -> Int; typealias Put = @convention(c) (AnyObject, Selector, NSString, NSString) -> Bool; typealias Many = @convention(c) (AnyObject, Selector, NSArray) -> Bool
        let s1 = Selector(("clearContents")), s2 = Selector(("setString:forType:")), s3 = Selector(("writeObjects:"))
        let clear = unsafeBitCast(class_getMethodImplementation(c, s1), to: Clear.self), put = unsafeBitCast(class_getMethodImplementation(c, s2), to: Put.self), many = unsafeBitCast(class_getMethodImplementation(c, s3), to: Many.self)
        swap(c, "clearContents", { p in ObjectIdentifier(p) == general ? 1 : clear(p, s1) } as @convention(block) (AnyObject) -> Int)
        swap(c, "setString:forType:", { p, t, k in if ObjectIdentifier(p) == general { say("copies: \(Text.safe(t as String, max: 80))"); return true }; return put(p, s2, t, k) } as @convention(block) (AnyObject, NSString, NSString) -> Bool)
        swap(c, "writeObjects:", { p, o in if ObjectIdentifier(p) == general { say("copies \(o.count) things"); return true }; return many(p, s3, o) } as @convention(block) (AnyObject, NSArray) -> Bool)
    }
    private static func app() {
        for (s, what) in [("terminate:", "quits the app"), ("hide:", "hides the app"), ("hideOtherApplications:", "hides the other apps"), ("unhideAllApplications:", "shows all apps")] {
            swap(NSApplication.self, s, { _, _ in say(what) } as @convention(block) (AnyObject, AnyObject?) -> Void)
        }
    }
    private static func panels() {
        // Asking for a file ends as if Cancel was pressed.
        for c in [NSOpenPanel.self, NSSavePanel.self] as [NSSavePanel.Type] {
            swap(c, "runModal", { p in say("asks for a place: \((p as? NSSavePanel)?.message ?? "")"); return 0 } as @convention(block) (AnyObject) -> Int)
            swap(c, "beginSheetModalForWindow:completionHandler:", { p, _, done in say("asks for a place: \((p as? NSSavePanel)?.message ?? "")"); done(0) } as @convention(block) (AnyObject, NSWindow, @convention(block) (Int) -> Void) -> Void)
            swap(c, "beginWithCompletionHandler:", { p, done in say("asks for a place: \((p as? NSSavePanel)?.message ?? "")"); done(0) } as @convention(block) (AnyObject, @convention(block) (Int) -> Void) -> Void)
        }
    }
    private static func programs() {
        // `Process` is a class cluster: the one that is really made is asked.
        let c: AnyClass? = object_getClass(Process())
        swap(c, "launchAndReturnError:", { p, e in
            let p = p as? Process; say("starts \(p?.executableURL?.lastPathComponent ?? "a program") \((p?.arguments ?? []).map { ($0 as NSString).lastPathComponent }.joined(separator: " ").prefix(120))")
            e?.pointee = NSError(domain: NSCocoaErrorDomain, code: NSExecutableNotLoadableError); return false
        } as @convention(block) (AnyObject, AutoreleasingUnsafeMutablePointer<NSError?>?) -> Bool)
    }
}
