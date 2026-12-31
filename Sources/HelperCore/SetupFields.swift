import Foundation

public struct SetupSpec: Sendable, Identifiable {
    public var id: String, title: String, what: String, kind: SetupKind
    public var fallback: JSONValue?                 // the value when nothing was chosen
    public var level: AgentAccess                   // the lowest level at which an agent may change it
    public var words = false                        // an agent also has to pass on what the owner said
    public var personOnly: [JSONValue] = []         // values only a person can choose
    public var agentOnlyClears = false              // only a person can choose a value. An agent can clear it
    public var askOnly = false                      // an agent can read it and suggest a change. Only a person makes it
    public var choices: [SetupChoice]? = nil        // fixed ones. Drives, Macs and folders are found on the Mac
    public var open = false                         // other values are allowed too, or the choices are found on the Mac
    public var range: ClosedRange<Double>? = nil, unit: String? = nil, whole = true
    public var canBeNone = false
    public var main = false                         // on the short list a person or an agent goes through
    public var inUse = true, note: String? = nil
    public var config: FieldBinding? = nil
    public var other: OtherStorage? = nil
    public var group: String { String(id.prefix { $0 != "." }) }
}

/// Every choice in the app, once. The screens and `MacAgentHelper setup` both draw this list.
///
/// To add a plain setting, add one property to `Config` and one row here with `config:`. That reads, writes and puts it back.
/// One that needs a service says so with `other:` and has its handlers in SetupPicture, SetupApply and SetupPending.
public enum SetupFields {
    public static let groups: [(id: String, title: String)] = [("history", "Agent history"), ("macs", "Macs"), ("accounts", "Accounts"), ("drives", "Drives"), ("menubar", "Menu bar"), ("prices", "Prices"), ("refresh", "Refresh times"), ("updates", "Updates"), ("notify", "Notifications"), ("access", "Agents"), ("setup", "Set-up"), ("awake", "Keep awake"), ("vpn", "VPN")]
    public static let extras: Set = ["awake", "vpn"]      // not part of what a person or an agent goes through
    public static let later = "Not in use yet. Your choice is kept."
    private static func c(_ v: String, _ t: String, _ n: String? = nil) -> SetupChoice { .init(.string(v), t, note: n) }
    private static func kinds(_ p: Provider) -> [SetupChoice] { kinds.filter { k in HistoryKind.kept(by: p).contains { .string($0.rawValue) == k.value } } }
    private static let kinds = [c("chats", "Chats"), c("subagents", "Sub-agent chats"), c("archived", "Archived chats"), c("t3", "T3 Code chats", "from T3 Code's own database"), c("file-history", "File history"), c("pictures", "Pictures"), c("plans", "Plans"), c("memories", "Memories"), c("settings", "Settings", "never logins or keys"), c("skills", "Skills")]
    private static let providers = Provider.allCases.map { c($0.rawValue, $0.title) }

