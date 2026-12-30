import Foundation
import HelperCore

/// What starting the app's own program means. Decided from its options before there is a window or an icon in the menu bar.
/// Anything not known here ends at once: a test copy started with a wrong word must never open as the app over somebody's work.
public enum Launch: Equatable, Sendable {
    case app, help
    case render(String)              // the folder
    case measure(String?)
    case refused(String)             // why, in one line

    static let beside = "--beside-installed"
    private static let own: Set = ["--help", "--render", "--measure", "--open", beside]
    /// These only say more about a drawing or a measurement.
    private static let more: Set = ["--live", "--charts", "--replay", "--motion", "--measure-icon", "--measure-face", "--turn", "--clicks", "--only", "--brands", "--settings", "--begins", "--panel", "--window", "--active", "--dark",
                                    "--on-screen", "--still", "--acts", "--scene", "--turns", "--widths", "--opens", "--settle", "--press", "--watch-film", "--watch-cost", "--small"]
    static var known: Set<String> { own.union(more) }

    /// `isLoose`: this program is not in an app, and the app is installed on this Mac. `home`: AGENTHELPER_HOME.
    /// Words with one dash are left alone: macOS and Xcode add their own, such as -AppleLanguages.
    public static func plan(_ arguments: [String], home: String?, isLoose: @autoclosure () -> Bool, bundle: Bundle = .main) -> Launch {
        let all = Array(arguments.dropFirst()), options = all.filter { $0.hasPrefix("--") }
        if all.contains("--help") || all.contains("-h") { return .help }
        if let odd = options.first(where: { !known.contains($0) }) { return .refused("Unknown option: \(Text.safe(odd, max: 60)). Nothing was opened. See --help.") }
        func value(_ o: String) -> String? { all.firstIndex(of: o).flatMap { $0 + 1 < all.count && !all[$0 + 1].hasPrefix("--") ? all[$0 + 1] : nil } }
        let draws = all.contains("--render"), measures = all.contains("--measure")
        if !draws, !measures, let o = options.first(where: more.contains) { return .refused("\(o) only works with --render or --measure. Nothing was opened.") }
        for o in ["--render", "--only", "--begins"] + (draws ? [] : ["--open"]) where all.contains(o) && value(o) == nil { return .refused("\(o) needs a value. Nothing was opened.") }
        // A temporary helper home does not isolate AppStorage or window state. Refuse before AppKit starts.
        if draws || measures {
            let id = bundle.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            if id == "com.agenthelper.app" || (id.isEmpty && bundle.bundleURL.pathExtension.lowercased() == "app") {
                return .refused("Use a test copy with its own bundle identifier for --render or --measure. Nothing was opened.")
            }
        }
        if draws, let f = value("--render") { return .render(f) }
        if measures { return .measure(value("--measure")) }
        if home == nil, !all.contains(beside), isLoose() {
            return .refused("Mac Agent Helper is already installed on this Mac, and this copy is outside an app bundle, so it was not opened. To test it, set AGENTHELPER_HOME to an empty folder. To open it with the real settings, add \(beside).")
        }
        return .app
    }
    public static var options: String {
        """
        AgentHelperApp is Mac Agent Helper's own program. For everyday use, run MacAgentHelper.

          --open panel|dashboard|settings|setup
              Open the app at that view.
          --render FOLDER
              Render every screen from sample data as images in FOLDER, then exit. The following options narrow what is rendered.
              \(more.sorted().joined(separator: " "))
          --measure panel|popover|window|views|replay|settings
              Open and time real windows with sample data, then exit.
          \(beside)
              For developers. Allow a copy outside an app bundle to open as the full app even when Mac Agent Helper is installed. Uses the real settings unless AGENTHELPER_HOME points to another folder.
          --help
              Show this list and exit.

          AGENTHELPER_HOME=FOLDER
              Use FOLDER for helper data. macOS keeps app preferences separately.
              For --render and --measure, use a test build with its own bundle identifier.

        """
    }
}
