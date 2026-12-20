import Darwin
import Foundation

/// Watches one file or folder for changes made by other processes.
///
/// Opens the path with `O_EVTONLY`: an event-only descriptor that reads nothing and does not keep
/// a removable volume from unmounting. Events arrive on the main queue. Callers should debounce and
/// then re-create the watcher, because a replaced (atomically saved) item has a new identity.
@MainActor
final class FileSystemWatcher {
    private let source: any DispatchSourceFileSystemObject

    static let allEvents: DispatchSource.FileSystemEvent = [.write, .extend, .attrib, .delete, .rename, .link, .revoke]

    init?(url: URL, events: DispatchSource.FileSystemEvent = allEvents, handler: @escaping @MainActor () -> Void) {
        let fd = open(url.path(percentEncoded: false), O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: events,
            queue: .main
        )
        source.setEventHandler {
            MainActor.assumeIsolated { handler() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    func cancel() {
        source.cancel()
    }

    deinit {
        source.cancel()
    }
}
