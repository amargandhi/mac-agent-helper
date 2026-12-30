import Foundation
import HelperCore

/// Finds times macOS refused an app access to something. Reads the system log, so only on request.
enum Refusals {
    static func read(minutes: Int, mac: String) async -> [EventItem] {
        let m = min(max(minutes, 1), 240)
        let r = await Shell.run("/usr/bin/log", ["show", "--last", "\(m)m", "--style", "compact", "--predicate", "subsystem == \"com.apple.TCC\" AND eventMessage BEGINSWITH \"AUTHREQ_\""], timeout: 9)
        if r.timedOut || !r.ok {
            return [EventItem(mac: mac, kind: "refusal-unknown", text: r.timedOut ? "The system log took too long to read, so refusals are unknown." : "The system log could not be read, so refusals are unknown.")]
        }
        return parse(r.out, mac: mac)
    }
    /// Each request is several lines tied together by msgID. Quiet checks (preflight) refuse nothing and are left out.
    static func parse(_ log: String, mac: String) -> [EventItem] {
        struct Ask { var service = ""; var subject = ""; var real = false }
        var asks: [String: Ask] = [:]; var groups: [String: (at: Date, count: Int, text: String)] = [:]
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        for line in log.split(separator: "\n") {
            guard let id = field("msgID", line) else { continue }
            if line.contains("AUTHREQ_CTX") { asks[id, default: Ask()].service = field("service", line) ?? ""; asks[id]?.real = line.contains("preflight=no") }
            else if line.contains("AUTHREQ_SUBJECT") { asks[id, default: Ask()].subject = field("subject", line) ?? "" }
            else if line.contains("AUTHREQ_RESULT"), field("authValue", line) == "0", let a = asks[id], a.real, !a.subject.isEmpty {
                let at = f.date(from: String(line.prefix(23))) ?? Date()
                let who = (a.subject.hasPrefix("/") ? (a.subject as NSString).lastPathComponent : a.subject)
                let key = who + a.service
                groups[key] = (at, (groups[key]?.count ?? 0) + 1, "macOS refused \(Text.safe(who, max: 50)): \(plain(a.service))")
            }
        }
        return groups.map { k, v in EventItem(id: "refusal-" + Text.shortHash(k + "\(Int(v.at.timeIntervalSince1970))"), at: v.at, mac: mac, kind: "refusal", text: v.text + (v.count > 1 ? " (\(v.count) times)" : "")) }.sorted { $0.at > $1.at }
    }
    private static func field(_ name: String, _ line: Substring) -> String? {
        guard let r = line.range(of: name + "=") else { return nil }
        return line[r.upperBound...].prefix { $0 != "," }.trimmingCharacters(in: .whitespaces)
    }
    static func plain(_ service: String) -> String {
        let s = service.replacingOccurrences(of: "kTCCService", with: "")
        let names = ["SystemPolicyAllFiles": "full disk access", "SystemPolicyDesktopFolder": "the Desktop folder", "SystemPolicyDocumentsFolder": "the Documents folder", "SystemPolicyDownloadsFolder": "the Downloads folder",
                     "SystemPolicyNetworkVolumes": "network drives", "SystemPolicyRemovableVolumes": "external drives", "SystemPolicyAppData": "another app's data", "SystemPolicyAppBundles": "changing other apps",
                     "Accessibility": "accessibility", "ScreenCapture": "screen recording", "AppleEvents": "controlling another app", "PostEvent": "sending key presses", "ListenEvent": "watching key presses",
                     "Microphone": "the microphone", "Camera": "the camera", "DeveloperTool": "developer tools", "AddressBook": "contacts", "Calendar": "calendars", "Photos": "photos"]
        return names[s] ?? Text.safe(s, max: 40)
    }
}
