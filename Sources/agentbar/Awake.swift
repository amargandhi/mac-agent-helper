import Foundation
import HelperCore

let awakeHelp = """
MacAgentHelper awake    what keeps this Mac awake, the rules and the limits. --json for everything
MacAgentHelper awake start --for 2h | --until 23:00 | --until-stopped | --while CONDITION   [--reason TEXT] [--display on|off]
MacAgentHelper awake edit ID    the same options    extend ID --for 30m    end ID    pause ID|auto|rules    resume ID|auto|rules
MacAgentHelper awake mode auto|on|off
MacAgentHelper awake rule add NAME --when CONDITION [--when CONDITION] [--display on|off]    all conditions must match
MacAgentHelper awake rule edit ID [--name NAME] [--when CONDITION] [--display on|off|as-set]    rule remove ID
MacAgentHelper awake set display on|off    battery 20|off    low-power on|off    notify on|off    duration 1h    drives "SSD,Work"|none
MacAgentHelper awake set after 10m    how long to stay awake after work finishes (1 minute to 2 hours)
MacAgentHelper awake set answer 1h|off    stay awake while an agent waits for your answer (up to 4 hours)
MacAgentHelper awake set quiet 4h    how long quiet commands still count as work (10 minutes to 12 hours)
MacAgentHelper awake set commands|remote|builds on|off    count commands left running, tasks from another Mac or builds as work
MacAgentHelper awake set strong on|off    keep working with the screen off when plugged in, even after Sleep
MacAgentHelper awake set mains-only on|off    only stay awake when plugged in
MacAgentHelper awake set screen off|work|on    screen can turn off, stay on while agents work, or stay on
MacAgentHelper awake set disks on|off    keep disks awake when plugged in
MacAgentHelper awake saver now    start the screen saver    lock    lock the screen    sleeps    show when this Mac recently slept
MacAgentHelper awake shortcut timer|display|rules ctrl+opt+k|none    toggle timer|display|rules    undo [CHANGE]
MacAgentHelper awake choices    find TEXT    transfers --folder PATH    what a condition can be on this Mac
Conditions: agent:codex  app:BUNDLE.ID  front:BUNDLE.ID  pid:123  job:ID  drive:ID  screen:external  screen:mirror  screens:2
  net:wifi  net:ethernet  net:NAME  vpn:ID  power:ac  power:battery  power:charging  above:40  days:Mon,Fri@22:00-08:00
  audio:playing  audio:external  audio:NAME  usb:NAME  bt:NAME  cpu:60@5 (60% for 5 minutes)  idle:10  used:10 (minutes)  ip:192.168.1.0/24  dns:SERVER
A name works for a drive, an app or a VPN when only one thing has it: --while "drive:SSD"
An agent's session lasts 4 hours at most and can be extended. Add --on MAC for another Mac.
--on all, or --on MAC,MAC, for mode, set, start, end sessions, rule add and pause or resume rules. Each Mac says what became of it.
MacAgentHelper awake --on all    how these settings stand on each Mac, and where they differ
In the owner's terminal add --owner. MacAgentHelper awake saver opens the screen saver settings.
"""

