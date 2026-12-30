import AppKit

/// What each key does in the panel. Only plain keys and a few with Command alone are ours: the rest belong to VoiceOver, to Mac shortcuts and to whatever has the keys.
public enum PanelKeys {
    public enum Meaning: Equatable, Sendable { case close, settings, dashboard, quit, press(PanelKey), nothing }
    /// Nil is not ours. Space and Return always are, so they can only press what is ringed, never something else that holds the system's own focus. Held down, they press once.
    public static func meaning(of code: UInt16, _ letters: String?, _ flags: NSEvent.ModifierFlags, isRepeat: Bool) -> Meaning? {
        let held = flags.intersection([.command, .control, .option, .shift])
        if held == .command {
            let m: Meaning? = switch letters { case ",": .settings; case "d": .dashboard; case "r": .press(.refreshUsage); case "q": .quit; case "w": .close; default: nil }
            return m == nil ? nil : isRepeat ? .nothing : m
        }
        if code == 48 { return held.isEmpty ? .press(.next) : held == .shift ? .press(.previous) : nil }
        guard held.isEmpty else { return nil }
        return switch code {
        case 53: .close
        case 126: .press(.up)
        case 125: .press(.down)
        case 123: .press(.left)
        case 124: .press(.right)
        case 36, 76, 49: isRepeat ? .nothing : .press(.activate)
        default: nil
        }
    }
}
