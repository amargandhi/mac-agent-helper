import Foundation

/// What `snapshot` with `since` sends: the whole picture and its mark, or only that nothing changed.
public struct FleetReply: Decodable, Sendable { public var fleet: FleetSnapshot?; public var revision: String?   // fleet nil: unchanged. revision nil: an older helper
    private enum CodingKeys: String, CodingKey { case unchanged, revision }
    public init(from d: Decoder) throws { let c = try d.container(keyedBy: CodingKeys.self); revision = try c.decodeIfPresent(String.self, forKey: .revision); fleet = try c.decodeIfPresent(Bool.self, forKey: .unchanged) == true ? nil : try FleetSnapshot(from: d) }
}
