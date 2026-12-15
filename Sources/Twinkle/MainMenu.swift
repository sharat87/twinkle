import AppKit

/// The menu bar. Items with no target go down the responder chain to the
/// window controller.
@MainActor
enum MainMenu {
    static let newTabInContainer = NSMenu(title: "New Tab in Container")
    static let reopenInContainer = NSMenu(title: "Reopen Tab in Container")
    static let copyCookies = NSMenu(title: "Copy Site Cookies to Container")
    static let assignSite = NSMenu(title: "Always Open This Site In")
    static let moveTabToWindow = NSMenu(title: "Move Tab to Window")
    /// Filled by the window controller (its delegate) each time it opens.
    static let recentlyClosed = NSMenu(title: "Recently Closed")
    /// The front tab's back/forward list: filled by the app delegate each time
    /// it opens (or is read through accessibility, as Alfred's menu bar search
    /// does), so pages in the tab's history can be jumped to by name.
    static let tabHistory = NSMenu(title: "Tab History")
    /// The front window's tabs, as in its tab list: filled by the app
    /// delegate each time it opens (or is read through accessibility, as
    /// Alfred's menu bar search does), so each tab can be found by name.
    static let tabs = NSMenu(title: "Tabs")

    static func build(app: AppDelegate) -> NSMenu {
        let main = NSMenu()

        main.addItem(submenu("Twinkle", [
            item("About Twinkle", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            item("Star the Repo on GitHub", #selector(AppDelegate.starRepo(_:)), target: app),
            .separator(),
            item("Settings…", #selector(AppDelegate.openSettings(_:)), ",", target: app),
            item("Edit Custom Filters…", #selector(AppDelegate.openCustomFilters(_:)), target: app),
            item("Show Twinkle Folder", #selector(AppDelegate.openDataFolder(_:)), target: app),
            .separator(),
            item("Hide Twinkle", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Restart Twinkle", #selector(AppDelegate.restart(_:)), target: app),
            item("Quit Twinkle", #selector(NSApplication.terminate(_:)), "q"),
        ]))

        let newInContainer = NSMenuItem(title: "New Tab in Container", action: nil, keyEquivalent: "")
        newInContainer.submenu = newTabInContainer
        main.addItem(submenu("File", [
            item("New Window", #selector(AppDelegate.newWindow(_:)), "n", target: app),
            item("New Tab", #selector(BrowserWindowController.newTab(_:)), "t"),
            newInContainer,
            item("New Temporary Container Tab", #selector(BrowserWindowController.newTemporaryTab(_:)), "t", [.command, .option]),
            item("New Container…", #selector(BrowserWindowController.newContainer(_:))),
            item("Open Location…", #selector(BrowserWindowController.focusAddress(_:)), "l"),
            .separator(),
            item("Duplicate Tab", #selector(BrowserWindowController.duplicateCurrentTab(_:)), "d", [.command, .shift]),
            item("Reopen Closed Tab", #selector(BrowserWindowController.reopenClosedTab(_:)), "t", [.command, .shift]),
            item("Reopen Closed Window", #selector(AppDelegate.reopenClosedWindow(_:)), "n", [.command, .shift], target: app),
            item("Close Tab", #selector(BrowserWindowController.closeCurrentTab(_:)), "w"),
            item("Close Other Tabs", #selector(BrowserWindowController.closeOtherTabs(_:)), "w", [.command, .option]),
            item("Close Tabs Below", #selector(BrowserWindowController.closeTabsBelow(_:))),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift]),
            .separator(),
            item("Import from Safari…", #selector(AppDelegate.importFromSafari(_:)), "", target: app),
            item("Import from Chrome…", #selector(AppDelegate.importFromChrome(_:)), "", target: app),
            .separator(),
            item("Share…", #selector(BrowserWindowController.sharePage(_:))),
            item("Show QR Code", #selector(BrowserWindowController.showQRCode(_:))),
            item("Print…", #selector(BrowserWindowController.printPage(_:)), "p"),
        ]))

        main.addItem(submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift]),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Copy Page Address", #selector(BrowserWindowController.copyAddress(_:)), "c", [.command, .shift]),
            item("Copy Markdown Link", #selector(BrowserWindowController.copyMarkdownLink(_:)), "c", [.command, .option, .shift]),
            .separator(),
            item("Find…", #selector(BrowserWindowController.showFind(_:)), "f"),
            item("Find Next", #selector(BrowserWindowController.findNext(_:)), "g"),
            item("Find Previous", #selector(BrowserWindowController.findPrevious(_:)), "g", [.command, .shift]),
            .separator(),
            submenu("Spelling and Grammar", [
                item("Show Spelling and Grammar", #selector(NSText.showGuessPanel(_:)), ":"),
                item("Check Document Now", #selector(NSText.checkSpelling(_:)), ";"),
                .separator(),
                item("Check Spelling While Typing", #selector(NSTextView.toggleContinuousSpellChecking(_:))),
                item("Check Grammar With Spelling", #selector(NSTextView.toggleGrammarChecking(_:))),
                item("Correct Spelling Automatically", #selector(NSTextView.toggleAutomaticSpellingCorrection(_:))),
            ]),
        ]))

        main.addItem(submenu("View", [
            item("Reload Page", #selector(BrowserWindowController.reloadPage(_:)), "r"),
            item("Reload from Origin", #selector(BrowserWindowController.reloadFromOrigin(_:)), "r", [.command, .shift]),
            item("Stop", #selector(BrowserWindowController.stopLoading(_:)), "."),
            .separator(),
            item("Zoom In", #selector(BrowserWindowController.zoomIn(_:)), "+"),
            hidden(item("Zoom In", #selector(BrowserWindowController.zoomIn(_:)), "=")),
            item("Zoom Out", #selector(BrowserWindowController.zoomOut(_:)), "-"),
            item("Actual Size", #selector(BrowserWindowController.actualSize(_:)), "0"),
            .separator(),
            item("Show/Hide Tab List", #selector(BrowserWindowController.toggleTabList(_:)), "s", [.command, .control]),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]))

        tabHistory.delegate = app
        let tabHistoryItem = NSMenuItem(title: "Tab History", action: nil, keyEquivalent: "")
        tabHistoryItem.submenu = tabHistory
        main.addItem(submenu("History", [
            item("Back", #selector(BrowserWindowController.goBack(_:)), "["),
            item("Forward", #selector(BrowserWindowController.goForward(_:)), "]"),
            item("Show Tab History", #selector(BrowserWindowController.showTabHistory(_:)), "e"),
            tabHistoryItem,
            item("Follow Link…", #selector(BrowserWindowController.followLink(_:)), "i"),
            item("Focus First Field", #selector(BrowserWindowController.focusFirstField(_:)), "i", [.command, .shift]),
            .separator(),
            recentlyClosedItem(),
            .separator(),
            item("Bookmark This Page", #selector(BrowserWindowController.bookmarkPage(_:)), "d"),
            item("Edit Bookmarks…", #selector(AppDelegate.openBookmarks(_:)), target: app),
            item("Import Bookmarks…", #selector(AppDelegate.importBookmarks(_:)), target: app),
            item("Export Bookmarks…", #selector(AppDelegate.exportBookmarks(_:)), target: app),
            .separator(),
            item("Clear History…", #selector(AppDelegate.clearHistory(_:)), target: app),
        ]))

        let reopen = NSMenuItem(title: "Reopen Tab in Container", action: nil, keyEquivalent: "")
        reopen.submenu = reopenInContainer
        let assign = NSMenuItem(title: "Always Open This Site In", action: nil, keyEquivalent: "")
        assign.submenu = assignSite
        let copyCookiesItem = NSMenuItem(title: "Copy Site Cookies to Container", action: nil, keyEquivalent: "")
        copyCookiesItem.submenu = copyCookies
        let camera = NSMenuItem(title: "Camera", action: nil, keyEquivalent: "")
        camera.submenu = CaptureDeviceMenu.camera.menu
        let microphone = NSMenuItem(title: "Microphone", action: nil, keyEquivalent: "")
        microphone.submenu = CaptureDeviceMenu.microphone.menu
        main.addItem(submenu("Tools", [
            reopen,
            assign,
            .separator(),
            copyCookiesItem,
            item("Sites with Data in This Container", #selector(BrowserWindowController.showSitesWithData(_:))),
            item("Clear Cookies and Data for This Site", #selector(BrowserWindowController.clearSiteData(_:)), "\u{8}", [.command, .option, .shift]),
            .separator(),
            item("Turn Off Ad Blocking for This Site", #selector(BrowserWindowController.toggleBlockingForSite(_:))),
            item("Open Blocked Pop-up", #selector(BrowserWindowController.openBlockedPopup(_:))),
            item("Allow Pop-ups for This Site", #selector(BrowserWindowController.togglePopupsForSite(_:))),
            .separator(),
            item("Allow Camera for This Site", #selector(BrowserWindowController.toggleCameraForSite(_:))),
            item("Allow Microphone for This Site", #selector(BrowserWindowController.toggleMicrophoneForSite(_:))),
            camera,
            microphone,
            .separator(),
            item("Agent Recordings", #selector(AppDelegate.showRecordings(_:)), target: app),
            .separator(),
            item("Reload Filter Lists", #selector(AppDelegate.reloadFilterLists(_:)), target: app),
            item("Download Filter Lists Now", #selector(AppDelegate.downloadFilterLists(_:)), target: app),
            .separator(),
            item("Show Downloads Folder", #selector(AppDelegate.openDownloads(_:)), "j", [.command, .option], target: app),
        ]))

        tabs.delegate = app
        let tabsItem = NSMenuItem(title: "Tabs", action: nil, keyEquivalent: "")
        tabsItem.submenu = tabs
        main.addItem(tabsItem)

        moveTabToWindow.delegate = app
        let moveToWindow = NSMenuItem(title: "Move Tab to Window", action: nil, keyEquivalent: "")
        moveToWindow.submenu = moveTabToWindow
        var tabItems: [NSMenuItem] = [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Move Tab to New Window", #selector(AppDelegate.moveTabToNewWindow(_:)), target: app),
            moveToWindow,
            .separator(),
            item("Show Next Tab", #selector(BrowserWindowController.nextTab(_:)), "]", [.command, .shift]),
            item("Show Previous Tab", #selector(BrowserWindowController.previousTab(_:)), "[", [.command, .shift]),
            item("Show Recently Used Tab", #selector(BrowserWindowController.showRecentTab(_:)), "\t", [.control]),
            item("Move Tab Up", #selector(BrowserWindowController.moveTabUp(_:)), "\u{F700}", [.command, .shift]),
            item("Move Tab Down", #selector(BrowserWindowController.moveTabDown(_:)), "\u{F701}", [.command, .shift]),
            .separator(),
        ]
        for n in 1...9 {
            let i = item(n == 9 ? "Last Tab" : "Tab \(n)", #selector(BrowserWindowController.selectTabByNumber(_:)), String(n))
            i.tag = n
            tabItems.append(i)
        }
        let window = submenu("Window", tabItems)
        main.addItem(window)
        NSApp.windowsMenu = window.submenu

        // Empty, for macOS's own search (⌘?): type part of a command's name
        // and it points at the item in its menu, shortcut and all.
        let help = submenu("Help", [])
        main.addItem(help)
        NSApp.helpMenu = help.submenu

        rebuildContainerMenus()
        return main
    }

    /// Called at launch and whenever the containers in settings.json change, so the ⌃⌘1–9
    /// shortcuts always match the file.
    static func rebuildContainerMenus() {
        ContainerMenus.fill(newTabInContainer, action: #selector(BrowserWindowController.newTabInContainer(_:)),
                            target: nil, shortcuts: true, temporary: true)
        ContainerMenus.fill(reopenInContainer, action: #selector(BrowserWindowController.reopenInContainer(_:)),
                            target: nil, shortcuts: false, temporary: true)
        ContainerMenus.fill(copyCookies, action: #selector(BrowserWindowController.copySiteCookies(_:)),
                            target: nil, shortcuts: false)
        ContainerMenus.fill(assignSite, action: #selector(BrowserWindowController.assignSite(_:)),
                            target: nil, shortcuts: false, any: true)
    }

    private static func recentlyClosedItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Recently Closed", action: nil, keyEquivalent: "")
        item.submenu = recentlyClosed
        return item
    }

    /// A second shortcut for the item above it: hidden, but its key works.
    private static func hidden(_ item: NSMenuItem) -> NSMenuItem {
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
        return item
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target
        return item
    }
}
