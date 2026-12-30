import Foundation

/// What is said about a cloud folder for saved chats. Every line is Neon's, letter for letter. The Chinese and Japanese ones are in the project’s own notes until the helper speaks them.
public enum CloudWords {
    public static let all = "This folder is in a cloud folder. At All, chats would be uploaded as they are, with any passwords in them. Choose another folder or a smaller level. Nothing was changed."
    public static let agent = "This folder is in a cloud folder, so chats would be uploaded. Only the owner can choose this folder, in the app under the main window → History → History Settings. Nothing was changed."
    public static let person = "This folder is in a cloud folder, so chats would be uploaded. The owner can choose this folder in the app under the main window → History → History Settings. Nothing was changed."
    public static let shared = "This is a cloud folder, so whole chats shared between Macs would be uploaded. Choose another folder. Nothing was changed."
}
