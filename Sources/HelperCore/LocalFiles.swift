import Foundation

/// What the command and the screens may know of the helper's own files. They read here, so that no path of the helper is written down in them.
package enum LocalFiles {
    package static var folder: URL { Paths.base }
    package static var socket: String { Paths.socket.path }
    package static var facts: URL { Paths.facts }
    package static var guide: URL { Paths.base.appending(path: "guide.json") }

    /// The last picture the helper wrote down. A file that is not there and one that cannot be understood throw different errors.
    package static func snapshot(_ file: URL) throws -> FleetSnapshot { try Wire.decoder().decode(FleetSnapshot.self, from: Data(contentsOf: file)) }
    /// The small file beside the socket that says whether there is news.
    package static func signal(beside socket: String) -> IconSignal? {
        (try? Data(contentsOf: Paths.iconSignal(in: URL(filePath: socket).deletingLastPathComponent()))).flatMap { try? Wire.decoder().decode(IconSignal.self, from: $0) }
    }
    /// At most `most` bytes and one more, so that a longer file can be told. nil: it could not be read.
    package static func start(of file: URL, most: Int) -> Data? { (try? FileHandle(forReadingFrom: file)).flatMap { h in defer { try? h.close() }; return try? h.read(upToCount: most + 1) } }
}
