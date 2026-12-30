import SwiftUI
import AppKit

/// The icon for each part of the app: Apple's wherever one fits, and ours only for the agent and the VPN tunnel, which Apple has no icon for.
/// Ours have Apple's line, corners and weights. packaging/icons/draw.py draws them. Actions and real things such as drives are in `Symbols`.
/// Write `Image(part: .storage)` or `Label("Storage", part: .storage)`.
public enum Part: String, CaseIterable, Sendable {
    case overview, limits, accounts, agents, macs, connections, storage, history, reviews, backups, sync
    case vpn, vpnOff = "vpn-off", vpnProblem = "vpn-problem", awake, awakeOff = "awake-off"
    case requests, notifications, permissions, menuBar = "menubar", colours, general, setup, models, activity, speed, stats, about

    public var isOurs: Bool { switch self { case .agents, .vpn, .vpnOff, .vpnProblem: true; default: false } }
    public var name: String { isOurs ? "part-" + rawValue : apple }
    /// Apple's symbol. For ours it is the nearest one, for a bare build that has no bundle to hold them.
    public var apple: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .limits: "gauge.with.needle"
        case .accounts: "person.crop.circle"
        case .agents: "terminal"
        case .macs: "desktopcomputer.and.macbook"
        case .connections: "link"
        case .storage: "externaldrive"
        case .history: "bubble.left.and.text.bubble.right"
        case .reviews: "text.page.badge.magnifyingglass"
        case .backups: "clock.arrow.trianglehead.counterclockwise.rotate.90"
        case .sync: "arrow.trianglehead.2.clockwise.rotate.90"
        case .vpn: "checkmark.shield.fill"
        case .vpnOff: "shield"
        case .vpnProblem: "exclamationmark.shield.fill"
        case .awake: "eye"
        case .awakeOff: "eye.half.closed"
        case .requests: "exclamationmark.bubble"
        case .notifications: "bell"
        case .permissions: "key"
        case .menuBar: "menubar.rectangle"
        case .colours: "paintpalette"
        case .general: "gearshape"
        case .setup: "checklist"
        case .models: "cube"
        case .activity: "waveform.path.ecg"
        case .speed: "speedometer"
        case .about: "info.circle"
        case .stats: "thermometer.medium"
        }
    }
}

/// The menu bar icon: the agent is the lid of a MacBook. Solid is at work, an outline is not, a dot at the corner needs the person and shut eyes are not known.
public enum MenuMark: String, CaseIterable, Sendable {
    case working, idle, attention, unknown
    public var name: String { "mark-" + rawValue }
    public var stock: String {
        switch self {
        case .working: "app.badge.fill"
        case .idle: "app"
        case .attention: "exclamationmark.square"
        case .unknown: "app.dashed"
        }
    }
    /// The face standing still, as a template image, so the menu bar colours it for light, dark, tinted and selected.
    @MainActor public var image: NSImage { FaceMotion(goal).image() }
}

public extension Image {
    /// Keep awake is our own eye everywhere, with fine lines: Apple's has a thick ring in it.
    @MainActor init(part: Part) { self = part == .awake ? Image(nsImage: EyeInk.open) : part == .awakeOff ? Image(nsImage: EyeInk.shut) : Symbols.image(part.name) }
}
public extension Label where Title == Text, Icon == Image {
    @MainActor init(_ title: String, part: Part) { self.init { Text(title) } icon: { Image(part: part) } }
}
