import AppKit
import TwinkleCore
import UniformTypeIdentifiers

/// History › Import Bookmarks… and Export Bookmarks…: the HTML bookmarks
/// file every browser reads and writes, for browsers there's no importer for.
@MainActor
enum BookmarkFiles {
    static func importFile() {
        let panel = NSOpenPanel()
        panel.message = "Choose a bookmarks file exported from another browser (HTML)."
        panel.allowedContentTypes = [.html]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let alert = NSAlert()
        do {
            let data = try Data(contentsOf: url)
            let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            let bookmarks = BookmarksHTML.parse(html)
            let added = try AppState.shared.addBookmarks(bookmarks)
            alert.messageText = "Imported bookmarks"
            alert.informativeText = bookmarks.isEmpty
                ? "There were no web bookmarks in \(url.lastPathComponent)."
                : "\(added) new of \(bookmarks.count) in \(url.lastPathComponent)."
        } catch {
            alert.messageText = "Couldn't import bookmarks"
            alert.informativeText = error.localizedDescription
        }
        alert.runModal()
    }

    static func exportFile() {
        let panel = NSSavePanel()
        panel.message = "Other browsers can import this file."
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = "Twinkle Bookmarks.html"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let bookmarks = AppState.shared.bookmarkList
            try Data(BookmarksHTML.render(bookmarks).utf8).write(to: url, options: .atomic)
            Status.show("Exported \(bookmarks.count) bookmarks to \(url.lastPathComponent)")
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }
}
