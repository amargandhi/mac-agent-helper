import CoreServices
import Foundation
import ImageIO

/// The real icon of each product, read from the copy the person has installed. None of this artwork is in our own bundle.
/// `cached` holds one fetched from another of their Macs, for a product that is not installed here.
public enum ProductIcon {
    /// Where macOS says an app is, those in the usual folders first. One in the Trash or run from a disk image is not an installed app.
    public static func apps(_ id: String) -> [URL] {
        let all = (LSCopyApplicationURLsForBundleIdentifier(id as CFString, nil)?.takeRetainedValue() as? [URL] ?? []).filter { u in !["/.Trash/", "/AppTranslocation/", "/DerivedData/"].contains { u.path.contains($0) } }
        func rank(_ u: URL) -> Int { u.path.hasPrefix("/Applications/") ? 0 : u.path.hasPrefix(NSHomeDirectory() + "/Applications/") ? 1 : 2 }
        return all.sorted { (rank($0), $0.path) < (rank($1), $1.path) }
    }
    public static func installed(_ b: Brand, dark: Bool = false, find: (String) -> [URL] = apps) -> URL? {
        for id in b.bundles { for a in find(id) { if let u = file(in: a, for: b, dark: dark && hasDark(b)), FileManager.default.isReadableFile(atPath: u.path) { return u } } }
        return nil
    }
    /// Only Codex brings a second picture for a dark screen.
    public static func hasDark(_ b: Brand) -> Bool { b.id == "codex" || b.like == "codex" }
    private static func file(in app: URL, for b: Brand, dark: Bool) -> URL? {
        let folder = app.appending(path: "Contents/Resources"), codex = folder.appending(path: dark ? "icon-codex-dark-color.png" : "icon-codex-light.png"), i = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))
        // ChatGPT and Codex are one app with two icons, under the identifier Codex had. Each product keeps its own. The app from before had only Codex.
        if i?["CFBundleIdentifier"] as? String == "com.openai.codex" {
            let isBoth = FileManager.default.fileExists(atPath: codex.path)
            if b.id == "codex", isBoth { return codex }; guard isBoth != (b.id == "codex") else { return nil }
            if !isBoth, app.lastPathComponent != "Codex.app" { return nil }
        }
        guard let n = i?["CFBundleIconFile"] as? String, !n.isEmpty, !n.contains("/") else { return nil }
        return folder.appending(path: (n as NSString).pathExtension.isEmpty ? n + ".icns" : n)
    }
    public static func cached(_ b: Brand) -> URL { Paths.base.appending(path: "icons/\(b.id == "codex" ? "codex-2" : b.id).png") }   // an older helper may have kept ChatGPT's under Codex's name
    /// The brands with a picture of their own. Another only borrows one of these.
    public static let own = Brand.all.filter { !$0.bundles.isEmpty }
    /// Where a picture for this one may be, the best first: its own app, the same from another Mac, then the product it belongs to.
    public static func places(_ b: Brand, dark: Bool = false) -> [URL] {
        ([b] + [b.like.flatMap { Brand[$0] }].compactMap(\.self)).filter { !$0.bundles.isEmpty }.flatMap { x in [installed(x, dark: dark), cached(x)].compactMap(\.self) }
    }
    /// The largest picture in a file, no more than `most` points across. nil for anything that is not a picture.
    public static func picture(_ s: CGImageSource, most: Int) -> CGImage? {
        func width(_ i: Int) -> Int { (CGImageSourceCopyPropertiesAtIndex(s, i, nil) as? [CFString: Any])?[kCGImagePropertyPixelWidth] as? Int ?? 0 }
        let n = CGImageSourceGetCount(s); guard n > 0, let best = (0..<n).max(by: { width($0) < width($1) }) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(s, best, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: most, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
    }
}