extension Options {
    mutating func awakeCommand(_ now: Date) throws -> (verb: String, args: Arguments) {
        let word = pop() ?? "show"; var a: Arguments = [:]
        func act(_ name: String) -> (String, Arguments) { a["action"] = .string(name); return ("awake-set", a) }
        switch word {
        case "show": return ("awake", [:])
        case "sleeps": return ("awake", ["sleeps": true])
        case "saver": guard pop() == "now" else { throw usage("Use MacAgentHelper awake saver now to start the screen saver.") }; return act(word)
        case "lock": return act(word)
        case "choices": return ("awake", ["choices": true])
        case "find": return ("awake", ["find": .string(try required("text", positional: true))])
        case "transfers":
            let f = (try required("folder", positional: true) as NSString).expandingTildeInPath
            return ("awake", ["folder": .string(f.hasPrefix("/") ? f : URL(fileURLWithPath: f).standardizedFileURL.path)])
        case "start": try awakeTime(&a, now); return act("start")
        case "edit": a["id"] = .string(try required("session", positional: true)); try awakeTime(&a, now); return act("edit")
        case "extend":
            a["id"] = .string(try required("session", positional: true)); a["for_s"] = .number(Double(try seconds(required("for", positional: true)))); return act("extend")
        case "end", "pause", "resume": a["id"] = .string(try required("session", positional: true)); return act(word)
        case "mode": a["mode"] = .string(try choice("mode", ["auto", "on", "off"])); return act("mode")
        case "rule":
            let what = try choice("action", ["add", "edit", "remove"])
            if what == "add" { a["name"] = .string(try required("name", positional: true)) } else { a["id"] = .string(try required("rule", positional: true)); if what == "edit" { a["name"] = take("name").map(JSONValue.string) } }
            if what != "remove" {
                a["when"] = takeAll("when").map { .array($0.map(JSONValue.string)) }; try awakeDisplay(&a)
                if what == "add", a["when"] == nil { throw usage("Missing --when.", "MacAgentHelper awake choices") }
            }
            return act("rule-" + what)
        case "set":
            let name = try choice("setting", ["display", "battery", "low-power", "notify", "duration", "drives", "after", "answer", "quiet", "commands", "remote", "builds", "strong", "mains-only", "disks", "screen"]), v = try required("value", positional: true)
            a["name"] = .string(name.replacingOccurrences(of: "-", with: "_"))
            switch name {
            case "drives": a["value"] = v == "none" || v == "off" ? .null : .array(v.split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces)) })
            case "screen": guard AwakeScreen.Want(rawValue: v) != nil else { throw usage("Use off, work or on.") }; a["value"] = .string(v)
            case "answer" where v == "off": a["value"] = 0
            case "duration", "after", "answer", "quiet": a["value"] = .number(Double(try seconds(v)))
            case "battery": a["value"] = v == "off" || v == "none" ? .null : .number(Double(try positive(v.hasSuffix("%") ? String(v.dropLast()) : v)))
            default: guard v == "on" || v == "off" else { throw usage("Use on or off.") }; a["value"] = .bool(v == "on")
            }
            return act("set")
        case "shortcut":
            a["name"] = .string(try choice("shortcut", AwakeSettings.shortcutNames)); let v = try required("keys", positional: true); a["value"] = v == "none" ? .null : .string(v); return act("shortcut")
        case "toggle": a["what"] = .string(try choice("name", AwakeSettings.shortcutNames)); return act("toggle")
        case "undo": a["id"] = try changeID().map(JSONValue.string); return act("undo")
        default: throw usage("There is no awake command called \"\(Text.safe(word, max: 30))\".", "Did you mean MacAgentHelper awake \(nearest(word, in: ["start", "edit", "extend", "end", "pause", "resume", "mode", "rule", "set", "shortcut", "toggle", "undo", "choices", "find", "transfers", "saver", "sleeps", "lock"]))?")
        }
    }
    private mutating func awakeTime(_ a: inout Arguments, _ now: Date) throws {
        if let s = take("for") { a["for_s"] = .number(Double(try seconds(s))) }
        if let s = take("until") {
            let end = try isoTime(s, now: now, next: true)      // also checks it
            if has("on"), s.count == 5 { a["until_local"] = .string(s) } else { a["until"] = .string(end) }      // on another Mac it is that Mac's clock
        }
        if try flag("until-stopped") { a["indefinite"] = true }; if try flag("one-click") { a["preset"] = true }
        a["while"] = take("while").map(JSONValue.string); a["reason"] = take("reason").map(JSONValue.string); try awakeDisplay(&a)
    }
    private mutating func awakeDisplay(_ a: inout Arguments) throws {
        guard let d = take("display") else { return }
        guard let v: JSONValue = ["on": true, "off": false, "as-set": .null][d] else { throw usage("Use --display on, off or as-set.") }; a["display"] = v
    }
}

/// Opens the screen saver settings for a person.
enum AwakeSaver {
    static let link = "x-apple.systempreferences:com.apple.ScreenSaver-Settings.extension"
    static func answer(_ argv: [String], environment: [String: String] = ProcessInfo.processInfo.environment, open: (String) throws -> Int32 = AwakeSaver.open) throws -> Answer? {
        guard argv.filter({ !$0.hasPrefix("--") }) == ["awake", "saver"] else { return nil }
        guard callerFrom(environment).agent == "unknown" else { throw Failure(.ownerOnly, "Only the owner can open System Settings. Nothing was opened.", fix: "Ask the owner to run MacAgentHelper awake saver.") }
        guard try open(link) == 0 else { throw Failure(.failed, "System Settings did not open.", fix: "Open System Settings, Screen Saver.") }
        return Answer(req: "local", text: "Opened the screen saver settings.")
    }
    static func open(_ link: String) throws -> Int32 { let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/open"); p.arguments = [link]; let end = ProgramEnd(p); try p.run(); return end.code(within: 30) ?? -1 }
}
