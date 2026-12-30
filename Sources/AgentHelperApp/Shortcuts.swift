import AppKit
import AppUI
import Carbon.HIToolbox
import HelperCore

/// The owner's Keep awake shortcuts, for as long as the app runs. macOS hands over only these keys, so no permission is needed and nothing else typed is seen.
@MainActor final class Shortcuts {
    private let model: AppModel, press: (String) -> Void, taken: () -> Void
    private var set: [String: String] = [:], held: [EventHotKeyRef] = [], names: [UInt32: String] = [:], handler: EventHandlerRef?
    init(model: AppModel, press: @escaping (String) -> Void, taken: @escaping () -> Void) { self.model = model; self.press = press; self.taken = taken }

    /// After each reading. Does nothing until the owner changes one.
    func update() {
        guard model.connection == .live, let want = model.me?.awake?.report?.settings.shortcuts, want != set else { return }
        set = want; held.forEach { UnregisterEventHotKey($0) }; held = []; names = [:]
        guard !want.isEmpty else { return }; listen()
        for (n, name) in AwakeSettings.shortcutNames.enumerated() {
            guard let text = want[name], let s = try? AwakeShortcut(text) else { continue }
            var ref: EventHotKeyRef?; let id = UInt32(n + 1)
            guard let key = Self.code(s.key), RegisterEventHotKey(key, Self.modifiers(s.modifiers), EventHotKeyID(signature: 0x4148_4B59, id: id), GetEventDispatcherTarget(), 0, &ref) == noErr, let ref else { taken(); continue }
            held.append(ref); names[id] = name
        }
    }
    private func listen() {
        guard handler == nil else { return }
        var what = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, me in
            var id = EventHotKeyID(); guard let me, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr else { return OSStatus(eventNotHandledErr) }
            let all = Unmanaged<Shortcuts>.fromOpaque(me).takeUnretainedValue(), n = id.id
            return MainActor.assumeIsolated { guard let name = all.names[n] else { return OSStatus(eventNotHandledErr) }; all.press(name); return noErr }
        }, 1, &what, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
    static func modifiers(_ all: [String]) -> UInt32 { all.reduce(0) { $0 | UInt32(["ctrl": controlKey, "opt": optionKey, "shift": shiftKey, "cmd": cmdKey][$1] ?? 0) } }
    private static let named = ["space": kVK_Space, "return": kVK_Return, "tab": kVK_Tab, "escape": kVK_Escape, "delete": kVK_Delete, "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12, "f13": kVK_F13, "f14": kVK_F14, "f15": kVK_F15, "f16": kVK_F16, "f17": kVK_F17, "f18": kVK_F18, "f19": kVK_F19, "f20": kVK_F20]
    /// The key that types this character on the keyboard in use, so "k" is K on every layout.
    static func code(_ key: String) -> UInt32? {
        if let c = named[key] { return UInt32(c) }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(), let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { b in
            guard let layout = b.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            return (UInt16(0)..<127).first { c in
                var dead: UInt32 = 0, n = 0, out = [UniChar](repeating: 0, count: 4)
                return UCKeyTranslate(layout, c, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &n, &out) == noErr && String(utf16CodeUnits: out, count: n).lowercased() == key
            }.map(UInt32.init)
        }
    }
}
