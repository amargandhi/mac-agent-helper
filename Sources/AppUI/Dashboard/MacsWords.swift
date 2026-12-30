/// The words of the Macs page that no other page has. The rest are in DashWords.
enum MacsWords {
    static let allMacs = say("Macs.allMacs"), connection = say("Macs.connection"), free = say("Macs.free"), readOnly = say("Macs.readOnly")
    static func signedIn(on mac: String) -> String { say("Macs.signedInOn", mac) }
    static func opensAccount(_ provider: String, _ mac: String) -> String { say("Macs.opensAccount", provider, mac) }
    static let noneSignedIn = say("Macs.noneSignedIn"), noneSignedInLong = say("Macs.noneSignedInLong")
    /// A drive that did not say how full it is has no figure, so the word stands alone.
    static func freeOf(_ s: String) -> String { s == DashWords.unknown ? say("Macs.freeOf") : say("Macs.freeOf.free", s) }
    static let findRoom = say("Macs.findRoom"), noReadings = say("Macs.noReadings")
    static func more(_ n: Int) -> String { say("Macs.more", n) }
    static func on(_ macs: String) -> String { say("Macs.on", macs) }
    static let network = say("Macs.network"), drives = say("Macs.drives")
    static let accounts = say("Macs.accounts")
    static let system = "macOS", chatFolders = say("Macs.chatFolders")
    static func folders(_ n: Int) -> String { say("Macs.folders", n) }
    static let showsSpace = say("Macs.showsSpace"), hidesSpace = say("Macs.hidesSpace")

    // MARK: GitHub
    static let github = say("Macs.github"), gitAgain = say("Macs.git.again"), gitNoTool = say("Macs.git.noTool"), gitNoLogin = say("Macs.git.noLogin"), gitNoAnswer = say("Macs.git.noAnswer"), gitWorks = say("Macs.git.works")
    static func gitWorked(_ at: String) -> String { say("Macs.git.worked", at) }
    static func gitOpen(_ n: Int) -> String { say("Macs.git.open", n) }
    static func gitCanPush(_ n: Int) -> String { say("Macs.git.canPush", n) }
    static func gitCommand(_ mac: String) -> String { say("Macs.git.command", mac) }
    static let gitYes = say("Macs.git.yes"), gitLikely = say("Macs.git.likely"), gitLikelyWhy = say("Macs.git.likelyWhy"), gitNo = say("Macs.git.no"), gitUnknown = say("Macs.git.unknown"), gitNothing = say("Macs.git.nothing")
    static func gitFiles(_ n: Int) -> String { say("Macs.git.files", n) }
    static func gitCommits(_ n: Int) -> String { say("Macs.git.commits", n) }
    static func gitElsewhere(_ n: Int) -> String { say("Macs.git.elsewhere", n) }
    static func gitCopies(_ n: Int) -> String { say("Macs.git.copies", n) }
    static func gitNoAddress(_ n: Int) -> String { say("Macs.git.noAddress", n) }
    static func gitNotChecked(_ n: Int) -> String { say("Macs.git.notChecked", n) }

    // MARK: Apps and versions
    static let tools = say("Macs.tools"), everything = say("Macs.everything"), differences = say("Macs.differences"), apps = say("Macs.apps"), commands = say("Macs.commands"), developer = say("Macs.developer"), tool = say("Macs.tool")
    static let notInstalled = say("Macs.notInstalled"), isOpen = say("Macs.isOpen")
    static func also(_ versions: String) -> String { say("Macs.also", versions) }
    static let toolsUnknown = say("Macs.toolsUnknown")
    static let same = say("Macs.same"), noDifferences = say("Macs.noDifferences")
    static func differs(_ n: Int) -> String { say("Macs.differs", n) }
    static func elsewhere(_ version: String, _ macs: String) -> String { say("Macs.elsewhere", version, macs) }
    static func notRead(_ macs: String) -> String { say("Macs.notRead", macs) }
}
