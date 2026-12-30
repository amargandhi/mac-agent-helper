import Foundation

/// All the menu bar icon needs, in a file of its own (`Paths.iconSignal`). The helper writes it at its start and when something here changes,
/// so an app with no window open can watch that folder and leave the socket alone. Ids and states only, nothing anybody wrote.
public struct IconSignal: Codable, Sendable, Equatable {
    public struct Mac: Codable, Sendable, Equatable { public var id: String; public var state: Freshness; public var busy: Bool   // busy as last read: it only counts while state is live
        public init(id: String, state: Freshness, busy: Bool) { self.id = id; self.state = state; self.busy = busy } }
    public var schema: String
    public var macs: [Mac]          // in the owner's order, this Mac first
    public var storage: Bool        // something about storage on this Mac needs attention
    public var needs: [String]      // ids of open items that are not snoozed, sorted
    public var notices: [String]? = nil     // notices that can be shown now: ask for them with `notices` take. nil: none
    public init(macs: [Mac], storage: Bool, needs: [String]) { schema = Wire.schema; self.macs = macs; self.storage = storage; self.needs = needs }
}
extension Paths {
    /// In a folder with nothing else in it, so watching the folder tells of this file only.
    public static var iconSignal: URL { Endpoint.standard.signal }
    public static func iconSignal(in base: URL) -> URL { Endpoint(home: base).signal }
}
