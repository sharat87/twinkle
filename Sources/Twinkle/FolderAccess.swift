import Foundation
import TwinkleCore

/// Keep the security scope alive while WebKit may still need sibling resources.
final class FolderAccess {
    private let folder: URL
    private static let name = "folder-access.json"

    private init?(_ folder: URL) {
        guard folder.startAccessingSecurityScopedResource() else { return nil }
        self.folder = folder
    }

    deinit { folder.stopAccessingSecurityScopedResource() }

    static func remember(_ folder: URL, in files: FileStore) throws {
        var bookmarks = try files.load([String: Data].self, from: name) ?? [:]
        bookmarks[folder.standardizedFileURL.path] = try folder.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil, relativeTo: nil)
        try files.save(bookmarks, to: name)
    }

    static func restore(for file: URL, in files: FileStore) -> FolderAccess? {
        guard let bookmarks = try? files.load([String: Data].self, from: name) else { return nil }
        var directory = file.standardizedFileURL.deletingLastPathComponent()
        while true {
            var stale = false
            if let data = bookmarks[directory.path],
               let folder = try? URL(resolvingBookmarkData: data,
                                     options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                     relativeTo: nil, bookmarkDataIsStale: &stale),
               folder.standardizedFileURL.path == directory.path,
               let access = FolderAccess(folder) {
                if stale { try? remember(folder, in: files) }
                return access
            }
            guard directory.pathComponents.count > 1 else { return nil }
            directory.deleteLastPathComponent()
        }
    }
}
