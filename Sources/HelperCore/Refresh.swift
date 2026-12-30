import Foundation

/// Seconds on the wire, with "auto" for the existing cadence. Limits keep their numeric minutes field.
public enum RefreshKind: String, CaseIterable, Sendable {
    case chats = "refresh.chats", local = "refresh.local", peers = "refresh.peers"
    case prices = "refresh.prices", versions = "refresh.versions"

    public var automatic: Int {
        switch self {
        case .chats, .versions: 300
        case .local: 15
        case .peers: 60
        case .prices: 86400
        }
    }
    public var choices: [Int] {
        switch self {
        case .chats: [120, 600]
        case .local: [30, 45]
        case .peers: [120, 180]
        case .prices: [172800, 604800]
        case .versions: [900, 3600]
        }
    }
    var spec: SetupSpec {
        let title = switch self {
        case .chats: "Tokens and chats"
        case .local: "This Mac in the background"
        case .peers: "Other Macs"
        case .prices: "Prices"
        case .versions: "App versions"
        }
        func time(_ n: Int) -> String { n >= 86400 ? "\(n / 86400) d" : n >= 60 ? "\(n / 60) min" : "\(n) s" }
        let list = [SetupChoice("auto", "Automatic (\(time(automatic)))")] + choices.map { SetupChoice(.string(String($0)), time($0)) }
        return SetupSpec(id: rawValue, title: title, what: "Usual interval in seconds. Automatic is \(time(automatic)).", kind: .choice, fallback: "auto", level: .manage, choices: list)
    }
}

extension Config {
    public func interval(_ kind: RefreshKind) -> Int {
        guard let n = refreshSeconds?[kind.rawValue], kind.choices.contains(n) else { return kind.automatic }
        return n
    }
    public func choice(_ kind: RefreshKind) -> JSONValue {
        let s = interval(kind)
        return s == kind.automatic ? "auto" : .string(String(s))
    }
    public mutating func choose(_ kind: RefreshKind, _ value: JSONValue?) {
        var list = refreshSeconds ?? [:]
        list[kind.rawValue] = value?.string.flatMap(Int.init).flatMap { kind.choices.contains($0) ? $0 : nil }
        refreshSeconds = list.isEmpty ? nil : list
    }
}
