import AppKit
import Security
import TwinkleCore

/// File › Import from Chrome…: like the Safari import, from one Chrome
/// profile (asked for when there are several). Chrome encrypts its cookies
/// with a key it keeps in the login Keychain, "Chrome Safe Storage", so
/// macOS asks whether Twinkle may use it; without it, history and
/// bookmarks still come in.
@MainActor
enum ChromeImporter {
    static func run() {
        let profiles: [Chrome.Profile]
        do {
            profiles = try Chrome.profiles()
        } catch {
            if FileManager.default.fileExists(atPath: Chrome.folder.path) {
                Importing.askForAccess(browser: "Chrome", menuItem: "Import from Chrome…")
            } else {
                let alert = NSAlert()
                alert.messageText = "Chrome's data isn't there"
                alert.informativeText = "There's nothing at \(Chrome.folder.path)."
                alert.runModal()
            }
            return
        }

        let confirm = NSAlert()
        confirm.messageText = "Import from Chrome?"
        confirm.informativeText = """
        History, bookmarks and cookies are copied from Chrome into Twinkle. Cookies for sites that \
        always open in a container go into that container; the rest go into the first container. \
        Running it again adds anything new and doesn't duplicate.

        Chrome keeps the key to its cookies in your Keychain, so macOS will ask whether Twinkle \
        may use "Chrome Safe Storage". Allow is enough; Deny imports everything but the cookies.
        """
        confirm.addButton(withTitle: "Import")
        confirm.addButton(withTitle: "Cancel")
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26), pullsDown: false)
        if profiles.count > 1 {
            picker.addItems(withTitles: profiles.map(\.name))
            confirm.accessoryView = picker
        }
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        let profile = profiles[max(0, picker.indexOfSelectedItem)]

        var lines: [String] = []
        var blocked = false

        do {
            let pages = try Chrome.history(from: profile.historyFile)
            let count = try AppState.shared.importHistory(pages)
            lines.append("History: \(count) pages" + (count < pages.count ? " (older than \(Int(AppState.shared.settings.historyDays)) days left out)" : "") + ".")
        } catch Chrome.Failure.unreadable {
            blocked = true
        } catch {
            lines.append("History: \(error)")
        }

        do {
            let bookmarks = try Chrome.bookmarks(from: profile.bookmarksFile)
            let added = try AppState.shared.addBookmarks(bookmarks)
            lines.append("Bookmarks: \(added) new of \(bookmarks.count).")
        } catch Chrome.Failure.unreadable where !FileManager.default.fileExists(atPath: profile.bookmarksFile.path) {
            lines.append("Bookmarks: none.")
        } catch Chrome.Failure.unreadable {
            blocked = true
        } catch {
            lines.append("Bookmarks: \(error)")
        }

        var cookies: [BrowserCookie] = []
        var undecrypted = 0
        if let file = Chrome.cookieFile(of: profile) {
            do {
                let password = try Chrome.hasEncryptedCookies(file) ? keychainPassword() : nil
                (cookies, undecrypted) = try Chrome.cookies(from: file, password: password)
            } catch Chrome.Failure.unreadable {
                blocked = true
            } catch {
                lines.append("Cookies: \(error)")
            }
        }

        if blocked && lines.isEmpty && cookies.isEmpty {
            Importing.askForAccess(browser: "Chrome", menuItem: "Import from Chrome…")
            return
        }

        Task { @MainActor in
            if !cookies.isEmpty {
                Status.show("Importing \(cookies.count) cookies from Chrome…")
                lines.append(await Importing.importCookies(cookies))
                Status.show("Imported from Chrome.")
            }
            if undecrypted > 0 {
                lines.append("\(undecrypted) cookies weren't imported: they need Chrome's key from the Keychain.")
            }
            if blocked {
                lines.append("Some of Chrome's files couldn't be read: Twinkle needs Full Disk Access for all of them.")
            }
            let done = NSAlert()
            done.messageText = "Imported from Chrome (\(profile.name))"
            done.informativeText = lines.joined(separator: "\n")
                + "\n\nYou can now turn off Full Disk Access for Twinkle in System Settings."
            done.runModal()
        }
    }

    /// Chrome's cookie password, if macOS lets Twinkle have it.
    private static func keychainPassword() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Chrome Safe Storage",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }
}
