import Foundation

/// The kind of network as a number, for the series `net/<mac>`.
package enum NetSeries {
    package static let words = ["Offline", "Wi-Fi", "Ethernet", "Mobile", "Other", "Thunderbolt", "Phone hotspot"]      // a number once given stays
    /// Beside `net/`, for a Mac that says more: the word for its Wi-Fi signal, and what a cable agreed, in Mbps.
    package static let more = ["signal", "link"], signals: [Connection.Signal] = [.weak, .fair, .strong]
    package static func value(_ n: NetworkInfo?) -> Double? {
        guard let n else { return nil }; switch n.connection?.kind { case .thunderbolt: return 5; case .hotspot: return 6; case .wifi: return 1; case .ethernet: return 2; case .some(.none): return 0; case .unknown, nil: break }; if !n.online { return 0 }; if n.interface == "unknown" { return nil }
        return Double(words.firstIndex(of: n.interface) ?? 4)
    }
    package static func signal(_ n: NetworkInfo?) -> Double? { n?.connection?.signal.flatMap(signals.firstIndex).map(Double.init) }
    /// Not for Wi-Fi: that one moves all the time.
    package static func link(_ n: NetworkInfo?) -> Double? { n?.connection.flatMap { $0.kind == .wifi || $0.kind == .hotspot ? nil : $0.linkMbps } }
    package static func connection(net: Double?, signal: Double?, link: Double?) -> Connection {
        let kinds: [Connection.Kind] = [.none, .wifi, .ethernet, .hotspot, .unknown, .thunderbolt, .hotspot], k = net.flatMap { kinds.indices.contains(Int($0)) ? kinds[Int($0)] : nil } ?? .unknown
        let s = k == .wifi || k == .hotspot ? signal.flatMap { signals.indices.contains(Int($0)) ? signals[Int($0)] : nil } : nil; return Connection(k, linkMbps: k == .ethernet || k == .thunderbolt ? link : nil, signal: s)
    }
    package static func word(_ v: Double) -> String? { words.indices.contains(Int(v)) ? words[Int(v)] : nil }
}
