import SwiftUI
import AppKit
import ImageIO
import HelperCore

/// The product's own icon, so an account is recognised before its name is read.
struct ProviderIcon: View {
    let provider: Provider; var size: CGFloat = 18
    var body: some View { BrandIcon(brand: .icon(of: provider), size: size) }
}
extension Brand {
    /// The picture and name that stand for a provider's accounts. Grok Build and Gemini CLI are the tools, whose makers' brands are wider than them.
    static func icon(of p: Provider) -> Brand {
        switch p { case .grok: Brand["grok-build"] ?? .of(p); case .gemini: Brand["gemini-cli"] ?? .of(p); default: .of(p) }
    }
}

/// One product at any size. Its own icon where one of the Macs has it, or else its first letter in the same frame, which is never meant to look like a logo.
struct BrandIcon: View {
    let brand: Brand; var size: CGFloat = 18
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let edge = RoundedRectangle(cornerRadius: size * BrandPicture.corner, style: .continuous), found = ProviderIcons.shared.look(brand, dark: scheme == .dark, size: size)
        ZStack {
            if case .picture(let i) = found { Image(nsImage: i).resizable().interpolation(.high) }
            else {
                edge.fill(Color.primary.opacity(0.09))
                if case .none = found { Text(verbatim: brand.initial).font(.system(size: size * 0.56, weight: .semibold, design: .rounded)).foregroundStyle(PanelLook.quiet).fixedSize() }
            }
        }
        .overlay { edge.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5) }     // a white icon on white, and a black one on black
        .frame(width: size, height: size).help(brand.title).accessibilityElement(children: .ignore).accessibilityLabel(brand.title).accessibilityAddTraits(.isImage)
    }
}

/// The app a chat ran in, and in its corner whose model it was, where that is another maker's.
struct ChatIcon: View {
    let brands: ChatBrands; var size: CGFloat = 18
    var body: some View {
        let small = max(10, (size * 0.56).rounded()), out = (small * 0.3).rounded()
        BrandIcon(brand: brands.app, size: size)
            .clipShape(CornerGap(side: brands.owner == nil ? 0 : small + 2, out: out + 1), style: FillStyle(eoFill: true))     // a clear line around the second one, on any ground
            .overlay(alignment: .bottomTrailing) { if let o = brands.owner { BrandIcon(brand: o, size: small).offset(x: out, y: out) } }
            .help(brands.title).accessibilityElement(children: .ignore).accessibilityLabel(brands.title).accessibilityAddTraits(.isImage)
    }
}

private struct CornerGap: Shape {
    let side: CGFloat, out: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path(r); guard side > 0 else { return p }
        let hole = CGRect(x: r.maxX + out - side, y: r.maxY + out - side, width: side, height: side).intersection(r)
        p.addPath(UnevenRoundedRectangle(topLeadingRadius: side * BrandPicture.corner, style: .continuous).path(in: hole)); return p
    }
}

/// The icons, found and decoded away from the main thread and kept small: 6 KB each for a list, 64 KB for a heading. The originals are 1,024 points
/// across and would hold several megabytes each. Drawing a view never looks at the disk for one that is known to be missing: `prepare` does.
@MainActor @Observable public final class ProviderIcons {
    public static let shared = ProviderIcons()
    enum Look { case picture(NSImage), none, loading }
    private struct Key: Hashable, Sendable { var id: String, dark: Bool, large: Bool }
    private var kept: [Key: NSImage] = [:]
    private var missing: Set<String> = []
    @ObservationIgnored private var loading: Set<Key> = []
    @ObservationIgnored private var lookedAt = Date.distantPast
    @ObservationIgnored private var first: Task<Void, Never>?

