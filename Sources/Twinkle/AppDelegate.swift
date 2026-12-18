import AppKit
import TwinkleCore
import WebKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    private var controllers: [BrowserWindowController] = []
    /// Links opened from other apps before the window exists.
    private var pendingURLs: [URL] = []
    private var terminating = false
    /// Most recent last, for Reopen Closed Window. Only while Twinkle runs:
    /// closing the last window quits it.
    private var closedWindows: [ClosedWindow] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = AppState.shared
        Task { await AppState.shared.removeOrphanedStores() }
        Blocker.shared.start()
        Recorder.shared.prune()
        NSApp.mainMenu = MainMenu.build(app: self)
        NotificationCenter.default.addObserver(forName: .containersChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MainMenu.rebuildContainerMenus() }
        }

        let sessions = (try? AppState.shared.files.load(WindowSessions.self, from: AppState.sessionFile))
            ?? WindowSessions(windows: [Session(tabs: [], selected: 0)])
        let restored = sessions.windows.isEmpty ? [Session(tabs: [], selected: 0)] : sessions.windows
        Debug.install { [weak self] in self?.activeController }
        Task {
            var previous: BrowserWindowController?
            for session in restored {
                let controller = makeWindow(session: session, restoreFrame: controllers.isEmpty)
                controller.showWindow(nil)
                position(controller, after: previous)
                previous = controller
            }
            let selected = min(max(sessions.selected, 0), controllers.count - 1)
            controllers[selected].showWindow(nil)
            for url in pendingURLs { activeController?.open(url) }
            pendingURLs = []
            NSApp.activate()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let controller = activeController else {
            pendingURLs.append(contentsOf: urls)
            return
        }
        for url in urls { controller.open(url) }
        controller.showWindow(nil)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Picks up hand edits to settings.json.
        AppState.shared.reload()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        terminating = true
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        saveSessions()
        Recorder.shared.flush()
        if restarting { relaunch() }
    }

    private var restarting = false

    /// Quits as usual, then opens the app at the same path, which after
    /// `./build.sh` is the new build, with the same `--profile`. Set only
    /// once quitting is certain, in applicationWillTerminate, so a cancelled
    /// quit never leaves a relaunch waiting.
    @objc func restart(_ sender: Any?) {
        restarting = true
        NSApp.terminate(nil)
        restarting = false
    }

    /// Opens a new instance, which takes over from this one once it's gone
    /// (see `Relaunch`).
    private func relaunch() {
        Relaunch.prepare(profile: AppState.shared.profile)
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        let done = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in done.signal() }
        _ = done.wait(timeout: .now() + 5)
    }

    // MARK: Menu actions

    @objc func newWindow(_ sender: Any?) {
        let controller = makeWindow(session: Session(tabs: [], selected: 0), restoreFrame: false)
        controller.showWindow(nil)
        position(controller, after: controllers.dropLast().last)
        NSApp.activate()
        saveSessions()
    }

    /// Brings back the most recently closed window, its tabs in their
    /// containers with their back/forward lists, where it was.
    @objc func reopenClosedWindow(_ sender: Any?) {
        guard var closed = closedWindows.popLast() else { return }
        // A closed temporary container's data is gone; a new one stands in.
        var replacements: [UUID: UUID] = [:]
        for id in closed.temporaryContainers where AppState.shared.container(id) == nil {
            replacements[id] = AppState.shared.newTemporaryContainer().id
        }
        for i in closed.session.tabs.indices {
            if let id = closed.session.tabs[i].container, let new = replacements[id] {
                closed.session.tabs[i].container = new
            }
        }
        let controller = makeWindow(session: closed.session, restoreFrame: false, histories: closed.histories)
        if let frame = closed.frame { controller.window?.setFrame(frame, display: false) }
        controller.showWindow(nil)
        NSApp.activate()
        saveSessions()
    }

    @objc func moveTabToNewWindow(_ sender: Any?) {
        guard let source = activeController, let tab = source.takeCurrentTab() else { return }
        let destination = makeWindow(session: Session(tabs: [], selected: 0), restoreFrame: false)
        destination.adopt(tab)
        destination.showWindow(nil)
        position(destination, after: controllers.dropLast().last ?? source)
        NSApp.activate()
        saveSessions()
    }

    @objc func moveTabToWindow(_ sender: NSMenuItem) {
        guard let destination = sender.representedObject as? BrowserWindowController,
              let source = activeController, let tab = source.takeCurrentTab() else { return }
        destination.adopt(tab)
        destination.showWindow(nil)
        NSApp.activate()
        saveSessions()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === MainMenu.tabs {
            fillTabsMenu(menu)
            return
        }
        if menu === MainMenu.tabHistory {
            fillTabHistoryMenu(menu)
            return
        }
        guard menu === MainMenu.moveTabToWindow else { return }
        menu.removeAllItems()
        let source = activeController
        let destinations = controllers.filter { $0 !== source }
        if destinations.isEmpty {
            menu.addItem(withTitle: "No Other Windows", action: nil, keyEquivalent: "")
            return
        }
        for (index, controller) in destinations.enumerated() {
            let title = controller.window?.title ?? "Window \(index + 1)"
            let item = NSMenuItem(title: "\(index + 1)  \(title)",
                                  action: #selector(moveTabToWindow(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = controller
            menu.addItem(item)
        }
    }

    /// Tabs: one item per tab in the front window, top to bottom, with a
    /// check on the one showing.
    private func fillTabsMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let controller = activeController, !controller.tabs.isEmpty else {
            menu.addItem(withTitle: "No Tabs", action: nil, keyEquivalent: "")
            return
        }
        for tab in controller.tabs {
            let item = NSMenuItem(title: tab.title, action: #selector(showTab(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = tab
            // As in the tab list: a globe for pages without a favicon.
            item.image = (tab.icon ?? TabCell.placeholder).map { icon in
                let small = icon.copy() as! NSImage
                small.size = NSSize(width: 16, height: 16)
                return small
            }
            // macOS 27 hides menu item images unless asked to show them.
            if #available(macOS 27, *) { item.preferredImageVisibility = .visible }
            if tab === controller.current { item.state = .on }
            menu.addItem(item)
        }
    }

    @objc func showTab(_ sender: NSMenuItem) {
        guard let tab = sender.representedObject as? Tab,
              let controller = controllers.first(where: { $0.tabs.contains { $0 === tab } }),
              let index = controller.tabs.firstIndex(where: { $0 === tab }) else { return }
        controller.select(index)
        controller.showWindow(nil)
        NSApp.activate()
    }

    /// History › Tab History: the current tab's back/forward list, forward
    /// pages (furthest first), the current page (checked), and back pages
    /// (nearest first), matching Show Tab History (⌘E).
    private func fillTabHistoryMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let tab = activeController?.current,
              let list = tab.backForwardList,
              let current = list.currentItem else {
            menu.addItem(withTitle: "No Tab History", action: nil, keyEquivalent: "")
            return
        }
        let entries = list.forwardList.reversed() + [current] + list.backList.reversed()
        for entry in entries {
            let address = AddressSuggestions.display(entry.url.absoluteString)
            let title = (entry.title ?? "").isEmpty ? address : entry.title!
            let item = NSMenuItem(title: title, action: #selector(goToTabHistoryItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry
            item.toolTip = entry.url.absoluteString
            item.image = (Favicons.shared.cached(for: entry.url, container: tab.containerID) ?? TabCell.placeholder).map { icon in
                let small = icon.copy() as! NSImage
                small.size = NSSize(width: 16, height: 16)
                return small
            }
            if #available(macOS 27, *) { item.preferredImageVisibility = .visible }
            if entry === current, tab.errorView == nil { item.state = .on }
            menu.addItem(item)
        }
    }

    @objc func goToTabHistoryItem(_ sender: NSMenuItem) {
        guard let entry = sender.representedObject as? WKBackForwardListItem,
              let controller = activeController else { return }
        controller.goToHistoryItem(entry)
        controller.showWindow(nil)
        NSApp.activate()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(moveTabToNewWindow(_:)), #selector(moveTabToWindow(_:)):
            return activeController?.current != nil
        case #selector(reopenClosedWindow(_:)):
            return !closedWindows.isEmpty
        default:
            return true
        }
    }

    @objc func starRepo(_ sender: Any?) {
        let url = URL(string: "https://github.com/sharat87/twinkle")!
        activeController?.open(url)
        activeController?.showWindow(nil)
        NSApp.activate()
    }

    @objc func openSettings(_ sender: Any?) {
        edit(AppState.shared.files.url(AppState.settingsFile))
    }

    @objc func openBookmarks(_ sender: Any?) {
        let files = AppState.shared.files
        if files.modificationDate(Bookmark.file) == nil {
            try? files.save([Bookmark](), to: Bookmark.file)
        }
        edit(files.url(Bookmark.file))
    }

    @objc func openCustomFilters(_ sender: Any?) {
        edit(Blocker.shared.customFile)
    }

    @objc func openDataFolder(_ sender: Any?) {
        NSWorkspace.shared.open(AppState.shared.files.directory)
    }

    @objc func importFromSafari(_ sender: Any?) {
        SafariImporter.run()
    }

    @objc func importFromChrome(_ sender: Any?) {
        ChromeImporter.run()
    }

    @objc func importBookmarks(_ sender: Any?) {
        BookmarkFiles.importFile()
    }

    @objc func exportBookmarks(_ sender: Any?) {
        BookmarkFiles.exportFile()
    }

    @objc func clearHistory(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Clear all history?"
        alert.informativeText = "Every page in history.sqlite is forgotten. Open tabs stay open."
        alert.addButton(withTitle: "Clear History")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        AppState.shared.clearHistory()
        Status.show("History cleared.")
    }

    /// What agents did, in a tab of its own (Recorder).
    @objc func showRecordings(_ sender: Any?) {
        guard let controller = activeController else { return }
        controller.openTab(url: RecordingPages.home, container: AppState.shared.recordingsContainer.id, exempt: true)
        controller.showWindow(nil)
        NSApp.activate()
    }

    @objc func openDownloads(_ sender: Any?) {
        NSWorkspace.shared.open(AppState.shared.downloadsDirectory)
    }

    @objc func reloadFilterLists(_ sender: Any?) {
        Task {
            await Blocker.shared.rebuild()
            Status.show("Filter lists reloaded.")
        }
    }

    @objc func downloadFilterLists(_ sender: Any?) {
        Status.show("Downloading filter lists…", sticky: true)
        Task { await Blocker.shared.refresh(force: true) }
    }

    /// Opens a file in the app the user picked for its type, or TextEdit.
    private func edit(_ file: URL) {
        let workspace = NSWorkspace.shared
        if workspace.urlForApplication(toOpen: file) != nil {
            workspace.open(file)
        } else {
            let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
            workspace.open([file], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private var activeController: BrowserWindowController? {
        if let key = NSApp.keyWindow?.windowController as? BrowserWindowController { return key }
        return NSApp.orderedWindows.lazy.compactMap { $0.windowController as? BrowserWindowController }.first
            ?? controllers.first
    }

    private func makeWindow(session: Session, restoreFrame: Bool,
                            histories: [UUID: Data] = [:]) -> BrowserWindowController {
        let controller = BrowserWindowController(restoreFrame: restoreFrame)
        controller.sessionDidChange = { [weak self] in self?.saveSessions() }
        controller.willClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            guard !terminating else { return }
            let remaining = controllers.filter { $0 !== controller }
            if !remaining.isEmpty {
                let closed = controller.closedWindowState()
                if !closed.session.tabs.isEmpty {
                    closedWindows.append(closed)
                    if closedWindows.count > 20 { closedWindows.removeFirst() }
                }
                controllers = remaining
                controller.prepareToClose()
            }
            saveSessions()
        }
        controller.restoreSession(session, histories: histories)
        controllers.append(controller)
        return controller
    }

    private func position(_ controller: BrowserWindowController, after previous: BrowserWindowController?) {
        guard let previous = previous?.window, let window = controller.window else { return }
        var frame = window.frame
        frame.origin.x = previous.frame.minX + 28
        frame.origin.y = previous.frame.maxY - frame.height - 28
        window.setFrame(frame, display: false)
    }

    private func saveSessions() {
        guard !controllers.isEmpty else { return }
        let selected = activeController.flatMap { active in controllers.firstIndex { $0 === active } } ?? 0
        let sessions = controllers.map { $0.sessionState() }
        try? AppState.shared.files.save(WindowSessions(windows: sessions, selected: selected), to: AppState.sessionFile)
        let saved = sessions.flatMap(\.tabs).map(\.id)
        BrowserWindowController.removeOrphanedHistories(keeping: Set(saved))
    }
}
