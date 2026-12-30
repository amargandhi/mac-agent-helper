import Foundation

/// What a person reads about keeping, backing up, moving and clearing saved history. Every line is Neon's, letter for letter.
public enum KeptWords {
    public static func fill(_ s: String, _ v: [String: String]) -> String {
        var s = s; if let r = s.range(of: #"\{(chats|count|files)\}"#, options: .regularExpression), v[String(s[r].dropFirst().dropLast())] == "1", let one = ones[s] { s = one }; return v.reduce(s) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) }
    }
    public static let clearAway = "{place} is not connected. Nothing was changed. Connect it and try again."
    public static let clearBusy = "Chats are being saved, moved or cleared now. Nothing changed. Try again in a moment."
    public static let clearChanged = "Something changed since this was shown. Nothing was cleared. Look again first."
    public static let clearNothing = "No saved chats match. Nothing was changed."
    public static let clearedUnknown = "Nothing in Recently deleted has that name."
    public static let clearing = "Clearing"
    public static let deleting = "Deleting for good"
    public static let keepTitle = "Keep old chats"
    public static let keepWhat = "Claude Code deletes old chats. Each Mac can keep its own. This is not a back-up."
    public static let moveDamaged = "{count} saved files no longer match what was saved. They were not moved and stay at the old place."
    public static let moveNames = "{count} file names cannot be used in the new place. Nothing changed, and the old place is still used."
    public static let moveSame = "The new place is the same folder as the old one, so nothing was moved."
    public static let placeInside = "This folder is inside your saved chats. Choose one outside them."
    public static let placeIsThisMac = "This folder is already used for chats kept on this Mac. Choose another folder for the back-up."
    public static let placeUnknown = "That place is not on the list. Nothing was changed."
    public static let puttingBack = "Putting back"
    public static let clearNeedsMark = "See what would be cleared first. Nothing was changed."
    public static let clearedBack = "{chats} chats were put back on {place}."
    public static let clearedGoing = "This is still running and will carry on by itself. Check Recently deleted again later."
    public static let clearedGone = "{chats} chats were deleted for good from {place}, freeing {size}."
    public static let clearedHeld = "{chats} chats are in Recently deleted on {place} until {date}."
    public static let clearedLater = "This has started and finishes by itself when {place} is connected."
    public static let clearedLine = "{chats} chats from {place}, {size}, deleted for good on {date}."
    public static let clearedNone = "Recently deleted is empty."
    public static let clearedStayed = "{count} files were changed by something else, so they were left alone."
    public static let helpClear = "Shows what would be cleared. Choose by days, tool, project, kind, or down to a size."
    public static let helpCleared = "Lists Recently deleted. Only the owner can put items back or delete now."
    public static let helpMove = "Shows how much would move, how long it would take, and what is in the way. Without --plan, it starts."
    public static let helpRecords = "Clears the app's own notes on this Mac, one group at a time. Saved chats stay."
    public static let moveNeedsOn = "Saving is off, so nothing can be moved. Turn it on first."
    public static let moveStarted = "Moving to {to} has started. It carries on by itself, and saving uses the old place until it is done."
    public static let planClear = "{chats} chats and {files} files saved from {from} to {to} would be cleared from {place}, freeing {size}."
    public static let planClearHeld = "They first go to Recently deleted on {place} for 30 days, and the space is free after that."
    public static let planClearLast = "{count} matching chats ({size}) are the last copy because the tool deleted its own. They stay unless you include them."
    public static let planClearLastName = "{title}, {tool}, {size}"
    public static let planClearLastToo = "This includes {count} chats ({size}) that are the last copy because the tool deleted its own."
    public static let planClearNext = "Only a person can do this, with the command that follows."
    public static let planClearNow = "They are deleted for good, and this cannot be undone."
    public static let planClearSearch = "Search on this Mac still finds words from these chats."
    public static let planClearUnknown = "{count} files in this folder were not saved by this app or are not on its list. They stay."
    public static let planClearWaiting = "{count} chats are still waiting to be saved there and are not included."
    public static let planMove = "{files} files ({size}) would move from {from} to {to} in about {time}."
    public static let planMoveAlready = "{count} files are already there and only need checking."
    public static let planMoveAway = "{to} is not connected."
    public static let planMoveCloud = "This folder is in iCloud Drive or another cloud folder, so chats would be uploaded. Another folder is better."
    public static let planMoveFull = "{to} has {free} free, which is not enough. At least {keep} must stay free."
    public static let planMoveLimit = "This is more than the space limit you chose."
    public static let planMoveNone = "Everything is at {to} already, so nothing needs to be copied."
    public static let planMoveOthers = "These Macs also save there: {macs}. Each Mac moves only its own chats."
    public static let planMoveShared = "Both places are on the same disk, so the copied chats take almost no extra space."
    public static let planMoveStays = "The old copy stays until you delete it."
    public static let planRecords = "{rows} notes in \"{group}\" from {from} to {to} would be cleared. The chats themselves stay."
    public static let recordsBack = "\"{group}\" was put back."
    public static let recordsChats = "Notes on past chats and search words"
    public static let recordsGone = "\"{group}\" was deleted for good."
    public static let recordsHeld = "\"{group}\" was cleared and can be put back until {date}."
    public static let recordsLimits = "Past usage limits and resets"
    public static let recordsTokens = "Token use by run and day"
    public static let backupOn = "{n} chats backed up ({size}). Last copied {time}."
    public static let backupAway = "{place} is not connected. Chats wait on this Mac and are copied when it is back."
    public static let recordsCopy = "The copy of the notes could not be made or read. Nothing was cleared."
    public static let recordsMissing = "This is not in Recently deleted any more."
    public static let recordsChanged = "The notes changed since this was shown. Nothing was cleared. Look again first."
    public static let recordsSpace = "There is not enough free space on this Mac to keep these notes for 30 days. Nothing was cleared."
    public static let planClearWords = "When they are deleted for good, search on this Mac will not find their words. Chats a tool still has stay in search."
    public static let clearedElsewhere = "Copies on other Macs, in Time Machine or in macOS snapshots stay."
    public static let helpWords = "This also removes their words from search on this Mac."
    /// Every line that a screen can show, by its name in the languages of the app, with the values it holds. `one`: its form for exactly one.
    public static let all: [(key: String, text: String, one: String?, values: [String])] = [
        ("clearAway", clearAway, nil, ["place"]),
        ("clearBusy", clearBusy, nil, []),
        ("clearChanged", clearChanged, nil, []),
        ("clearNothing", clearNothing, nil, []),
        ("clearedUnknown", clearedUnknown, nil, []),
        ("clearing", clearing, nil, []),
        ("deleting", deleting, nil, []),
        ("moveDamaged", moveDamaged, ones[moveDamaged], ["count"]),
        ("moveNames", moveNames, ones[moveNames], ["count"]),
        ("moveSame", moveSame, nil, []),
        ("placeInside", placeInside, nil, []),
        ("placeIsThisMac", placeIsThisMac, nil, []),
        ("placeUnknown", placeUnknown, nil, []),
        ("puttingBack", puttingBack, nil, []),
        ("clearNeedsMark", clearNeedsMark, nil, []),
        ("clearedBack", clearedBack, ones[clearedBack], ["chats", "place"]),
        ("clearedGoing", clearedGoing, nil, []),
        ("clearedGone", clearedGone, ones[clearedGone], ["chats", "place", "size"]),
        ("clearedHeld", clearedHeld, ones[clearedHeld], ["chats", "place", "date"]),
        ("clearedLater", clearedLater, nil, ["place"]),
        ("clearedLine", clearedLine, ones[clearedLine], ["chats", "place", "size", "date"]),
        ("clearedNone", clearedNone, nil, []),
        ("clearedStayed", clearedStayed, ones[clearedStayed], ["count"]),
        ("moveNeedsOn", moveNeedsOn, nil, []),
        ("moveStarted", moveStarted, nil, ["to"]),
        ("planClear", planClear, ones[planClear], ["chats", "files", "from", "to", "place", "size"]),
        ("planClearHeld", planClearHeld, nil, ["place"]),
        ("planClearLast", planClearLast, ones[planClearLast], ["count", "size"]),
        ("planClearLastName", planClearLastName, nil, ["title", "tool", "size"]),
        ("planClearLastToo", planClearLastToo, ones[planClearLastToo], ["count", "size"]),
        ("planClearNext", planClearNext, nil, []),
        ("planClearNow", planClearNow, nil, []),
        ("planClearSearch", planClearSearch, nil, []),
        ("planClearUnknown", planClearUnknown, ones[planClearUnknown], ["count"]),
        ("planClearWaiting", planClearWaiting, ones[planClearWaiting], ["count"]),
        ("planMove", planMove, ones[planMove], ["files", "size", "from", "to", "time"]),
        ("planMoveAlready", planMoveAlready, ones[planMoveAlready], ["count"]),
        ("planMoveAway", planMoveAway, nil, ["to"]),
        ("planMoveCloud", planMoveCloud, nil, []),
        ("planMoveFull", planMoveFull, nil, ["to", "free", "keep"]),
        ("planMoveLimit", planMoveLimit, nil, []),
        ("planMoveNone", planMoveNone, nil, ["to"]),
        ("planMoveOthers", planMoveOthers, nil, ["macs"]),
        ("planMoveShared", planMoveShared, nil, []),
        ("planMoveStays", planMoveStays, nil, []),
        ("planRecords", planRecords, nil, ["rows", "group", "from", "to"]),
        ("recordsBack", recordsBack, nil, ["group"]),
        ("recordsChats", recordsChats, nil, []),
        ("recordsGone", recordsGone, nil, ["group"]),
        ("recordsHeld", recordsHeld, nil, ["group", "date"]),
        ("recordsLimits", recordsLimits, nil, []),
        ("recordsTokens", recordsTokens, nil, []),
        ("backupOn", backupOn, nil, ["n", "size", "time"]),
        ("backupAway", backupAway, nil, ["place"]),
        ("recordsCopy", recordsCopy, nil, []),
        ("recordsMissing", recordsMissing, nil, []),
        ("recordsChanged", recordsChanged, nil, []),
        ("recordsSpace", recordsSpace, nil, []),
        ("planClearWords", planClearWords, nil, []),
        ("clearedElsewhere", clearedElsewhere, nil, []),
    ]
    /// The same lines for exactly one.
    static let ones: [String: String] = [
        clearedBack: "1 chat was put back on {place}.",
        clearedGone: "1 chat was deleted for good from {place}, freeing {size}.",
        clearedHeld: "1 chat is in Recently deleted on {place} until {date}.",
        clearedLine: "1 chat from {place}, {size}, deleted for good on {date}.",
        clearedStayed: "1 file was changed by something else, so it was left alone.",
        planClear: "1 chat and {files} files saved from {from} to {to} would be cleared from {place}, freeing {size}.",
        planClearLast: "1 matching chat ({size}) is the last copy because the tool deleted its own. It stays unless you include it.",
        planClearLastToo: "This includes 1 chat ({size}) that is the last copy because the tool deleted its own.",
        planClearUnknown: "1 file in this folder was not saved by this app or is not on its list. It stays.",
        planClearWaiting: "1 chat is still waiting to be saved there and is not included.",
        moveDamaged: "1 saved file no longer matches what was saved. It was not moved and stays at the old place.",
        moveNames: "1 file name cannot be used in the new place. Nothing changed, and the old place is still used.",
        planMove: "1 file ({size}) would move from {from} to {to} in about {time}.",
        planMoveAlready: "1 file is already there and only needs checking.",
    ]
}
