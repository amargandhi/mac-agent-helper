import Darwin
import Foundation

/// CatalogueStore replaces the file atomically, including when another Mac sends a change.
/// Watch the containing folder so the first save is seen too. Only the helper reads the contents.
@MainActor package final class CatalogueWatch {
    private let source: DispatchSourceFileSystemObject
    private let file: String
    private var inode: ino_t?

    package init?(socket: String, changed: @escaping @MainActor () -> Void) {
        let folder = Endpoint(socket: socket).home
        let fd = Darwin.open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        file = folder.appending(path: "catalogue.later.json").path
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        inode = identity()
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let next = self.identity()
                guard next != self.inode else { return }
                self.inode = next
                changed()
            }
        }
        source.resume()
    }

    private func identity() -> ino_t? {
        var info = stat()
        return lstat(file, &info) == 0 ? info.st_ino : nil
    }

    deinit { source.cancel() }
}
