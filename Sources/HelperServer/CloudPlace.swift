import Foundation
import HelperCore

extension Router {
    /// Chats saved in a cloud folder are uploaded. At All, where they are saved as they are, it is never taken. Otherwise only a person can choose it, after reading so.
    func checkCloud(_ want: [String: JSONValue?], _ place: String?, _ level: String?, _ p: SetupPicture, _ who: Who, undoing: Bool) async throws {
        let isAll = level == "all", isPlace = (want["history.place"] ?? nil)?.string != nil
        guard let place, isPlace || isAll && ((want["history.level"] ?? nil) != nil || (want["history.on"] ?? nil) == true) else { return }
        guard isAll || !(undoing || who.owner && who.cloud), await isCloud(place, p.config) else { return }      // going back to a folder a person had chosen needs no second yes
        throw Failure(who.owner || isAll ? .notMet : .ownerOnly, isAll ? CloudWords.all : who.owner ? CloudWords.person : CloudWords.agent)
    }
    private static let clouds = SameLook()
    /// A drive that does not answer in time cannot be looked at. Its name still counts.
    func isCloud(_ place: String, _ c: Config) async -> Bool {
        guard let path = place.hasPrefix("/") ? place : c.roots.first(where: { $0.id == place })?.path else { return false }
        return await Self.clouds.ask(path, 3) { CloudFolder.holds(path) } ?? CloudFolder.isNamed(path)
    }
}
