import Foundation
import Darwin

/// Publishes files for explicit review; it never reads, moves, or deletes an export.
@MainActor
final class InboxFolderWatcher {
    let folder: URL
    private var source: DispatchSourceFileSystemObject?
    init(folder: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LocalFinanceApp/Inbox", isDirectory: true)) { self.folder = folder }
    func files() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]).filter { url in
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values.isRegularFile == true && values.isSymbolicLink != true && url.pathExtension.lowercased() == "csv"
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
    func start(onChange: @escaping @MainActor @Sendable () -> Void) throws {
        guard source == nil else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .main)
        watcher.setEventHandler { Task { @MainActor in onChange() } }
        watcher.setCancelHandler { close(descriptor) }
        source = watcher; watcher.resume(); onChange()
    }
    deinit { source?.cancel() }
}
