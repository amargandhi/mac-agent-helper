import Foundation

/// What a person reads about the levels and the readable folders. Every line is Neon's, letter for letter. The Chinese and Japanese ones are in the project’s own notes until the word tables take them.
public enum LevelWords {
    public static let levelTitle = "History level"
    public static let levelWhat = "Choose how much of each chat is saved. Switching to a smaller level later deletes nothing."
    public static let levelAll = "Every history file is saved as it is, with pictures. Passwords seen in chats are saved too; sign-in files are not."
    public static let levelCore = "Full chats and tool text are saved as ordinary files for analysis. This folder leaves out pictures and recognised logins or keys. Pictures are saved alongside it if What to save includes them."
    public static let levelLight = "What you and the agent said and did is saved in the app's form. Tool text and recognised logins or keys are left out."
    public static let levelHelp = "Set the history level to light, core or all. Only the owner can choose all."
    public static let originalsHelp = "List the folders another program can read, for each Mac and tool."
    public static let originalsNone = "There is no folder yet, because nothing has been saved at Core or All, or no save location is chosen."
    public static let originalsAway = "The drive with these folders is not connected right now."
    public static let originalsUnsupported = "The helper on this Mac is too old to list these folders. Please update the app."
    public static let whatInvalid = "The word after \"history\" is not recognised. Nothing was changed."
    public static let originalsCount = "{title}: {saved} of {found} files are saved."
    public static let originalsWaiting = "{title}: {saved} of {found} files are saved, with {waiting} still to save."
    public static let originalsUnknown = "{title} is on this Mac, but the app cannot tell which of its files are chats, so none are saved."
    public static let originalsTaken = "Another Mac already uses the folder with this Mac's name, so nothing was saved there."
    public static let originalsSlice = "A long first save is done in parts, and the rest will follow on its own."
    static func fill(_ s: String, _ v: [String: String]) -> String { v.reduce(s) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) } }
    /// One line for each tool. Nil: there is nothing to say about it.
    public static func line(_ t: OriginalsTool, _ waits: String?) -> String? {
        let v = ["title": Text.safe(t.title, max: 40), "saved": t.saved.formatted(), "found": t.found.formatted(), "waiting": t.waiting.formatted()]
        switch t.state { case "unsupported": return fill(originalsUnknown, v); case "found": return fill(t.waiting > 0 ? originalsWaiting : originalsCount, v); default: return nil }
    }
    /// Why the rest is not saved yet, where nothing else on the page says it.
    public static func why(_ w: String?) -> String? { switch w { case "taken": originalsTaken; case "slice": originalsSlice; case "heat": "Waiting for this Mac to cool down."; default: nil } }
}
