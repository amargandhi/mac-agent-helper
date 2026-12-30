import CoreGraphics
import Foundation
import ImageIO

// Makes AppIcon.icns from an Icon Composer document, for places that show the older kind of icon.
// usage: swift Icon.swift <document.icon> <AppIcon.icns>
// Apple's own renderer draws the picture, so both kinds match. The system adds no margin or shadow to an .icns, so this does.
let document = CommandLine.arguments[1], output = URL(fileURLWithPath: CommandLine.arguments[2])
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
struct Failed: Error, CustomStringConvertible { let description: String }

func run(_ tool: String, _ arguments: [String]) throws -> String {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: tool); p.arguments = arguments; p.standardOutput = out
    try p.run(); let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw Failed(description: "\(tool) failed on \(document).") }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}
let composer = try run("/usr/bin/xcode-select", ["-p"]) + "/../Applications/Icon Composer.app/Contents/Executables/ictool"
guard FileManager.default.isExecutableFile(atPath: composer) else { throw Failed(description: "Icon Composer is missing. Use Xcode 26 or later, then try again.") }

/// The rounded tile, edge to edge.
func tile(_ side: Int) throws -> CGImage {
    let file = FileManager.default.temporaryDirectory.appending(path: "icon-\(getpid())-\(side).png"); defer { try? FileManager.default.removeItem(at: file) }
    _ = try run(composer, [document, "--export-image", "--output-file", file.path, "--platform", "macOS", "--rendition", "Default", "--width", "\(side)", "--height", "\(side)", "--scale", "1"])
    guard let source = CGImageSourceCreateWithData(try Data(contentsOf: file) as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failed(description: "Icon Composer drew nothing for \(document).") }
    return image
}
func draw(pixels: Int) throws -> Data {
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw CocoaError(.fileWriteUnknown) }
    let scale = CGFloat(pixels) / 1024, side = 824 * scale, body = CGRect(x: 100 * scale, y: 100 * scale, width: side, height: side)
    context.interpolationQuality = .high
    context.setShadow(offset: .init(width: 0, height: -10 * scale), blur: 28 * scale, color: CGColor(gray: 0, alpha: 0.3))
    context.draw(try tile(max(128, Int(side.rounded()))), in: body)   // the renderer drops detail below about 16 pixels
    let data = NSMutableData()
    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    return data as Data
}

do {
    let set = output.deletingPathExtension().appendingPathExtension("iconset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: set) }
    for size in [16, 32, 128, 256, 512] {
        try draw(pixels: size).write(to: set.appending(path: "icon_\(size)x\(size).png"))
        try draw(pixels: size * 2).write(to: set.appending(path: "icon_\(size)x\(size)@2x.png"))
    }
    _ = try run("/usr/bin/iconutil", ["--convert", "icns", "--output", output.path, set.path])
} catch { FileHandle.standardError.write(Data("\(error)\n".utf8)); exit(1) }
