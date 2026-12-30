import AppKit
import UniformTypeIdentifiers

/// The system's own open panel. Picking something is also what gives macOS the owner's consent for that place.
@MainActor
enum FilePicker {
    static func folder(message: String, prompt: String, startingAt path: String? = nil) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.showsHiddenFiles = false
        return await show(panel, message, prompt, path)
    }

    static func hiddenFolder(message: String, prompt: String, startingAt path: String? = nil) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.showsHiddenFiles = true
        return await show(panel, message, prompt, path)
    }

    static func file(message: String, prompt: String) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = false
        return await show(panel, message, prompt, nil)
    }

    private static func show(_ panel: NSOpenPanel, _ message: String, _ prompt: String, _ path: String?) async -> URL? {
        panel.allowsMultipleSelection = false
        panel.message = message; panel.prompt = prompt
        if let path { panel.directoryURL = URL(filePath: path) }
        let answer = if let window = NSApp.keyWindow { await panel.beginSheetModal(for: window) } else { await panel.begin() }
        return answer == .OK ? panel.url : nil
    }
}
