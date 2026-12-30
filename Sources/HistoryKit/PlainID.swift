import HelperCore

extension Clean {
    /// What a chat file gives as the ID of a chat. One that does not look like an ID is not kept: the chat then goes by the short hash of its place.
    static func id(_ s: String?) -> String? { Text.plainID(s).flatMap { allowed($0) ? $0 : nil } }
}
