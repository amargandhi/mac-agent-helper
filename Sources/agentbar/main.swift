import Foundation
import HelperCore

let argv = Array(CommandLine.arguments.dropFirst())
if argv.first == "peer-gate" { PeerGate.main(argv) }      // sshd runs it for another Mac: before anything else, and never the helper
if StartupHook.isAsked(argv) {
    StartupHook.run(StartupHook.tool(argv))
    exit(0)
}
let asked = Asked(argv)
let help = """
MacAgentHelper answers questions about your coding agents: what they did, what each account has left and how each Mac is doing.
  history before WORDS [--project NAME]    was this done before, on any Mac    find TEXT [--limit N]
  history    history set JSON    find [TEXT] --saved    restore ID --to FOLDER    copies of chats: what, where, when
  runs [--days 7]    runs --all-macs [--range 30d] [--project NAME] [--stop limit] [--no-titles]    week
  job-card MAC/RUN [--json] [--limit N]    rules [MARK] [--file PART]    AGENTS.md, CLAUDE.md, memories and skills    outages [--days 30]
  replay [MAC/RUN] [--metric tokens|spend|branches] [--output FILE.gif]    replay --account NAME    a moving picture of past work to show in your reply
  review [--range 30d] [--project NAME] [--on MAC]    review save|list|show|answer    review done|tokens|circles|again|model [--ask]    export runs|limits|macs|git|all [--to FOLDER]    export --schema
  show [\(Command.topics.joined(separator: "|"))] [ID]
       [--at 03:00|ISO] [--since 24h] [--on MAC]
  live [--mac NAME] [--seconds 1…60] [--json]    live --sensors    temperatures, fans, power and what is busy, once
  fit [--for ios-build] [--disk 8GB] [--lasts 3h] [--repo OWNER/REPO]    here until 16:00 [--on MAC]    snapshot [me|fleet]    series
  usage [--range today|7d|30d|month] [--by account|mac|model|app|project]    tokens and API estimate    limits --periods [--weeks 8]
  projects [--range 30d]    projects make|put|rename|join|archive|rule|undo …    tokens by project. Sort chats into projects
  name account|mac|drive|project|chat WHICH "NEW NAME"    a name of your own, on every Mac at once
  show capacity [--jobs N]    what a 5-hour window holds and how many typical jobs fit    show change --model NAME    limits --facts
  report done|failed|needs-owner TEXT [--ref ID]
  catalogue show|check|set|undo|history    model prices, limit titles, panel order
\(OwnCommands.help)
  wait drive|limit|mac|sync|hold|need ID [--on MAC] [--up-to 90s]
  speed    speed test internet | mac NAME | drive [NAME] [--on MAC]    speed plan …    speed routes    connection and speed, now and before
  github [OWNER/REPO] [--on MAC] [--now]    which Mac can push where, whose sign-in works, work not pushed
  github work [--days 7] [--run RUN] [--on MAC]      commits and pull requests that chats made, beside their tokens
  carry    carry --through MAC | now | stop | take MAC [--on MAC]    send saved chats home through another Mac
  label DRIVE --as NAME [--for PURPOSE] [--keep-free 50GB]
  backup [--on MAC|--all]    sync [--force] [--on MAC]
  storage show    storage plan STORE ROOT    storage move STORE ROOT --owner-said TEXT
  setup [FIELD]    setup set FIELD=VALUE …    setup apply FILE|-    every choice in the app
  access    activity    undo [CHANGE]    what agents may do here, what they changed, put it back
  setup scan [FOLDER]    changes    switch    for a new model: what is old, what changed, what to review
  config    raw
  vpn show|check|on|off|apps|app|provider|site|only|test|configure [--on MAC|--all]    vpn run APP    vpn env APP    vpn task APP -- COMMAND
  mailbox [on|off] [--all]    mailbox new-key    sealed notes in iCloud Drive for Macs that can’t reach each other
  hold --for 2h --reason TEXT [--pid N] [--on MAC]    release ID
  awake    awake start --for 2h | --while drive:SSD    awake rule add NAME --when power:ac    sessions, rules and limits
Options: --json --id ID --require-live --help --version
Use --owner --help for owner commands.
"""
func helpText() -> String {
    if asked.owner {
        return """
        In the owner's terminal, add --owner to the command.
          storage-root-add PATH --title TEXT --kind local|network|external [--drive-id ID]
          storage-root-remove ID    storage-move STORE ROOT    storage-delete-original STORE PATH
          peer-add TITLE|--edit ID --hosts LAN,VPN [--sync-chats=true|false] [--test-only]    peer-remove ID    peer-discover
          awake-mode auto|on|off|timed [--until ISO]
          clear-need ID    snooze-need ID MINUTES    undo-need REQUEST    rename-account ID NAME
          review-delete ID    review-restore ID    set FIELD VALUE    vpn-import PATH    history delete-expired
          catalogue accept ID    catalogue auto on|off
        """
    }
    switch asked.verb {
    case "all": return help
    case "vpn": return vpnHelp
    case "mailbox": return """
        MacAgentHelper mailbox    each Mac's state and its last note
        MacAgentHelper mailbox on [--all] --owner-said "THEIR WORDS"    --all: every Mac on the list joins when it is next reached
        MacAgentHelper mailbox off [--all]    also removes this Mac's note from iCloud Drive
        MacAgentHelper mailbox new-key    earlier notes can no longer be read
        Each Mac leaves one sealed note: awake, power, hotspot, space, room, limits left and which agents work. No titles or folders.
        Macs need to reach each other once, for the key. Mac Agent Helper must be open. A note is not a live reading.
        """
    case "catalogue":
        return """
        MacAgentHelper catalogue show [--section models|limits|panel|stale]    check    history    undo [CHANGE]
        MacAgentHelper catalogue set --source https://PROVIDER-PRICE-PAGE < entries.json
        One entry or a list. All of it is saved or none. Prices are US dollars per million tokens:
          {"model": "claude-example-9", "provider": "claude", "name": "Claude Example 9", "prices": [
            {"from": "2026-12-26", "input": 4, "output": 20, "cache_read": 0.2, "cache_write_5m": 5, "cache_write_1h": 8,
             "above": {"tokens": 200000, "input": 8, "output": 30}}]}
          {"limit": "seven_day_opus", "title": "Week, Opus"}
          {"panel": {"sections": ["needs", "usage", "agents", "macs", "history"], "group": "mac", "size": "compact", "limits": "left", "rows": {"agents": 3}}}
          Only the panel fields you send change: group (mac or account), sections, size, icon, limits, rows, onlyWhenNeeded, order, hidden, chart, usageChart. preset is simple, limits, macs, waiting or reset.
          {"panel": {"chart": {"kind": "tokens", "period": "7d", "by": "provider", "macs": "all", "list": "week"}}}
          {"panel": {"usageChart": "lines"}}
          Providers > Tokens accepts area, lines, running, bars, layers, rowLines, split, total or columns. Use null to reset.
          Graph above the menu list: off, week or 5-hour limit, tokens or API price; period, split and Macs.
          list is the limit every row of the menu shows: week, hours (5-hour), first (the one that runs out first), or auto.
          {"stale": {"id": "claude-old-command", "kind": "command", "provider": "claude", "match": ["/old"], "why": "Removed.", "removed": true}}
        provider is \(Provider.idList). A model id may end in * to match every id that starts that way.
        Prices from other days are kept. Send a price again to record that it was checked today.
        Leave out what the official page does not say. Never guess, and never send 0.
        By default the app reads two public price lists daily. catalogue show says when, and what happened.
        Prices it cannot settle are listed by catalogue check: read the official page and set what it says.
        A price that moves more than three times waits for the owner: catalogue accept ID --owner
        """
    case "usage": return usageHelp
    case "limits": return limitsHelp
    case "awake": return awakeHelp
    case "speed": return speedHelp
    case "projects": return projectsHelp
    case "name": return nameHelp
    case "carry": return carryHelp
    case "github": return githubHelp
    case "history", "restore": return historyHelp
    case "review": return reviewHelp
    case "export": return exportHelp
    case "setup" where !asked.scan, "access", "activity", "undo": return setupHelp
    case "setup", "changes", "switch": return newModelHelp
    default: return OwnCommands.help(asked.verb) ?? verbPage(asked.verb) ?? firstPage
    }
}
var json = asked.json
func localID() -> String { asked.id ?? "local" }
let answer: Answer
do {
    if let words = try vpnStart(argv) {
        print(words)
        exit(0)
    }
    if asked.help || asked.version {
        answer = Answer(req: localID(), text: asked.help ? helpText() : "MacAgentHelper 1 (\(Wire.schema))")
    } else if let own = try OwnCommands.answer(argv) {
        answer = own
    } else if let looked = try LookCommand.answer(argv) { answer = looked
    } else if let drawn = try ReplayCommand.answer(argv) { answer = drawn
    } else if let done = try ExportCommand.answer(argv, out: { try FileHandle.standardOutput.write(contentsOf: $0) }) {
        if done.error == nil, done.text.isEmpty { exit(0) }       // the records are all that goes to standard output
        answer = done; json = false
    } else {
        let command = try Command.parse(argv)
        json = command.json
        if let p = command.plan() { FileHandle.standardError.write(Data((p + "\n").utf8)) }
        if command.follows { exit(command.followRaw()) }
        if command.looksOnce { exit(command.lookOnce()) }
        if let seconds = command.liveSeconds { exit(command.followLive(seconds)) }
        answer = withExtendedLifetime(command.stopWithMe()) { CalledAs.heard(command.run(), by: command.request.caller.viaPeer, verb: command.request.verb) }
    }
} catch is OtherMac {
    exit(OtherMac.exit)
} catch let failure as Failure {
    answer = .failed(localID(), pointed(failure, asked.verb))
} catch {
    answer = .failed(localID(), unexpected(error))
}
if json {
    do {
        var data = try Wire.encoder().encode(answer)
        data.append(10)
        try FileHandle.standardOutput.write(contentsOf: data)
    } catch { exit(ErrorCode.failed.exit) }
} else {
    let output = answer.error == nil ? FileHandle.standardOutput : FileHandle.standardError
    output.write(Data((answer.human + "\n").utf8))
}
exit(answer.error?.code.exit ?? 0)
