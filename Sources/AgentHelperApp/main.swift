import AppKit
import AppUI
import HelperCore

LeanMemory.keepFromOthers()
let arguments = CommandLine.arguments
// Before anything of the app is made: a program that will not open leaves no icon, no window and no menu.
let launch = Launch.plan(arguments, home: ProcessInfo.processInfo.environment["AGENTHELPER_HOME"], isLoose: InstallNeed.isLoose())
switch launch {
case .help: print(Launch.options, terminator: ""); exit(0)
case .refused(let why): FileHandle.standardError.write(Data("\(why)\n".utf8)); exit(2)
default: break
}
let app = arguments.contains("--press") ? PressApp.shared : NSApplication.shared
switch launch {
case .render(let folder):
    app.setActivationPolicy(.prohibited)
    MainActor.assumeIsolated { RenderMode.start(into: URL(fileURLWithPath: folder), live: arguments.contains("--live")) }
    app.run()
case .measure(let what):
    app.setActivationPolicy(.accessory)
    MainActor.assumeIsolated { if what == "window" { MeasureWindow.start() } else if what == "film" { FilmCost.start() } else if what == "views" { MeasureViews.start() } else if what == "replay" { ReplayFilm.measure() } else if what == "settings" { WindowClicks.start() } else if what == "stats" { MeasureStats.start() } else { MeasureMode.start(popover: what == "popover") } }
    app.run()
default:
    let delegate = MainActor.assumeIsolated { AppDelegate() }
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
