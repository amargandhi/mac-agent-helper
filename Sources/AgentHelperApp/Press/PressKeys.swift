import AppKit

/// Which window has the keys, kept inside this program. macOS gives them to one program at a time, and several of these runs stand beside each other and beside a person's own work.
/// So macOS is never asked: our windows believe they have them, and keys that are pressed here go to the one in front.
@MainActor enum PressKeys {
    private static var stack: [NSWindow] = []
    /// The window with the keys. When it has gone, the one before it.
    static var window: NSWindow? {
        if let w = stack.last, w.isVisible { return w }
        let before = stack.count; while let w = stack.last, !w.isVisible { stack.removeLast() }
        if stack.count != before, let w = stack.last { w.becomeKey() }; return stack.last
    }
    static func forget() { let old = stack; stack = []; withExtendedLifetime(old) {} }
    static func take(_ w: NSWindow) {
        guard w.canBecomeKey, stack.last !== w else { return }; let old = stack.last; stack.removeAll { $0 === w }; stack.append(w)
        if let old, old.isVisible, !"\(type(of: w))".contains("Popover") { old.resignKey() }; w.becomeKey(); if w.canBecomeMain { w.becomeMain() }
    }
    static func start() {
        func swap(_ c: AnyClass, _ s: String, _ b: Any) { if let m = class_getInstanceMethod(c, Selector(s)) { method_setImplementation(m, imp_implementationWithBlock(b)) } }
        swap(NSWindow.self, "makeKeyWindow", { w in MainActor.assumeIsolated { take(w) } } as @convention(block) (NSWindow) -> Void)
        swap(NSWindow.self, "makeKeyAndOrderFront:", { w, _ in MainActor.assumeIsolated { w.orderFrontRegardless(); take(w) } } as @convention(block) (NSWindow, AnyObject?) -> Void)
        swap(NSWindow.self, "isKeyWindow", { w in MainActor.assumeIsolated { stack.last === w } } as @convention(block) (NSWindow) -> Bool)
        swap(NSWindow.self, "isMainWindow", { w in MainActor.assumeIsolated { stack.last { $0.canBecomeMain } === w } } as @convention(block) (NSWindow) -> Bool)
        swap(NSApplication.self, "keyWindow", { _ in MainActor.assumeIsolated { stack.last } } as @convention(block) (AnyObject) -> NSWindow?)
        swap(NSApplication.self, "mainWindow", { _ in MainActor.assumeIsolated { stack.last { $0.canBecomeMain } } } as @convention(block) (AnyObject) -> NSWindow?)
        swap(NSApplication.self, "isActive", { _ in true } as @convention(block) (AnyObject) -> Bool)
        // As with "Keyboard navigation" switched on in System Settings: Tab goes to every control and not only to fields.
        swap(NSApplication.self, "isFullKeyboardAccessEnabled", { _ in true } as @convention(block) (AnyObject) -> Bool)
        swap(NSWorkspace.self, "isAccessibilityFullKeyboardAccessEnabled", { _ in true } as @convention(block) (AnyObject) -> Bool)
    }
}
final class PressApp: NSApplication {
    override func sendEvent(_ e: NSEvent) {
        switch e.type {
        case .appKitDefined where e.subtype == .applicationDeactivated: return
        case .keyDown, .keyUp:
            guard let w = PressKeys.window else { return }
            if e.type == .keyDown, !e.modifierFlags.intersection([.command, .control]).isEmpty, !(w is KeyPanel) { if w.performKeyEquivalent(with: e) || mainMenu?.performKeyEquivalent(with: e) == true { return } }
            // AppKit runs local Escape monitors before the focused table can consume the key.
            if e.keyCode == 53 { super.sendEvent(e) } else { w.sendEvent(e) }
        case .leftMouseDown: if let w = e.window { PressKeys.take(w) }; super.sendEvent(e)      // as macOS does with a click
        default: super.sendEvent(e)
        }
    }
}
