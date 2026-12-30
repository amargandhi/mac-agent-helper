import Foundation
import HelperCore

/// The one thing that keeps a Mac from being ready, short enough for a row. The whole sentence stays in the tooltip, and all figures with the agents.
public enum ReadyReason: String, CaseIterable, Sendable {
    case offline, diskBelow, diskFilling, diskSlow, memory, swap, heat, queue, busy, battery, lowPower, simulator, limits, easing, noReading

    /// nil: a kind that this version does not know, so its own words have to do.
    public init?(_ r: Room.Reason) {
        let code = r.said?.code ?? ""
        // First what is said of the reading itself: that it is over, or that nobody has it.
        if code.hasPrefix("room.better.") || code == "room.memory.easing" { self = .easing; return }
        if code.hasPrefix("room.noReading.") || code.hasSuffix(".unread") || code.hasSuffix(".was") || r.what == "no_reading" { self = .noReading; return }
        switch r.what {
        case "offline": self = .offline
        case "disk_space": self = .diskBelow
        case "disk": if code == "room.disk.slow" || r.text.contains("slow") { self = .diskSlow } else { self = .diskFilling }
        case "memory": self = .memory
        case "swap": self = .swap
        case "heat": self = .heat
        // An earlier version also says how busy the cores are, with nothing waiting for them.
        case "processor": self = code == "room.processor" || code.hasPrefix("room.busy") || r.text.hasPrefix("performance cores") ? .busy : .queue
        case "battery": self = .battery
        case "power": self = .lowPower
        case "simulator": self = .simulator
        case "limits": self = .limits
        case "agents": self = .noReading
        default: return nil
        }
    }
}
