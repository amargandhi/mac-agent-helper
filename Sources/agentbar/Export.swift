import Foundation
import HelperCore

let exportHelp = """
MacAgentHelper export runs|limits|macs|git|all [--range today|7d|30d|90d|month] [--format jsonl|sqlite] [--to FOLDER] [--with titles|git|titles,git]
  Every record behind MacAgentHelper review, all pages, with coverage first. Filters: --on, --account, --provider, --model, --app, --project, --stop
  Without --to, JSON Lines go to standard output. The last line says "record":"end". Without it the export was cut off.
  With --to the helper makes one new file in that folder and says its name. It never replaces a file. SQLite always needs --to.
  Chat titles are included only if you add --with titles, and only for chats on this Mac. Any title with a path, login or address is left out. No other chat text is included.
  git: commits of the projects chats on this Mac ran in, from git itself. Names, subjects, file paths and origin only with --with git.
MacAgentHelper export --schema    every field, its unit, where it comes from and what empty means
"""

enum ExportCommand {
    /// Writes JSON Lines page by page. nil: it is not that kind of export, so the ordinary way answers it.
    static func answer(_ argv: [String], out: (Data) throws -> Void, send: (Command) -> Answer = { $0.run() }) throws -> Answer? {
        guard argv.first == "export" else { return nil }
        var o = try Options(argv); _ = o.pop()
        if try o.flag("schema") { _ = try o.flag("json"); try o.finish(); return Answer(req: "local", text: String(ExportSchema.text.dropLast())) }
        guard !o.has("to") else { return nil }
        var c = try Command.parse(argv.filter { $0 != "--json" }), records = 0, dates: Arguments = [:]
        while true {
            let a = send(c); guard a.error == nil else { return a }
            guard case .array(let all)? = a.data?["records"] else { return .failed(c.request.id, Failure(.failed, "The export was cut off: the helper gave no records.", fix: "Install the same version of MacAgentHelper and Mac Agent Helper.")) }
            var d = Data(); for r in all { d += try Wire.encoder().encode(r); d.append(10) }; try out(d); records += all.count
            guard let next = a.data?["next"]?.string else { break }
            // The first page fixes the dates, so that a chat which starts meanwhile does not move the pages.
            if dates.isEmpty { for k in ["from", "to"] { dates[k] = a.data?[k] }; c.request.args["range"] = "custom"; c.request.args.merge(dates) { $1 } }
            guard c.request.args["after"]?.string != next else { return .failed(c.request.id, Failure(.failed, "The export was cut off: the same page came twice.")) }
            c.request.args["after"] = .string(next); c.request.id = Request(verb: "export", args: [:], caller: c.request.caller).id
        }
        try out(Wire.encoder().encode(JSONValue.object(["record": "end", "complete": true, "records": .number(Double(records))])) + Data([10]))
        return Answer(req: c.request.id)
    }
}
extension Options {
    mutating func exportCommand() throws -> (verb: String, args: Arguments) {
        var a = Arguments(); a["what"] = .string(try choice("what", ["runs", "limits", "macs", "git", "all"])); let format = take("format") ?? "jsonl"
        guard ["jsonl", "sqlite"].contains(format) else { throw usage("Unknown --format.", "Choose jsonl or sqlite.") }
        if let w = take("with") { guard !w.isEmpty, Set(w.split(separator: ",")).isSubset(of: ["titles", "git"]) else { throw usage("Only titles and git can be added with --with.", "Give titles, git or titles,git.") }; a["with"] = .string(w) }
        try rangeArguments(&a, otherwise: "30d"); let project = a["project"]; try chatFilters(&a); a["project"] = project; a["all"] = nil; if let m = take("on") { a["mac"] = .string(m) }
        guard let to = take("to") else { guard format == "jsonl" else { throw usage("SQLite needs a folder.", "Add --to FOLDER.") }; return ("export", a) }
        let f = (to as NSString).expandingTildeInPath; a["folder"] = .string(f.hasPrefix("/") ? f : URL(fileURLWithPath: f).standardizedFileURL.path); a["format"] = .string(format); a["timeout_s"] = 160
        return ("export-file", a)
    }
}
