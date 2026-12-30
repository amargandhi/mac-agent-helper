import SwiftUI
import AppKit
import HelperCore

/// Every symbol the app uses, by what it means. One meaning has one symbol and no symbol has two meanings.
/// Write `Image(symbol: Symbols.laptop)`. All of them are in macOS 26; a test checks that.
public enum Symbols {
    // The parts of the app are in `Part`.
    public static let settings = "gearshape"
    public static let sidebar = "sidebar.leading"

    // One Mac, by its model alone. A name such as "Air" may be a nickname.
    public static let laptop = "macbook"
    public static let macMini = "macmini"
    public static let macStudio = "macstudio"
    public static let macPro = "macpro.gen3"
    public static let otherMac = "desktopcomputer"

    // Drives. Only the hard disk is ours: Apple has none.
    public static let internalDrive = "internaldrive"
    public static let externalDrive = "externaldrive"          // an SSD, or one macOS says nothing about
    public static let hardDisk = "drive-hdd"
    public static let networkDrive = "externaldrive.connected.to.line.below"
    public static let driveProblem = "externaldrive.fill.badge.exclamationmark"

    // What needs attention, and results.
    public static let question = "bubble.left.fill"
    public static let waiting = "questionmark.bubble"          // an agent stopped at a question. A recorded request has its own icon
    public static let warning = "exclamationmark.triangle.fill"
    public static let confirmed = "checkmark.circle"
    public static let unknown = "questionmark.circle"
    public static let paused = "pause.circle"
    public static let fix = "wrench.and.screwdriver"
    public static let keep = "lock"                            // the owner's own rule, not to be weakened
    public static let chosen = "checkmark"                     // a tick in a list, or "Copied"

    public static let tailscale = "point.3.connected.trianglepath.dotted"      // the second way to another Mac

    public static let differs = "notequal"                     // another version on another Mac. Not a fault

    public static let repository = "arrow.triangle.branch"     // a repository on GitHub. Not the company's own mark

    // Controls.
    public static let allProviders = "square.stack"
    public static let disclosure = "chevron.forward"           // turn it 90 degrees when open
    public static let more = "ellipsis"
    public static let copy = "doc.on.doc"
    public static let rename = "pencil"
    public static let remove = "minus.circle"
    public static let reorder = "line.3.horizontal"
    public static let search = "magnifyingglass"
    public static let refresh = "arrow.clockwise"
    public static let close = "xmark"
    public static let back = "chevron.backward", forward = disclosure
    public static let openElsewhere = "arrow.up.right"
    public static let window = "macwindow"
    // A graph that runs again from its start.
    public static let replay = "memories"
    public static let toNow = "forward.end"
    public static let loop = "repeat"
    public static let held = "pause.fill"

    /// Ours, with the nearest of Apple's for a bare build: tools/bundle.sh puts ours in the app.
    static let ours: [String: String] = Dictionary(uniqueKeysWithValues: Part.allCases.filter(\.isOurs).map { ($0.name, $0.apple) } + [(hardDisk, "opticaldiscdrive")])
    /// Looked up once: a bundle has all of ours or none.
    @MainActor private static let isDrawn = NSImage(named: Part.agents.name) != nil
    /// A symbol by its name, ours or Apple's.
    @MainActor static func image(_ name: String) -> Image { ours[name].map { isDrawn ? Image(name) : Image(systemName: $0) } ?? Image(systemName: name) }

    /// A drive by what it is. macOS does not always say SSD or hard disk; then it is the plain external drive.
    public static func drive(_ d: DriveInfo) -> String { drive(d.kind, d.medium) }
    static func drive(_ kind: DriveInfo.Kind, _ medium: DriveInfo.Medium?) -> String { kind == .network ? networkDrive : kind == .external ? (medium == .hdd ? hardDisk : externalDrive) : internalDrive }

    static let all = [
        settings, sidebar, laptop, macMini, macStudio, macPro, otherMac, internalDrive, externalDrive, networkDrive, driveProblem,
        question, waiting, warning, confirmed, unknown, paused, fix, keep, chosen, tailscale, differs,
        allProviders, disclosure, more, copy, rename, remove, reorder, search, refresh, close, back, openElsewhere, window, replay, toNow, loop, held,
    ]
}