    /// In the order of the groups: what the app is for comes first.
    public static let all: [SetupSpec] = groups.flatMap { g in g.id == "refresh" ? RefreshKind.allCases.map(\.boundSpec) : written.filter { $0.group == g.id } }
    private static let written: [SetupSpec] = [
        .init(id: "macs.name", title: "This Mac's name", what: "The name shown for this Mac.", kind: .text, level: .manage, config: .text(\.macTitle)),
        .init(id: "macs.others", title: "Your other Macs", what: "Macs whose history, accounts and load this one can read, over SSH.", kind: .macs, fallback: .array([]), level: .manage, words: true, open: true, main: true, other: .peers),
        .init(id: "macs.share_chats", title: "Share chats between Macs", what: "Copies chats between this Mac and the Macs you choose. On both Macs, sharing must be on and the other Mac chosen.", kind: .switch, fallback: false, level: .manage, config: .yesNo(\.syncEnabled)),
        .init(id: "macs.share_every_min", title: "Share chats every", what: "Time between rounds. Chats also go out soon after an agent stops.", kind: .number, fallback: 5, level: .manage, range: 1...1440, unit: "minutes", config: .whole(\.syncMinutes)),
        .init(id: "macs.icloud", title: "Link Macs through iCloud", what: "Your Macs find each other through a small card each leaves in iCloud Drive. Off takes this Mac's card away. The list of Macs stays.", kind: .switch, fallback: true, level: .manage, words: true, config: .yesNo(\.linkOn)),        // LinkKit is told first in SetupApply
        .init(id: "macs.extra_names", title: "More names for this Mac", what: "Other names your Macs can reach this one by, such as a VPN name. Tried after the home network's.", kind: .choices, fallback: .array([]), level: .manage, open: true, config: .linkNames),

        .init(id: "drives.watch", title: "Drives to watch", what: "SSDs and network drives whose space and connection are shown. The internal disk and drives in use here are always watched.", kind: .choices, fallback: "all", level: .manage, choices: [c("all", "All drives"), c("none", "None")], open: true, main: true, other: .keptElsewhere),
        .init(id: "drives.names", title: "Drive names", what: "Your name for a drive.", kind: .map, fallback: .object([:]), level: .today, open: true, other: .driveNames),
        .init(id: "drives.keep_free_gb", title: "Space to keep free", what: "Jobs and copies leave at least this much on each drive.", kind: .number, fallback: 5, level: .manage, range: 0...100_000, unit: "GB", whole: false, config: .number(\.defaultKeepFreeGB)),

        .init(id: "accounts.names", title: "Account names", what: "Your name for an account. Without one, its email is shown.", kind: .map, fallback: .object([:]), level: .manage, open: true, main: true, other: .accountNames),
        .init(id: "accounts.folders", title: "More Claude accounts", what: "Extra Claude settings folders on this Mac, each signed in to its own account.", kind: .choices, fallback: .array([]), level: .manage, open: true, other: .folders),
        .init(id: "accounts.check_every_min", title: "Check limits every", what: "Usual minutes between limit checks. Use auto for 15. Providers can ask us to wait longer.", kind: .number, fallback: 15, level: .manage, range: 5...1440, unit: "minutes", config: .whole(\.usageMinutes)),
        .init(id: "accounts.terminal", title: "Open accounts in", what: "The terminal an account opens in from the menu. Automatic picks the app set for shell scripts (if not Terminal), the terminal running longest, or the one used most.", kind: .choice, fallback: "auto", level: .today, choices: [c("auto", "Automatic")], config: .optionalText(\.terminal, fallback: "auto", clearFallback: true)),   // and the ones found on the Mac
        .init(id: "accounts.shown", title: "Show providers", what: "Turn one off to hide it from the app and answers to agents. We still check limits and keep chats.", kind: .choices, fallback: .array(Provider.allCases.map { .string($0.rawValue) }), level: .manage, choices: providers, config: .shownProviders(\.hiddenProviders)),
        .init(id: "accounts.status", title: "Read status pages", what: "When you open an account's menu or Providers, at most every ten minutes. Nothing about you is sent.", kind: .switch, fallback: true, level: .manage, config: .optionalYesNo(\.statusPages, fallback: true)),

        .init(id: "history.keep", title: KeptWords.keepTitle, what: KeptWords.keepWhat, kind: .switch, fallback: false, level: .manage, other: .keptElsewhere),
        .init(id: "history.on", title: "Save chats", what: "Save copies of chats and what goes with them. Turning it off keeps every copy.", kind: .switch, fallback: false, level: .manage, other: .keptElsewhere),
        .init(id: "history.place", title: "Where chats are saved", what: "A folder on this Mac, an SSD or a network drive, for saved chats only. Your agents keep working where they are.", kind: .choice, level: .manage, words: true, open: true, canBeNone: true, main: true, other: .historyPlace),
        .init(id: "history.level", title: LevelWords.levelTitle, what: LevelWords.levelWhat, kind: .choice, fallback: "core", level: .manage, personOnly: ["all"],
              choices: [c("all", "All", LevelWords.levelAll), c("core", "Core", LevelWords.levelCore), c("light", "Light", LevelWords.levelLight)], other: .keptElsewhere),
        .init(id: "history.every_h", title: "Save every", what: "Time between saves. 0 saves only when asked. Claude Code deletes chats after 30 days, unless you changed that.", kind: .number, fallback: 6, level: .manage, range: 0...168, unit: "hours", other: .keptElsewhere),
        .init(id: "history.data", title: "What to keep", what: "The kinds of data that are saved, for every provider that has them.", kind: .choices, fallback: .array(HistoryPlan.firstKinds.map { .string($0.rawValue) }), level: .manage, choices: kinds, main: true, other: .keptElsewhere),
        .init(id: "history.data_claude", title: "What to keep from Claude", what: "Same follows What to keep.", kind: .choices, fallback: "same", level: .manage, choices: [c("same", "Same as the rest"), c("none", "Nothing")] + kinds(.claude), other: .keptElsewhere),
        .init(id: "history.data_codex", title: "What to keep from Codex", what: "Same follows What to keep.", kind: .choices, fallback: "same", level: .manage, choices: [c("same", "Same as the rest"), c("none", "Nothing")] + kinds(.codex), other: .keptElsewhere),
        .init(id: "history.data_antigravity", title: "What to keep from Antigravity", what: "Same follows What to keep.", kind: .choices, fallback: "same", level: .manage, choices: [c("same", "Same as the rest"), c("none", "Nothing")] + kinds(.antigravity), other: .keptElsewhere),
        .init(id: "history.providers", title: "Whose history", what: "The providers whose history is kept.", kind: .choices, fallback: .array(Provider.allCases.map { .string($0.rawValue) }), level: .manage, choices: providers, other: .keptElsewhere),
        .init(id: "history.from", title: "Start at", what: "A local time such as 02:00 that the hours count from.", kind: .text, fallback: "00:00", level: .manage, other: .keptElsewhere),
        .init(id: "history.after_chat", title: "Also after a chat ends", what: "Save a chat when its tool says it has ended. Tools without that signal wait for the next save.", kind: .switch, fallback: false, level: .manage, other: .keptElsewhere),
        .init(id: "history.when", title: "Only when", what: "Wait until the Mac is on mains power, or quiet.", kind: .choices, fallback: .array([]), level: .manage, choices: [c("power", "On mains power"), c("quiet", "The Mac is quiet")], other: .keptElsewhere),
        .init(id: "history.wifi", title: "Only on one network", what: "The exact name of the Wi-Fi network to wait for. Clear it to allow any.", kind: .text, level: .manage, canBeNone: true, other: .keptElsewhere),
        .init(id: "history.away", title: "If the drive is away", what: "Save here until it returns, or wait for it. Claude Code may delete a chat while it waits.", kind: .choice, fallback: "stage", level: .manage, choices: [c("stage", "Save here until it returns"), c("wait", "Wait for drive")], other: .keptElsewhere),
        .init(id: "history.keep_days", title: "Keep for", what: "Older versions are removed this many days after checking. The newest version of each chat always stays. None keeps everything. Only a person can choose a number, because it deletes for good.", kind: .number, level: .manage, agentOnlyClears: true, range: 1...36500, unit: "days", canBeNone: true, other: .keptElsewhere),
        .init(id: "history.max_gb", title: "Space for history", what: "The most space saved chats may use. Saving stops there, and nothing is removed to make room. None sets no limit.", kind: .number, level: .manage, range: 1...1_000_000, unit: "GB", canBeNone: true, other: .keptElsewhere),
        .init(id: "history.starts", title: "Which chat started which", what: "Also across providers and Macs, from T3 Code.", kind: .switch, fallback: true, level: .manage, other: .keptElsewhere),
        .init(id: "history.waits", title: "Waits, stops and retries", what: "When a chat waited for you, stopped or was started again, from T3 Code. Never what was asked or answered.", kind: .switch, fallback: true, level: .manage, other: .keptElsewhere),
        .init(id: "history.cowork", title: "Cowork chats", what: "Chats of Cowork in the Claude app, saved with the other chats. Your files beside them are not saved.", kind: .switch, fallback: true, level: .manage, other: .keptElsewhere),
        .init(id: "history.rules", title: "AGENTS.md and CLAUDE.md", what: "Each version once, with the chats that used it. Recognised logins and keys are left out.", kind: .switch, fallback: true, level: .manage, other: .keptElsewhere),
        .init(id: "history.guides", title: "Older memories and skills", what: "Each version once. Files over 64 KB are left out.", kind: .switch, fallback: true, level: .manage, other: .keptElsewhere),
        .init(id: "history.outages", title: "Provider outages", what: "Incidents from the status pages of Claude and OpenAI, read a few times a day. Needs Read status pages. Nothing about you is sent.", kind: .switch, fallback: true, level: .manage, other: .keptElsewhere),
        .init(id: "history.resets", title: "Limit resets", what: "Every time a limit was reset, also before it was due.", kind: .switch, fallback: true, level: .manage, other: .keptElsewhere),
        .init(id: "history.git", title: "Git commits", what: "Authors, titles, line counts per file and branch status in projects your chats ran in, on this Mac only. No code or file contents are saved.", kind: .switch, fallback: true, level: .manage, other: .keptElsewhere),

        .init(id: "vpn.on", title: "VPN for selected sites", what: "Send the traffic you choose through your VPN. \(VPNReport.covers)", kind: .switch, fallback: false, level: .today, other: .proxy),
        .init(id: "vpn.kind", title: "Kind of VPN", what: "How this Mac reaches the VPN.", kind: .choice, fallback: "none", level: .today, choices: [c("none", "None"), c("wireguard", "WireGuard file", "Surfshark and most others"), c("socks5", "SOCKS5 server"), c("http", "HTTP proxy"), c("ssh", "Through another Mac")], other: .proxy),
        .init(id: "vpn.server", title: "VPN server", what: "host:port for SOCKS5 or HTTP, or the Mac to go through.", kind: .text, level: .today, canBeNone: true, other: .proxy),
        .init(id: "vpn.file", title: "VPN file", what: "The name of a file already added. Only a person can add one, because it holds a key.", kind: .text, level: .today, canBeNone: true, other: .proxy),
        .init(id: "vpn.by", title: "Route by", what: "Choose apps you start with the VPN, or whole providers. Choosing one clears the other.", kind: .choice, fallback: "apps", level: .today, choices: [c("chosen", "Each app and website"), c("apps", "Apps"), c("vendors", "Providers")], other: .proxy),
        .init(id: "vpn.through", title: "Apps through the VPN", what: "Apps that use the VPN. Everything else goes direct.", kind: .choices, fallback: .array([]), level: .tasks, choices: VPNApp.allCases.map { c($0.rawValue, $0.title) }, open: true, other: .proxy),
        .init(id: "vpn.sites", title: "Websites through the VPN", what: "Websites that use the VPN in browsers. Everything else goes direct.", kind: .choices, fallback: .array([]), level: .tasks, choices: VPNChoices.offered.map { c($0, $0) }, open: true, other: .proxy),
        .init(id: "vpn.browsers_off", title: "Browsers that go direct", what: "Browsers that never use the VPN, also for the websites you chose.", kind: .choices, fallback: .array([]), level: .tasks, open: true, other: .proxy),
        .init(id: "vpn.vendors", title: "Providers", what: "Whose sites go through the VPN, for apps started with it and for desktop apps.", kind: .choices, fallback: .array(["openai", "anthropic"]), level: .today, choices: VPNVendor.allCases.map { c($0.rawValue, $0.title) }, other: .proxy),
        .init(id: "vpn.apps", title: "Apps", what: "Apps whose traffic goes through the VPN when they are started with it.", kind: .choices, fallback: .array([]), level: .today, choices: VPNApp.routable.map { c($0.rawValue, $0.title, $0.leaves) }, other: .proxy),
        .init(id: "vpn.if_down", title: "If the VPN drops", what: "Stop that traffic, or let it go direct.", kind: .choice, fallback: "stop", level: .today, personOnly: ["stop", "direct"], choices: [c("stop", "Stop it"), c("direct", "Go direct", "only you can choose this")], other: .proxy),

        .init(id: "awake.mode", title: "Keep this Mac awake", what: "Automatic keeps this Mac awake while agents work and for a while afterwards.", kind: .choice, fallback: "auto", level: .manage, choices: [c("auto", "Automatic"), c("on", "Always"), c("off", "Off")], other: .awakeMode),
        .init(id: "awake.display", title: "Keep the screen on too", what: "Without this the screen can turn off while the Mac stays awake.", kind: .switch, fallback: false, level: .manage, config: .awakeDisplay),
        .init(id: "awake.battery_min", title: "Stop on low battery", what: "On battery, let the Mac sleep at this charge.", kind: .number, fallback: 20, level: .manage, range: 5...95, unit: "percent", canBeNone: true, config: .awakeLimit(\.battery)),
        .init(id: "awake.low_power", title: "Stop in Low Power Mode", what: "Let the Mac sleep while Low Power Mode is on.", kind: .switch, fallback: false, level: .manage, config: .awakeSwitch(\.lowPower)),
        .init(id: "awake.notify", title: "Tell me when it stops", what: "A notification when a limit or a fault interrupts Keep awake.", kind: .switch, fallback: false, level: .manage, config: .awakeSwitch(\.notify)),
        .init(id: "awake.click_min", title: "One click lasts", what: "How long the button keeps this Mac awake.", kind: .number, fallback: 60, level: .manage, range: 1...10080, unit: "minutes", config: .awakeMinutes(\.duration)),

        .init(id: "menubar.sections", title: "What the menu shows", what: "Sections of the menu, in order. Items that need you always show.", kind: .choices, fallback: Wire.value(Catalogue.builtIn.panel.sections), level: .today, choices: CataloguePanel.Section.allCases.map { c($0.rawValue, $0.rawValue.prefix(1).uppercased() + $0.rawValue.dropFirst()) }, main: true, other: .keptElsewhere),
        .init(id: "menubar.group", title: "Arrange the menu", what: "By Mac lists the accounts signed in on each. By account lists each once.", kind: .choice, fallback: "auto", level: .today, choices: [c("auto", "Automatic"), c("mac", "By Mac"), c("account", "By account")], other: .keptElsewhere),
        .init(id: "menubar.chart", title: "Show in graph", what: "Shows each account's limit side by side, or a running total of tokens or their API price.", kind: .choice, fallback: "tokens", level: .today, choices: [c("off", "Off"), c("week", "Week limit"), c("hours", "5-hour limit"), c("tokens", "Tokens"), c("cost", "API price estimate")], other: .keptElsewhere),
        .init(id: "menubar.chart_period", title: "Period", what: "Sets the time a running total covers; limits have their own period.", kind: .choice, fallback: "7d", level: .today, choices: [c("today", "Today"), c("7d", "7 days"), c("30d", "30 days")], other: .keptElsewhere),
        .init(id: "menubar.chart_by", title: "Split by", what: "Shows one line for the total with the prior period, or a line for each of the largest.", kind: .choice, fallback: "provider", level: .today, choices: [c("total", "Total"), c("provider", "Provider"), c("account", "Account"), c("project", "Project")], other: .keptElsewhere),
        .init(id: "menubar.chart_macs", title: "Macs", what: "Includes accounts and usage from this Mac, or from all Macs.", kind: .choice, fallback: "all", level: .today, choices: [c("all", "All Macs"), c("this", "This Mac")], other: .keptElsewhere),
        .init(id: "menubar.colours", title: "Chart colours", what: "Holds up to 64 #RRGGBB colours, each for a provider or account. An empty value uses the provider's own colour again.", kind: .map, fallback: .object([:]), level: .today, open: true, other: .keptElsewhere),
        .init(id: "menubar.size", title: "Menu size", what: "Compact fits more on a small screen.", kind: .choice, fallback: Wire.value(Catalogue.builtIn.panel.size), level: .today, choices: [c("comfortable", "Comfortable"), c("compact", "Compact")], other: .keptElsewhere),

        .init(id: "menubar.icon", title: "What the icon shows", what: "Alerts and a helper that has stopped always come first.", kind: .choice, fallback: "activity", level: .today, choices: [c("activity", "Mac activity"), c("number", "Agents working"), c("usage", "Highest usage"), c("alerts", "Alerts only")], other: .keptElsewhere),
        .init(id: "menubar.only_when_needed", title: "Only when it needs me", what: "Lists that show only rows that need you.", kind: .choices, fallback: .array([]), level: .today, choices: [c("usage", "Accounts"), c("agents", "Agents"), c("macs", "Macs")], other: .keptElsewhere),

        .init(id: "prices.auto", title: "Update prices automatically", what: "Read two public price lists, daily by default. Nothing about you is sent.", kind: .switch, fallback: true, level: .manage, main: true, other: .keptElsewhere),
        .init(id: "updates.check", title: UpdateFieldWords.check, what: UpdateFieldWords.checkMore, kind: .switch, fallback: true, level: .manage, config: .update(\.check, fallback: true)),
        .init(id: "updates.auto", title: UpdateFieldWords.auto, what: UpdateFieldWords.autoMore, kind: .switch, fallback: false, level: .manage, personOnly: [true], config: .update(\.auto, fallback: false)),
        .init(id: "updates.agents", title: UpdateFieldWords.agents, what: UpdateFieldWords.agentsMore, kind: .switch, fallback: false, level: .manage, personOnly: [true], config: .update(\.agents, fallback: false)),
        .init(id: "notify.on", title: "Notifications", what: "What is told is chosen below. Off keeps everything in the menu.", kind: .switch, fallback: false, level: .manage, askOnly: true, main: true, config: .yesNo(\.notify)),
        .init(id: "notify.target", title: "Mac that notifies you", what: "This Mac, or one of your others that reads this one.", kind: .choice, fallback: "local", level: .manage, askOnly: true, choices: [c("local", "This Mac")], open: true, config: .optionalText(\.notifyTarget, fallback: "local")),
        .init(id: "notify.sound", title: "Play a sound", what: "One sound for each notification.", kind: .switch, fallback: false, level: .manage, askOnly: true, config: .optionalYesNo(\.notifySound, fallback: false)),
        .init(id: "notify.need", title: "An agent needs you", what: "An agent asked for input.", kind: .switch, fallback: true, level: .manage, askOnly: true, config: .notice(.need)),
        .init(id: "notify.finished", title: "An agent finished a long job", what: "Or stopped with an error.", kind: .switch, fallback: true, level: .manage, askOnly: true, config: .notice(.finished)),
        .init(id: "notify.long_min", title: "A job is long from", what: "Shorter ones are not told of.", kind: .number, fallback: .number(Double(NoticeChoice.long)), level: .manage, askOnly: true, range: 5...1440, unit: "minutes", config: .optionalWhole(\.notifyLong, fallback: NoticeChoice.long)),
        .init(id: "notify.expiring", title: "A limit resets with a lot unused", what: "In its last day, for limits of a day or longer.", kind: .switch, fallback: true, level: .manage, askOnly: true, config: .notice(.expiring)),
        .init(id: "notify.limits", title: "A limit is used up or was reset", what: "The reset only after it was used up.", kind: .switch, fallback: false, level: .manage, askOnly: true, config: .notice(.limits)),
        .init(id: "notify.drive", title: "The drive for saved chats is missing or full", what: "Full means below the space to keep free.", kind: .switch, fallback: false, level: .manage, askOnly: true, config: .notice(.drive)),
        .init(id: "notify.mac", title: "A Mac went out of reach at work", what: "While an agent worked there.", kind: .switch, fallback: false, level: .manage, askOnly: true, config: .notice(.mac)),
        .init(id: "notify.provider", title: "A provider has an incident", what: "Only when its status page was just read.", kind: .switch, fallback: false, level: .manage, askOnly: true, config: .notice(.provider)),
        .init(id: "access.level", title: "What agents may do", what: "One choice for every agent on this Mac. It limits what Mac Agent Helper does for them. Their macOS permissions stay the same. An agent can lower it. Only you can raise it, in the app.", kind: .choice, fallback: .string(AgentAccess.today.rawValue), level: .read, choices: AgentAccess.allCases.map { c($0.rawValue, $0.title, $0.what) }, main: true, other: .keptElsewhere),
        .init(id: "setup.done", title: "Set-up finished", what: "The app stops offering set-up.", kind: .switch, fallback: false, level: .manage, config: .yesNo(\.setupDone)),
    ]
    public static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    /// Other words for a value, from the notes agents were given. Both are understood, and one is kept.
    private static func meaning(_ w: String, of id: String) -> String {
        (id == "access.level" ? ["look": "read", "setup": "manage"] : id.hasPrefix("history.data") ? ["children": "subagents", "archive": "archived", "files": "file-history"] : [:])[w.lowercased()] ?? w
    }
    /// "drives.names.d1" is one key of the map "drives.names".
    public static func resolve(_ name: String) -> (spec: SetupSpec, key: String?)? {
        if let s = byID[name] { return (s, nil) }
        return all.first { $0.kind == .map && name.hasPrefix($0.id + ".") && name.count > $0.id.count + 1 }.map { ($0, String(name.dropFirst($0.id.count + 1))) }
    }