    func look(_ b: Brand, dark: Bool, size: CGFloat) -> Look {
        guard b.isKnown, !missing.contains(b.id) else { return .none }
        let k = Self.key(b, dark, large: size > 20); if let i = kept[k] { return .picture(i) }
        if !loading.contains(k) { loading.insert(k); Task { await load([(b, k)]) } }
        // The one for lists is there already, and is better than nothing for the moment it takes.
        return kept[Self.key(b, dark, large: false)].map { .picture($0) } ?? .loading
    }
    /// Looked for and not found.
    func isMissing(_ p: Provider) -> Bool { missing.contains(p.rawValue) }
    /// Ready before the first screen needs them. Later, those that were missing are looked for again.
    public func prepare() async {
        if let first { await first.value } else { let t = Task { await load(Brand.all.flatMap { b in [false, true].map { (b, Self.key(b, $0, large: false)) } }) }; first = t; lookedAt = Date(); await t.value; return }
        guard !missing.isEmpty, lookedAt.timeIntervalSinceNow < -30 else { return }; lookedAt = Date()
        await load(Brand.all.filter { missing.contains($0.id) }.flatMap { b in [false, true].map { (b, Self.key(b, $0, large: false)) } })
    }
    private static func key(_ b: Brand, _ dark: Bool, large: Bool) -> Key { Key(id: b.id, dark: dark && ProductIcon.hasDark(b), large: large) }
    private func load(_ all: [(Brand, Key)]) async {
        var seen = Set<Key>(); let want = all.filter { seen.insert($0.1).inserted && kept[$0.1] == nil }; guard !want.isEmpty else { return }; loading.formUnion(want.map(\.1))
        let found = await Task.detached(priority: .userInitiated) { BrandPicture.read(want.map { ($0.0, $0.1.dark, $0.1.large) }) }.value
        var pictures = kept, gone = missing
        for ((b, k), i) in zip(want, found) { loading.remove(k); if let i { pictures[k] = NSImage(cgImage: i, size: .init(width: i.width / 2, height: i.height / 2)); gone.remove(b.id) } else if !k.large { gone.insert(b.id) } }
        kept = pictures; if gone != missing { missing = gone }
    }
}

/// Makes a picture ready for drawing. Every one comes out as the same square, whatever shape its maker chose.
enum BrandPicture {
    static let corner: CGFloat = 0.25, small = 40, large = 128
    /// One result for each that is asked for. Two that use one file get one picture.
    static func read(_ all: [(brand: Brand, dark: Bool, large: Bool)]) -> [CGImage?] {
        var done: [String: CGImage] = [:]
        return all.map { b, dark, large in
            for u in ProductIcon.places(b, dark: dark) { let k = "\(large)\(u.path)"; if let i = done[k] { return i }; if let i = CGImageSourceCreateWithURL(u as CFURL, nil).flatMap({ made($0, large ? Self.large : small) }) { done[k] = i; return i } }
            return nil
        }
    }
    static func made(_ s: CGImageSource, _ side: Int) -> CGImage? { ProductIcon.picture(s, most: side > small ? 256 : 128).flatMap { made($0, side) } }
    /// An app icon fills the frame: its clear margin is cut off. A round one, or a mark with no ground, is set smaller on a plain ground that it can be seen on.
    /// nil for a picture with next to nothing in it, so that it never leaves a hole.
    static func made(_ c: CGImage, _ side: Int) -> CGImage? {
        guard let (box, filled) = solid(c), let cut = c.cropping(to: box), let x = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: side, height: side); x.interpolationQuality = .high
        x.addPath(CGPath(roundedRect: all, cornerWidth: CGFloat(side) * 0.225, cornerHeight: CGFloat(side) * 0.225, transform: nil)); x.clip()
        if filled > 0.88 { x.draw(cut, in: all) }
        else { x.setFillColor(isPale(cut) ? CGColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1) : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); x.fill(all); x.draw(cut, in: all.insetBy(dx: CGFloat(side) * 0.14, dy: CGFloat(side) * 0.14)) }
        return x.makeImage()
    }
    /// The square holding everything more than half opaque, so a soft shadow does not count, and how much of it is filled.
    static func solid(_ c: CGImage) -> (CGRect, Double)? {
        let w = c.width, h = c.height, all = CGRect(x: 0, y: 0, width: w, height: h)
        var a = [UInt8](repeating: 0, count: w * h)
        guard let x = CGContext(data: &a, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return nil }
        x.draw(c, in: all)
        var l = w, r = -1, t = h, b = -1, n = 0
        for y in 0..<h { for q in 0..<w where a[y * w + q] > 127 { l = min(l, q); r = max(r, q); t = min(t, y); b = max(b, y); n += 1 } }
        guard r > l, b > t else { return nil }
        let side = max(r - l, b - t) + 1; guard Double(n) > 0.02 * Double(side * side), side >= 8 else { return nil }
        return (CGRect(x: CGFloat(l + r + 1 - side) / 2, y: CGFloat(t + b + 1 - side) / 2, width: CGFloat(side), height: CGFloat(side)).integral.intersection(all), Double(n) / Double(side * side))
    }
    /// A white mark needs a dark ground, and a black one a light ground.
    private static func isPale(_ c: CGImage) -> Bool {
        var p = [UInt8](repeating: 0, count: 16 * 16 * 4)
        guard let x = CGContext(data: &p, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        x.draw(c, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        var light = 0.0, solid = 0.0; for i in stride(from: 0, to: p.count, by: 4) { light += 0.2126 * Double(p[i]) + 0.7152 * Double(p[i + 1]) + 0.0722 * Double(p[i + 2]); solid += Double(p[i + 3]) }
        return solid > 0 && light / solid > 0.8
    }
}