    /// The value as it is kept, or why it cannot be. Words from a command line are accepted for every kind.
    /// `found` holds the choices for this Mac. A title does as well as a value when only one choice has it.
    public static func tidy(_ v: JSONValue, for s: SetupSpec, found: [SetupChoice]) throws -> JSONValue? {
        func no(_ why: String) -> Failure { Failure(.usage, "\(s.id): \(why) Nothing was changed.", fix: "MacAgentHelper setup \(s.id)") }
        // A network can be called anything, "none" too, so its name is kept to the letter.
        if s.id == "history.wifi", v != .null {
            guard let name = v.string, !name.trimmingCharacters(in: .whitespaces).isEmpty, name.utf8.count <= 32, name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { throw no("enter the exact Wi-Fi name. Use null for any network.") }
            return .string(name)
        }
        // Names other Macs try for this one, after the home network's. Any name a person gave, so none is found on the Mac.
        if s.id == "macs.extra_names" {
            let given: [JSONValue] = if case .array(let a) = v { a } else if let w = v.string?.trimmingCharacters(in: .whitespaces), !w.isEmpty, w.lowercased() != "none" { w.split(separator: ",").map { .string(String($0)) } } else if v == .null || v.string != nil { [] } else { throw no("expected a list of names.") }
            let names = try given.map { n -> String in
                guard let t = n.string?.trimmingCharacters(in: .whitespaces), (1...253).contains(t.utf8.count), t.first != "-", t.first != ".", t.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || ".-_:".unicodeScalars.contains($0)) }) else { throw no("each name is a host name or address, such as mini.tailnet.ts.net.") }
                return t.lowercased()
            }
            guard names.count <= 8 else { throw no("8 names at most.") }; guard Set(names).count == names.count else { throw no("a value is there twice.") }
            return .array(names.map(JSONValue.string))
        }
        let word = v.string.map { $0.trimmingCharacters(in: .whitespaces) }
        if v == .null || (s.canBeNone && ["none", ""].contains(word?.lowercased() ?? "-")) && !found.contains(where: { $0.value == "none" }) {
            guard s.canBeNone else { throw no("it needs a value.") }; return nil
        }
        func one(_ v: JSONValue) throws -> JSONValue {
            guard let given = v.string?.trimmingCharacters(in: .whitespaces), !given.isEmpty else { throw no("expected a word.") }
            let t = found.contains { $0.value.string == given } ? given : meaning(given, of: s.id)
            if let c = found.first(where: { $0.value.string == t }) { return c.value }
            let low = t.lowercased(), near = found.filter { $0.title.lowercased() == low || $0.value.string?.lowercased() == low }
            if near.count == 1 { return near[0].value }
            if near.count > 1 { throw Failure(.ambiguous, "\(s.id): more than one is called \"\(Text.safe(t, max: 40))\". Nothing was changed.", fix: "MacAgentHelper setup \(s.id)") }
            throw no("\"\(Text.safe(t, max: 60))\" is not one of the values." + (found.isEmpty ? " None was found." : " Use \(found.prefix(12).compactMap(\.value.string).map { Text.safe($0, max: 60) }.joined(separator: ", "))."))
        }
        // Something that is not a list must never read as an empty one: that would take everything off.
        func items() throws -> [JSONValue] {
            if case .array(let a) = v { return a }
            guard let word, !word.isEmpty else { throw no("expected a list.") }
            return word.split(separator: ",", omittingEmptySubsequences: false).map { .string(String($0)) }
        }
        switch s.kind {
        case .switch:
            if let b = v.bool ?? word.flatMap({ ["on": true, "true": true, "yes": true, "off": false, "false": false, "no": false][$0.lowercased()] }) { return .bool(b) }
            throw no("use on or off.")
        case .number:
            if s.id == "accounts.check_every_min", word?.lowercased() == "auto" { return s.fallback }
            guard let n = v.double ?? word.flatMap({ w in Double(w.lowercased().hasSuffix("gb") ? String(w.dropLast(2)) : w) }), n.isFinite, let r = s.range, r.contains(n), !s.whole || n == n.rounded() else { throw no("use a \(s.whole ? "whole " : "")number from \(Int(s.range?.lowerBound ?? 0)) to \(Int(s.range?.upperBound ?? 0))\(s.unit.map { " (\($0))" } ?? "").") }
            return .number(n)
        case .text:
            if s.id == "history.from" { guard let word, word.wholeMatch(of: #/([01][0-9]|2[0-3]):[0-5][0-9]/#) != nil else { throw no("use a local time such as 02:00.") }; return .string(word) }
            guard let word, !word.isEmpty else { throw no("expected some text.") }
            guard word == Text.safe(word, max: 80) else { throw no("use one line of up to 80 characters.") }
            guard !SecretText.found(in: word) else { throw Failure(.usage, "\(s.id): that looks as if it holds a login or key. Nothing was changed or saved.") }
            return .string(word)
        case .choice:
            if RefreshKind(rawValue: s.id) != nil, let n = v.double.flatMap({ Int(exactly: $0) }) { return try one(.string(String(n))) }
            return s.open && v.string?.hasPrefix("/") == true ? v : try one(v)       // a path is kept to the letter: a space at the end is another folder
        case .choices:
            let list = try items()
            if list.count == 1, let w = list[0].string?.lowercased(), ["all", "none", "same"].contains(w), found.contains(where: { $0.value == .string(w) }) { return .string(w) }
            if list.count == 1, ["none", "nothing"].contains(list[0].string?.lowercased()) { return .array([]) }
            let isID = { (v: JSONValue) in ["vpn.through", "vpn.sites", "vpn.browsers_off"].contains(s.id) && v.string?.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9-]+)+/#) != nil }      // an app's bundle id, or a website
            let out = try list.map { v in isID(v) ? (s.id == "vpn.sites" ? .string(v.string!.lowercased()) : v) : s.id == "accounts.folders" && v.string?.hasPrefix("/") == true ? v : try one(v) }; guard Set(out).count == out.count else { throw no("a value is there twice.") }
            guard Set(out).isDisjoint(with: ["all", "none", "same"]) else { throw no("use all, none or same on its own.") }
            return .array(out)
        case .map:
            guard case .object(let o) = v, !o.isEmpty else { throw no("expected names, such as \(s.id).ID=Name.") }
            if s.id == "menubar.colours" {
                let edit = JSONValue.object(o.mapValues { $0 == "" ? .null : $0 })
                _ = try CataloguePanel().changed(by: .object(["colours": edit]))
                return edit
            }
            var out: [String: JSONValue] = [:]
            for (k, n) in o {
                let key = try one(.string(k)).string!; guard out[key] == nil else { throw no("one of them is there twice.") }
                if n == .null || n.string?.trimmingCharacters(in: .whitespaces).isEmpty == true { out[key] = .null; continue }
                guard let t = n.string, t == Text.safe(t, max: 60) else { throw no("a name is one line of up to 60 characters.") }; out[key] = .string(t)
            }
            return .object(out)
        case .macs:
            let list = word?.lowercased() == "none" ? [] : try items()
            return .array(try list.map { m in
                if case .object(let o) = m {
                    guard case .array(let given)? = o["hosts"] else { throw no("a Mac needs title and hosts.") }; let hosts = given.compactMap(\.string); guard hosts.count == given.count else { throw no("hosts are plain SSH names.") }
                    guard o["id"].map({ $0.string?.isEmpty == false }) ?? true, o["shareChats"].map({ $0.bool != nil }) ?? true else { throw no("a Mac's id is a word, and shareChats is true or false.") }
                    guard Set(o.keys).isSubset(of: ["id", "title", "hosts", "shareChats"]), let title = o["title"]?.string, title == Text.safe(title, max: 40), !title.isEmpty, !hosts.isEmpty, hosts.count <= 6 else { throw no("a Mac needs title and hosts.") }
                    guard hosts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("-") && $0.count < 200 && !$0.contains { $0.isWhitespace || $0.isNewline } }) else { throw no("hosts are plain SSH names.") }
                    return m
                }
                return try one(m)
            })
        }
    }
}

extension FieldBinding {
    /// macs.extra_names: names other Macs try for this one. SetupFields checks the list before it gets here.
    static var linkNames: Self {
        Self(step: .plain,
             get: { .array($0.linkExtraNames.map(JSONValue.string)) },
             set: { config, value in if case .array(let a)? = value { config.linkExtraNames = a.compactMap(\.string) } else { config.linkExtraNames = [] } },
             undo: { $0.linkExtraNames = $1.linkExtraNames })
    }
}
