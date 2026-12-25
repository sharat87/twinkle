import AppKit
import TwinkleCore
import WebKit

extension NSPasteboard.PasteboardType {
    static let twinkleTab = NSPasteboard.PasteboardType("dev.twinkle.tab-row")
}

/// Twinkle's one text size, used for every piece of its own UI.
enum UI {
    static let textSize: CGFloat = 18
    static let font = NSFont.systemFont(ofSize: textSize)
}

private final class LinkHoverBox: NSView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}

/// The window: the address row and the page on the left, the tab list down
/// the right, full height. No toolbar: the address row is an ordinary view
/// level with the traffic lights, so AppKit's toolbar styling never touches it.
@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate, TabHost,
    NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSSearchFieldDelegate,
    NSMenuDelegate, NSMenuItemValidation {

    static let tabRowHeight: CGFloat = 42

    private(set) var tabs: [Tab] = []
    private var selected = -1
    private var closedTabs: [(tab: SavedTab, temporary: Bool, history: Data?)] = []
    private var unloadTimer: Timer?

    private let split = NSSplitViewController()
    private var tabListItem: NSSplitViewItem!
    private let table = TabTableView()
    private let statusButton = NSButton(title: "", target: nil, action: nil)
    private let statusIcon = NSImageView()
    private let statusCancel = NSButton()
    let addressField = NSTextField()
    private let securityIcon = NSImageView()
    /// "Not Secure", before the address of a page that came over plain HTTP.
    private let notSecureLabel = NSTextField(labelWithString: "Not Secure")
    private let badge = NSTextField(labelWithString: "")
    private let badgeBox = NSView()
    private let statusBadge = NSTextField(labelWithString: "")
    private let statusBadgeBox = NSView()
    private let addressRow = NSStackView()
    /// Set by alignAddressRow(): the row level with the traffic lights, and
    /// the page below it.
    private var addressRowCenter: NSLayoutConstraint!
    private var addressRowLeading: NSLayoutConstraint!
    private var pageTop: NSLayoutConstraint!
    private let progressBar = NSView()
    /// The address of the link under the pointer, bottom left of the page.
    private let linkLabel = NSTextField(labelWithString: "")
    private let linkBox = LinkHoverBox()
    private var progressWidth: NSLayoutConstraint!
    private var findBarHeight: NSLayoutConstraint!
    private let findBar = NSStackView()
    private let findField = NSSearchField()
    private let findResult = NSTextField(labelWithString: "")
    private let findMarkers = FindMarkersView()
    private var findMarkersQuery = ""
    private var findMarkersNavID = 0
    private var findMarkersGen = 0
    private let pageArea = NSView()
    private lazy var suggestions = makeSuggestions()

    private var statusFile: URL?
    /// The status line is "Error in Twinkle" (Exceptions).
    private var statusIsException = false
    private var statusCancelAction: (() -> Void)?
    private var statusTimer: Timer?
    private var saveTimer: Timer?
    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var syncingSelection = false
    /// Counts tabs coming to the front, for `Tab.selectedAt`.
    private var selectionCount = 0
    /// While ⌃ is held after ⌃Tab: the tabs, most recently used first, and
    /// which one ⌃Tab has got to.
    private var switcher: (order: [Tab], position: Int)?
    private let switcherPanel = TabSwitcherPanel()
    /// The mouse button whose press the switcher took, so its release is
    /// kept from the page too, and whether that press was on a tab.
    private var switcherPress: (button: Int, onTab: Bool)?
    var sessionDidChange: (() -> Void)?
    var willClose: (() -> Void)?

    var current: Tab? { tabs.indices.contains(selected) ? tabs[selected] : nil }

    init(restoreFrame: Bool = true) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // An empty toolbar, only so the title bar is tall enough for the
        // address row, with the traffic lights centred in it.
        window.toolbar = NSToolbar(identifier: "TwinkleToolbar")
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
        window.minSize = NSSize(width: 520, height: 320)
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        MainMenu.recentlyClosed.delegate = self

        // The page on the left, the tab list on the right.
        let content = NSViewController()
        content.view = makeContent()
        let tabList = NSViewController()
        tabList.view = makeSidebar()
        tabListItem = NSSplitViewItem(viewController: tabList)
        tabListItem.minimumThickness = 170
        tabListItem.maximumThickness = 420
        tabListItem.canCollapse = true
        // Resizing the window resizes the page, not the tab list.
        tabListItem.holdingPriority = NSLayoutConstraint.Priority(260)
        split.addSplitViewItem(NSSplitViewItem(viewController: content))
        split.addSplitViewItem(tabListItem)
        split.splitView.dividerStyle = .thin
        split.splitView.autosaveName = AppState.shared.defaultsName("TwinkleTabList")
        window.contentViewController = split

        let frameName = AppState.shared.defaultsName("TwinkleWindow")
        if !restoreFrame || !window.setFrameUsingName(frameName) {
            window.setContentSize(NSSize(width: 1280, height: 820))
            window.center()
        }
        if restoreFrame { window.setFrameAutosaveName(frameName) }
        alignAddressRow()

        let center = NotificationCenter.default
        center.addObserver(forName: .status, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.showStatus(note.userInfo ?? [:]) }
        }
        center.addObserver(forName: .exceptionsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateExceptionStatus() }
        }
        updateExceptionStatus()
        for name in [Notification.Name.containersChanged, .settingsChanged] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.table.reloadData()
                    self?.syncTableSelection()
                    self?.updateChrome()
                    self?.tabs.forEach { $0.stopDisallowedCapture() }
                }
            }
        }
        // An open menu (from the menu bar, say) swallows the letting go of ⌃
        // that ends the switcher.
        center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishSwitcher(commit: true) }
        }
        installKeyMonitor()
        unloadTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.unloadIdleTabs() }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Building the window

    private func makeSidebar() -> NSView {
        let root = SidebarView(frame: NSRect(x: 0, y: 0, width: 240, height: 800))

        let column = NSTableColumn(identifier: .init("tab"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .sourceList
        table.backgroundColor = .clear
        table.rowHeight = Self.tabRowHeight
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        var draggedTypes: [NSPasteboard.PasteboardType] = [
            .twinkleTab, .fileURL, .URL, .string, .png, .tiff, .html, .rtf, .pdf,
        ]
        draggedTypes.append(contentsOf: NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        table.registerForDraggedTypes(draggedTypes)
        table.onMiddleClick = { [weak self] row in self?.closeTab(at: row) }
        table.onMouseDown = { [weak self] row in self?.select(row) }
        table.onEmptyClick = { [weak self] in self?.focusPage() }
        table.onDragHoverSelect = { [weak self] row in
            guard let self, row != self.selected else { return }
            self.select(row)
        }
        root.onMouseDown = { [weak self] in self?.focusPage() }
        table.draggingDestinationFeedbackStyle = .gap
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        statusButton.isBordered = false
        statusButton.alignment = .left
        statusButton.lineBreakMode = .byTruncatingMiddle
        statusButton.font = UI.font
        statusButton.contentTintColor = .secondaryLabelColor
        statusButton.target = self
        statusButton.action = #selector(revealStatusFile(_:))
        statusButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        statusIcon.imageScaling = .scaleProportionallyDown
        statusIcon.isHidden = true
        statusIcon.contentTintColor = .secondaryLabelColor
        statusCancel.bezelStyle = .accessoryBar
        statusCancel.isBordered = false
        statusCancel.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Cancel download")
        statusCancel.contentTintColor = .secondaryLabelColor
        statusCancel.target = self
        statusCancel.action = #selector(cancelStatusAction(_:))
        statusCancel.toolTip = "Cancel download"
        statusCancel.isHidden = true

        for v in [scroll, statusIcon, statusButton, statusCancel] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: statusButton.topAnchor, constant: -6),
            statusIcon.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            statusIcon.centerYAnchor.constraint(equalTo: statusButton.centerYAnchor),
            statusIcon.widthAnchor.constraint(equalToConstant: 18),
            statusIcon.heightAnchor.constraint(equalToConstant: 18),
            statusButton.leadingAnchor.constraint(equalTo: statusIcon.trailingAnchor, constant: 6),
            statusButton.trailingAnchor.constraint(equalTo: statusCancel.leadingAnchor, constant: -6),
            statusButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
            statusCancel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            statusCancel.centerYAnchor.constraint(equalTo: statusButton.centerYAnchor),
            statusCancel.widthAnchor.constraint(equalToConstant: 22),
            statusCancel.heightAnchor.constraint(equalToConstant: 22),
        ])
        return root
    }

    private func makeContent() -> NSView {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1050, height: 800))

        // A standard bezeled field: AppKit draws its text in the same place
        // whether or not it's being edited.
        addressField.placeholderString = "Search or enter address"
        addressField.isBezeled = true
        addressField.bezelStyle = .roundedBezel
        addressField.font = NSFont(name: "Monaco", size: UI.textSize - 2) ?? .monospacedSystemFont(ofSize: UI.textSize - 2, weight: .regular)
        addressField.lineBreakMode = .byTruncatingTail
        // Scrolls rather than wraps, so it's one line. Not usesSingleLineMode:
        // that draws the text 3 points higher when not being edited.
        addressField.cell?.isScrollable = true
        addressField.target = self
        addressField.action = #selector(addressEntered(_:))
        addressField.delegate = self

        badge.font = .systemFont(ofSize: UI.textSize, weight: .medium)
        badge.textColor = .white
        badge.translatesAutoresizingMaskIntoConstraints = false
        badgeBox.wantsLayer = true
        badgeBox.layer?.cornerRadius = 7
        badgeBox.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: badgeBox.leadingAnchor, constant: 7),
            badge.trailingAnchor.constraint(equalTo: badgeBox.trailingAnchor, constant: -7),
            badge.centerYAnchor.constraint(equalTo: badgeBox.centerYAnchor),
            badgeBox.heightAnchor.constraint(equalToConstant: 26),
            badgeBox.widthAnchor.constraint(greaterThanOrEqualToConstant: 4),
        ])
        badgeBox.isHidden = true

        securityIcon.imageScaling = .scaleProportionallyDown
        securityIcon.translatesAutoresizingMaskIntoConstraints = false
        securityIcon.setContentHuggingPriority(.required, for: .horizontal)
        securityIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
        securityIcon.isHidden = true
        NSLayoutConstraint.activate([
            securityIcon.widthAnchor.constraint(equalToConstant: 16),
            securityIcon.heightAnchor.constraint(equalToConstant: 16),
        ])

        notSecureLabel.font = .systemFont(ofSize: UI.textSize - 2, weight: .medium)
        notSecureLabel.textColor = .systemRed
        notSecureLabel.toolTip = "Sent over plain HTTP: anyone on the network can see and change this page."
        notSecureLabel.isHidden = true

        // The response status, like `200 OK`, at the row's right end.
        statusBadge.font = NSFont(name: "Monaco", size: UI.textSize - 4) ?? .monospacedSystemFont(ofSize: UI.textSize - 4, weight: .regular)
        statusBadge.translatesAutoresizingMaskIntoConstraints = false
        statusBadgeBox.wantsLayer = true
        statusBadgeBox.layer?.cornerRadius = 6
        statusBadgeBox.layer?.borderWidth = 1
        statusBadgeBox.addSubview(statusBadge)
        NSLayoutConstraint.activate([
            statusBadge.leadingAnchor.constraint(equalTo: statusBadgeBox.leadingAnchor, constant: 6),
            statusBadge.trailingAnchor.constraint(equalTo: statusBadgeBox.trailingAnchor, constant: -6),
            statusBadge.centerYAnchor.constraint(equalTo: statusBadgeBox.centerYAnchor),
        ])
        statusBadgeBox.isHidden = true

        for v in [badgeBox, securityIcon, notSecureLabel, addressField, statusBadgeBox] { addressRow.addArrangedSubview(v) }
        statusBadgeBox.heightAnchor.constraint(equalTo: addressField.heightAnchor).isActive = true
        addressRow.orientation = .horizontal
        addressRow.spacing = 8
        addressRow.alignment = .centerY
        addressRow.detachesHiddenViews = true
        for v in [badgeBox, securityIcon, notSecureLabel, statusBadgeBox] {
            v.setContentHuggingPriority(.required, for: .horizontal)
            v.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        addressField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        addressField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        findField.placeholderString = "Find on page"
        findField.font = UI.font
        findField.delegate = self
        findField.target = self
        findField.action = #selector(findFieldEntered(_:))
        findField.sendsSearchStringImmediately = false
        findField.sendsWholeSearchString = true
        findField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        findField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        findResult.textColor = .secondaryLabelColor
        findResult.font = UI.font
        findResult.isHidden = true
        findResult.setContentHuggingPriority(.required, for: .horizontal)
        findResult.setContentCompressionResistancePriority(.required, for: .horizontal)
        let done = NSButton(title: "Done", target: self, action: #selector(hideFind(_:)))
        done.bezelStyle = .rounded
        done.font = UI.font
        done.setContentHuggingPriority(.required, for: .horizontal)
        done.setContentCompressionResistancePriority(.required, for: .horizontal)
        findBar.orientation = .horizontal
        findBar.spacing = 8
        findBar.detachesHiddenViews = true
        findBar.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
        findBar.addArrangedSubview(findField)
        findBar.addArrangedSubview(findResult)
        findBar.addArrangedSubview(done)
        findBar.isHidden = true

        for v in [addressRow, findBar, pageArea] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        findBarHeight = findBar.heightAnchor.constraint(equalToConstant: 0)

        progressBar.wantsLayer = true
        progressBar.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.isHidden = true
        root.addSubview(progressBar)
        progressWidth = progressBar.widthAnchor.constraint(equalToConstant: 0)

        linkLabel.font = NSFont(name: "Monaco", size: 12) ?? .monospacedSystemFont(ofSize: 12, weight: .regular)
        linkLabel.lineBreakMode = .byTruncatingMiddle
        linkLabel.textColor = .labelColor
        linkLabel.translatesAutoresizingMaskIntoConstraints = false
        linkLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        linkBox.wantsLayer = true
        linkBox.updateColors()
        linkBox.layer?.borderWidth = 1
        linkBox.layer?.cornerRadius = 5
        linkBox.layer?.maskedCorners = [.layerMaxXMaxYCorner]  // top right; the others sit on the page's edges
        linkBox.isHidden = true
        linkBox.translatesAutoresizingMaskIntoConstraints = false
        linkBox.addSubview(linkLabel)
        root.addSubview(linkBox)

        findMarkers.translatesAutoresizingMaskIntoConstraints = false
        findMarkers.isHidden = true
        root.addSubview(findMarkers)

        addressRowCenter = addressRow.centerYAnchor.constraint(equalTo: root.topAnchor, constant: 20)
        addressRowLeading = addressRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 80)
        pageTop = findBar.topAnchor.constraint(equalTo: root.topAnchor, constant: 40)
        NSLayoutConstraint.activate([
            addressRowCenter,
            addressRowLeading,
            addressRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            pageTop,
            findBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            findBarHeight,
            pageArea.topAnchor.constraint(equalTo: findBar.bottomAnchor),
            pageArea.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            pageArea.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            pageArea.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            progressBar.topAnchor.constraint(equalTo: findBar.topAnchor),
            progressBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 2),
            progressWidth,
            linkBox.leadingAnchor.constraint(equalTo: pageArea.leadingAnchor, constant: -1),
            linkBox.bottomAnchor.constraint(equalTo: pageArea.bottomAnchor, constant: 1),
            linkBox.widthAnchor.constraint(lessThanOrEqualTo: pageArea.widthAnchor, multiplier: 0.6),
            linkLabel.leadingAnchor.constraint(equalTo: linkBox.leadingAnchor, constant: 8),
            linkLabel.trailingAnchor.constraint(equalTo: linkBox.trailingAnchor, constant: -8),
            linkLabel.topAnchor.constraint(equalTo: linkBox.topAnchor, constant: 4),
            linkLabel.bottomAnchor.constraint(equalTo: linkBox.bottomAnchor, constant: -4),
            findMarkers.topAnchor.constraint(equalTo: pageArea.topAnchor),
            findMarkers.bottomAnchor.constraint(equalTo: pageArea.bottomAnchor),
            findMarkers.trailingAnchor.constraint(equalTo: pageArea.trailingAnchor),
            findMarkers.widthAnchor.constraint(equalToConstant: FindMarkersView.trackWidth),
        ])
        return root
    }

    /// Puts the address row level with the traffic lights and just after
    /// them, and the page below it. Reads where macOS put the
    /// buttons, so it follows any title bar height or text size. In full
    /// screen the buttons live elsewhere; the row then sits at the top.
    private func alignAddressRow() {
        guard let window, addressRowCenter != nil else { return }
        addressRow.layoutSubtreeIfNeeded()
        let rowHeight = max(addressRow.fittingSize.height, addressField.fittingSize.height)
        var center = rowHeight / 2 + 6
        var leading: CGFloat = 10
        if let close = window.standardWindowButton(.closeButton),
           let zoom = window.standardWindowButton(.zoomButton),
           close.window === window, !close.isHiddenOrHasHiddenAncestor {
            let c = close.convert(close.bounds, to: nil)
            center = max(center, window.frame.height - c.midY)
            leading = zoom.convert(zoom.bounds, to: nil).maxX + 12
        }
        let top = (center + rowHeight / 2 + 6).rounded()
        if addressRowCenter.constant != center.rounded() { addressRowCenter.constant = center.rounded() }
        if addressRowLeading.constant != leading.rounded() { addressRowLeading.constant = leading.rounded() }
        if pageTop.constant != top { pageTop.constant = top }
    }

    // MARK: Tabs

    /// Opens a tab. A site assigned to a container opens in that container,
    /// unless `exempt` (the tab is going where you put it yourself).
    @discardableResult
    func openTab(url: URL?, container: UUID, at index: Int? = nil, select: Bool = true, title: String = "",
                 exempt: Bool = false, history: Data? = nil) -> Tab {
        var container = container
        var exemptSite: String?
        if let assignment = AppState.shared.assignment(forHost: url?.host()), assignment.container.id != container {
            if exempt { exemptSite = assignment.site } else { container = assignment.container.id }
        }
        let tab = Tab(url: url, title: title, container: container, host: self, history: history)
        tab.exemptSite = exemptSite
        let at = min(index ?? tabs.count, tabs.count)
        tabs.insert(tab, at: at)
        if at <= selected { selected += 1 }
        table.reloadData()
        if select { self.select(at) } else { syncTableSelection() }
        scheduleSave()
        return tab
    }

    func select(_ index: Int) {
        guard tabs.indices.contains(index) else { return }
        let tab = tabs[index]
        let changed = index != selected || pageArea.subviews.first !== tab.displayView
        if changed { current?.markActive() }
        if switcher == nil {
            selectionCount += 1
            tab.selectedAt = selectionCount
        }
        selected = index
        if changed {
            showLink(nil)
            clearFindMarkers()
            _ = tab.viewForDisplay()
            display(tab)
            tabs.forEach { $0.holdCapture() }
        }
        syncTableSelection()
        updateChrome()
        scheduleSave()
        if tab.isBlank && !tab.isPopup {
            focusAddress(nil)
        } else {
            focusPage()
        }
    }

    private func display(_ tab: Tab) {
        pageArea.subviews.forEach { $0.removeFromSuperview() }
        guard let view = tab.displayView else { return }
        view.frame = pageArea.bounds
        view.autoresizingMask = [.width, .height]
        pageArea.addSubview(view)
    }

    private func focusPage() {
        guard let tab = current, !tab.isBlank, let responder = tab.pageResponder else { return }
        window?.makeFirstResponder(responder)
    }

    func closeTab(at index: Int) {
        closeTabs(at: IndexSet(integer: index))
    }

    /// Closes several tabs at once, letting pages with `beforeunload` handlers
    /// ask first. Tabs that can close right away go together; any waiting on
    /// `beforeunload` close in `tabWantsClose(_:)` if allowed.
    func closeTabs(at indices: IndexSet) {
        let indices = indices.filteredIndexSet { tabs.indices.contains($0) }
        guard !indices.isEmpty else { return }
        var immediate = IndexSet()
        for i in indices where tabs[i].tryClose() {
            immediate.insert(i)
        }
        if !immediate.isEmpty { closeTabsNow(at: immediate) }
    }

    /// Tears down tabs immediately; each can come back with Reopen Closed Tab.
    /// If the front tab goes, the tab that opened it takes its place if it's
    /// still open, or else the one above the closed ones.
    private func closeTabsNow(at indices: IndexSet) {
        let indices = indices.filteredIndexSet { tabs.indices.contains($0) }
        guard let first = indices.first else { return }
        let closing = indices.map { tabs[$0] }
        let frontOpener = indices.contains(selected) ? tabs[selected].opener : nil
        for tab in closing {
            let temporary = AppState.shared.isTemporary(tab.containerID)
            if let saved = tab.saved {
                closedTabs.append((saved, temporary, tab.history))
                if closedTabs.count > 50 { closedTabs.removeFirst() }
            }
            tab.close()
        }
        for index in indices.reversed() { tabs.remove(at: index) }
        for id in Set(closing.map(\.containerID))
        where AppState.shared.isTemporary(id) && !containerIsOpenInAnyWindow(id) {
            AppState.shared.releaseTemporary(id)
        }

        if tabs.isEmpty {
            selected = -1
            // Not a temporary container that went with it.
            let container = AppState.shared.container(closing.last?.containerID) ?? AppState.shared.defaultContainer
            openTab(url: nil, container: container.id)
            return
        }
        let next: Int
        if indices.contains(selected) {
            next = frontOpener.flatMap(index(of:)) ?? max(first - 1, 0)
        } else {
            next = selected - indices.count(in: 0..<max(selected, 0))
        }
        selected = -1
        table.reloadData()
        select(next)
    }

    private func index(of tab: Tab) -> Int? {
        tabs.firstIndex { $0 === tab }
    }

    private func syncTableSelection() {
        syncingSelection = true
        defer { syncingSelection = false }
        if tabs.indices.contains(selected) {
            table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
            table.scrollRowToVisible(selected)
        } else {
            table.deselectAll(nil)
        }
    }

    private func updateSecurityIndicator(for tab: Tab) {
        notSecureLabel.isHidden = !tab.isNotSecure
        if tab.hasTLSError {
            securityIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill",
                                         accessibilityDescription: "TLS certificate error")
            securityIcon.contentTintColor = .systemRed
            securityIcon.toolTip = tab.tlsErrorMessage ?? "TLS certificate error"
            securityIcon.isHidden = false
        } else if tab.hasMixedContent {
            securityIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill",
                                         accessibilityDescription: "Mixed content")
            securityIcon.contentTintColor = .systemOrange
            securityIcon.toolTip = "Page includes insecure content"
            securityIcon.isHidden = false
        } else if tab.isHTTPS {
            securityIcon.image = NSImage(systemSymbolName: "lock.fill",
                                         accessibilityDescription: "HTTPS")
            securityIcon.contentTintColor = .systemGreen
            securityIcon.toolTip = "HTTPS"
            securityIcon.isHidden = false
        } else {
            securityIcon.isHidden = true
            securityIcon.toolTip = nil
        }
    }

    /// The address field, security indicator, container badge, status,
    /// progress bar and window title.
    private func updateChrome(editing: Bool? = nil) {
        guard let tab = current else { return }
        let editing = editing ?? (addressField.currentEditor() != nil)
        if !editing {
            addressField.stringValue = tab.url?.absoluteString ?? ""
        }
        updateSecurityIndicator(for: tab)
        updateStatusBadge(for: tab)
        if let container = AppState.shared.container(tab.containerID) {
            badge.stringValue = container.name
            badgeBox.layer?.backgroundColor = NSColor(hex: container.color).cgColor
            badgeBox.isHidden = false
        } else {
            badgeBox.isHidden = true
        }
        if tab.isLoading {
            progressBar.isHidden = false
            progressWidth.constant = max(0.05, tab.progress) * pageArea.bounds.width
        } else {
            progressBar.isHidden = true
        }
        window?.title = WindowTitle.make(title: tab.pageTitle, url: tab.url)
    }

    private func updateStatusBadge(for tab: Tab) {
        guard let code = tab.statusCode else {
            statusBadgeBox.isHidden = true
            return
        }
        let color: NSColor = code >= 500 ? .systemRed : code >= 400 ? .systemOrange : .secondaryLabelColor
        statusBadge.stringValue = HTTPStatus.text(code)
        statusBadge.textColor = color
        statusBadgeBox.effectiveAppearance.performAsCurrentDrawingAppearance {
            statusBadgeBox.layer?.borderColor = color.withAlphaComponent(0.5).cgColor
        }
        statusBadgeBox.toolTip = "Response status of the page"
        statusBadgeBox.isHidden = false
    }

    // MARK: TabHost

    var pageSize: NSSize {
        pageArea.bounds.isEmpty ? NSSize(width: 1280, height: 800) : pageArea.bounds.size
    }

    func tabDidChange(_ tab: Tab) {
        guard let row = index(of: tab) else { return }
        table.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
        refreshContainerIndicators()
        if row == selected {
            if pageArea.subviews.first !== tab.displayView,
               tab.errorView != nil || pageArea.subviews.first is ErrorView {
                showLink(nil)
                display(tab)
                if addressField.currentEditor() == nil { focusPage() }
            }
            if !findMarkersQuery.isEmpty && tab.navigationID != findMarkersNavID {
                clearFindMarkers()
            }
            updateChrome()
        }
        scheduleSave()
    }

    func tab(_ tab: Tab, hoversLink url: URL?) {
        if tab === current { showLink(url) }
    }

    private func showLink(_ url: URL?) {
        linkLabel.stringValue = url?.absoluteString ?? ""
        linkBox.isHidden = url == nil
    }

    func tab(_ tab: Tab, open url: URL, inBackground: Bool) {
        // Whatever the page offers: a link, a frame, a hint.
        guard Address.mayOpenFromPage(url) else { return }
        let at = (index(of: tab) ?? tabs.count - 1) + 1
        openTab(url: url, container: tab.containerID, at: at, select: !inBackground).opener = tab
    }

    func tab(_ opener: Tab, popupWith configuration: WKWebViewConfiguration) -> WKWebView? {
        let tab = Tab(popupConfiguration: configuration, container: opener.containerID, host: self)
        tab.opener = opener
        let at = (index(of: opener) ?? tabs.count - 1) + 1
        tabs.insert(tab, at: at)
        if at <= selected { selected += 1 }
        table.reloadData()
        select(at)
        return tab.webView
    }

    /// A page closing itself (window.close()), or `_tryClose` succeeding:
    /// back to the tab that opened it.
    func tabWantsClose(_ tab: Tab) {
        if let i = index(of: tab) { closeTabsNow(at: IndexSet(integer: i)) }
    }

    func tabNeedsAttention(_ tab: Tab) {
        guard let i = index(of: tab), i != selected, current?.hasBeforeUnloadDialog != true else { return }
        select(i)
    }

    /// A fresh tab is replaced by one in the right container; a tab with a
    /// page keeps it, and the site opens in a new tab beside it.
    func tab(_ tab: Tab, open url: URL, inAssigned container: UUID) {
        guard let i = index(of: tab) else { return }
        let fresh = tab.webView?.backForwardList.currentItem == nil
        let front = i == selected
        let new = openTab(url: url, container: container, at: i + 1, select: front)
        if fresh {
            new.externalURL = tab.externalURL
            new.opener = tab.opener
            closeTabsNow(at: IndexSet(integer: i))
            if front { select(i) }
        }
    }

    func tab(_ tab: Tab, openIn container: UUID) {
        if let i = index(of: tab) { reopen(at: i, in: container) }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { tabs.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = TabRowView()
        configureRowView(rowView, at: row)
        return rowView
    }

    private func configureRowView(_ rowView: TabRowView, at row: Int) {
        guard tabs.indices.contains(row) else {
            rowView.containerColor = nil
            rowView.continuesAbove = false
            rowView.continuesBelow = false
            return
        }
        let containerID = tabs[row].containerID
        let color = AppState.shared.container(containerID).map { NSColor(hex: $0.color) }
        rowView.containerColor = color
        rowView.continuesAbove = color != nil && row > 0 && tabs[row - 1].containerID == containerID
        rowView.continuesBelow = color != nil && row + 1 < tabs.count && tabs[row + 1].containerID == containerID
    }

    private func refreshContainerIndicators() {
        table.enumerateAvailableRowViews { rowView, row in
            if let tabRow = rowView as? TabRowView {
                configureRowView(tabRow, at: row)
            }
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: TabCell.identifier, owner: nil) as? TabCell ?? TabCell()
        cell.show(tabs[row])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncingSelection else { return }
        let row = table.selectedRow
        if row >= 0, row != selected { select(row) }
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard tabs.indices.contains(row) else { return nil }
        let item = NSPasteboardItem()
        item.setString(tabs[row].id.uuidString, forType: .twinkleTab)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard let id = draggedTabID(info) else { return [] }
        guard tabs.contains(where: { $0.id == id }) || controller(containing: id) != nil else { return [] }
        if op == .on { tableView.setDropRow(row, dropOperation: .above) }
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let id = draggedTabID(info) else { return false }
        if let from = tabs.firstIndex(where: { $0.id == id }) {
            return moveTab(from: from, to: from < row ? row - 1 : row)
        }
        guard let source = controller(containing: id), source !== self,
              let tab = source.detachTab(with: id) else { return false }
        adopt(tab, at: row)
        return true
    }

    private func draggedTabID(_ info: NSDraggingInfo) -> UUID? {
        info.draggingPasteboard.pasteboardItems?.first?
            .string(forType: .twinkleTab)
            .flatMap(UUID.init(uuidString:))
    }

    private func controller(containing id: UUID) -> BrowserWindowController? {
        NSApp.windows.compactMap { $0.windowController as? BrowserWindowController }
            .first { controller in controller.tabs.contains { $0.id == id } }
    }

    private func containerIsOpenInAnyWindow(_ id: UUID) -> Bool {
        NSApp.windows.compactMap { $0.windowController as? BrowserWindowController }
            .contains { controller in controller.tabs.contains { $0.containerID == id } }
    }

    private func detachTab(with id: UUID) -> Tab? {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
        let tab = tabs.remove(at: index)
        tab.displayView?.removeFromSuperview()
        if tabs.isEmpty {
            selected = -1
            openTab(url: nil, container: tab.containerID)
        } else {
            selected = -1
            table.reloadData()
            select(min(index, tabs.count - 1))
        }
        scheduleSave()
        return tab
    }

    func takeCurrentTab() -> Tab? {
        guard tabs.indices.contains(selected) else { return nil }
        return detachTab(with: tabs[selected].id)
    }

    func adopt(_ tab: Tab, at index: Int? = nil) {
        if tabs.count == 1, let blank = current, blank.isBlank, !blank.isPopup {
            blank.close()
            tabs.removeAll()
            selected = -1
        }
        tab.host = self
        let at = min(index ?? tabs.count, tabs.count)
        tabs.insert(tab, at: at)
        if at <= selected { selected += 1 }
        table.reloadData()
        select(at)
        scheduleSave()
    }

    /// Moves a tab in the list, keeping the same tab in front.
    @discardableResult
    func moveTab(from: Int, to: Int) -> Bool {
        guard tabs.indices.contains(from), tabs.indices.contains(to), to != from else { return false }
        let front = current
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: to)
        selected = front.flatMap(index(of:)) ?? selected
        table.reloadData()
        syncTableSelection()
        table.scrollRowToVisible(to)
        scheduleSave()
        return true
    }

    /// History › Recently Closed, newest first, each with its container's colour.
    private func fillRecentlyClosed(_ menu: NSMenu) {
        menu.removeAllItems()
        for (index, closed) in closedTabs.enumerated().reversed().prefix(20) {
            let url = URL(string: closed.tab.url)
            var title = closed.tab.title.isEmpty ? (url?.host() ?? closed.tab.url) : closed.tab.title
            if title.count > 60 { title = String(title.prefix(59)) + "…" }
            let item = NSMenuItem(title: title, action: #selector(reopenRecentlyClosed(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.toolTip = closed.tab.url
            if let container = AppState.shared.container(closed.tab.container), !closed.temporary {
                item.image = .dot(NSColor(hex: container.color))
            } else if closed.temporary {
                item.image = .dot(NSColor(hex: "#8E8E93"))
            }
            menu.addItem(item)
        }
        if menu.items.isEmpty {
            let none = NSMenuItem(title: "No Closed Tabs", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
    }

    /// The tab list's right-click menu.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === MainMenu.recentlyClosed {
            fillRecentlyClosed(menu)
            return
        }
        guard menu === table.menu else { return }
        menu.removeAllItems()
        let row = table.clickedRow
        guard tabs.indices.contains(row) else { return }
        func item(_ title: String, _ action: Selector) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.tag = row
            return i
        }
        menu.addItem(item("Reload", #selector(reloadRow(_:))))
        menu.addItem(item("Duplicate", #selector(duplicateRow(_:))))
        menu.addItem(item("Copy Address", #selector(copyRowAddress(_:))))
        let move = NSMenuItem(title: "Reopen in Container", action: nil, keyEquivalent: "")
        move.submenu = ContainerMenus.make(action: #selector(reopenRowInContainer(_:)), target: self, tag: row,
                                            current: tabs[row].containerID, shortcuts: false, temporary: true)
        menu.addItem(move)
        if !tabs[row].isUnloaded, !tabs[row].isBlank, row != selected {
            menu.addItem(item("Unload Tab", #selector(unloadRow(_:))))
        }
        menu.addItem(.separator())
        menu.addItem(item("Close Tab", #selector(closeRow(_:))))
        if tabs.count > 1 { menu.addItem(item("Close Other Tabs", #selector(closeOtherRows(_:)))) }
        if row < tabs.count - 1 { menu.addItem(item("Close Tabs Below", #selector(closeRowsBelow(_:)))) }
    }

    @objc private func reloadRow(_ sender: NSMenuItem) {
        guard tabs.indices.contains(sender.tag) else { return }
        tabs[sender.tag].reload()
    }

    @objc private func duplicateRow(_ sender: NSMenuItem) {
        duplicateTab(at: sender.tag)
    }

    private func duplicateTab(at row: Int) {
        guard tabs.indices.contains(row) else { return }
        let tab = tabs[row]
        openTab(url: tab.url, container: tab.containerID, at: row + 1, title: tab.title, exempt: true)
    }

    @objc private func copyRowAddress(_ sender: NSMenuItem) {
        guard tabs.indices.contains(sender.tag), let url = tabs[sender.tag].url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    @objc private func reopenRowInContainer(_ sender: NSMenuItem) {
        reopen(at: sender.tag, in: ContainerMenus.choice(sender))
    }

    @objc private func unloadRow(_ sender: NSMenuItem) {
        guard tabs.indices.contains(sender.tag), sender.tag != selected else { return }
        tabs[sender.tag].unload()
    }

    @objc private func closeRow(_ sender: NSMenuItem) {
        closeTab(at: sender.tag)
    }

    @objc private func closeOtherRows(_ sender: NSMenuItem) {
        closeTabs(otherThan: sender.tag)
    }

    @objc private func closeRowsBelow(_ sender: NSMenuItem) {
        closeTabs(below: sender.tag)
    }

    private func closeTabs(otherThan row: Int) {
        guard tabs.indices.contains(row) else { return }
        var others = IndexSet(integersIn: tabs.indices)
        others.remove(row)
        // The kept tab comes to the front, so nothing else loads first.
        if row != selected { select(row) }
        closeTabs(at: others)
    }

    private func closeTabs(below row: Int) {
        guard tabs.indices.contains(row), row < tabs.count - 1 else { return }
        if selected > row { select(row) }
        closeTabs(at: IndexSet(integersIn: row + 1..<tabs.count))
    }

    /// A tab can't change cookie jars while open; it is replaced by a new tab
    /// in the other container at the same address, as Firefox does, or at
    /// the link another app opened it with if you haven't left that.
    private func reopen(at row: Int, in container: UUID?) {
        guard tabs.indices.contains(row), let container else { return }
        let tab = tabs[row]
        guard tab.containerID != container else { return }
        let wasSelected = row == selected
        let new = openTab(url: tab.externalURL ?? tab.url, container: container, at: row + 1, select: wasSelected,
                          title: tab.title, exempt: true)
        new.externalURL = tab.externalURL
        new.staysInContainer = true
        new.opener = tab.opener
        closeTabsNow(at: IndexSet(integer: row))
        if wasSelected { select(row) }
    }

    // MARK: Address field

    private func makeSuggestions() -> AddressSuggestions {
        let s = AddressSuggestions(field: addressField, anchor: addressField)
        s.tabs = { [unowned self] in tabs }
        s.current = { [unowned self] in current }
        s.open = { [unowned self] url, newTab in
            let bookmarked = AppState.shared.bookmarkContainer(for: url)
            if let container = bookmarked,
               newTab || current == nil || current?.containerID != container {
                // A bookmark that names its container opens there, whatever
                // the site's assignment says; in place of an empty tab.
                let replaced = newTab ? nil : current.flatMap { $0.url == nil ? index(of: $0) : nil }
                openTab(url: url, container: container, at: selected + 1, exempt: true)
                if let replaced { closeTabsNow(at: IndexSet(integer: replaced)); select(replaced) }
            } else if newTab || current == nil {
                openTab(url: url, container: currentContainer, at: selected + 1)
            } else if let tab = current {
                if bookmarked != nil, let assignment = AppState.shared.assignment(forHost: url.host()),
                   assignment.container.id != tab.containerID {
                    tab.exemptSite = assignment.site
                }
                tab.load(url)
                select(selected)
                window?.makeFirstResponder(tab.pageResponder)
            }
            updateChrome()
        }
        s.goTo = { [unowned self] item, newTab in
            guard let tab = current, let list = tab.backForwardList else { return }
            if newTab {
                let all = list.backList + (list.currentItem.map { [$0] } ?? []) + list.forwardList
                let index = all.firstIndex(of: item)
                let new = openTab(url: item.url, container: tab.containerID, at: selected + 1,
                                  title: item.title ?? "", exempt: true, history: tab.history)
                if let index, let newWebView = new.webView {
                    let newList = newWebView.backForwardList
                    let newAll = newList.backList + (newList.currentItem.map { [$0] } ?? []) + newList.forwardList
                    if newAll.indices.contains(index), newAll[index] != newList.currentItem {
                        newWebView.go(to: newAll[index])
                    }
                }
            } else {
                addressField.stringValue = item.url.absoluteString
                tab.go(to: item)
                window?.makeFirstResponder(tab.pageResponder)
            }
            updateChrome()
        }
        s.switchTo = { [unowned self] tab in
            addressField.stringValue = tab.url?.absoluteString ?? ""
            if let i = index(of: tab) { select(i) }
            window?.makeFirstResponder(current?.pageResponder)
            updateChrome()
        }
        return s
    }

    func debugType(_ text: String) {
        focusAddress(nil)
        guard let editor = addressField.currentEditor() as? NSTextView else { return }
        let start = Date()
        for ch in text { editor.insertText(String(ch), replacementRange: editor.selectedRange()) }
        debugTypeMs = Date().timeIntervalSince(start) * 1000 / Double(max(1, text.count))
    }
    private static var typeMs = 0.0
    var debugTypeMs: Double { get { Self.typeMs } set { Self.typeMs = newValue } }

    func debugKey(_ key: String) {
        switch key {
        case "ctrl-tab": return stepSwitcher(backwards: false)
        case "ctrl-shift-tab": return stepSwitcher(backwards: true)
        case "ctrl-up": return finishSwitcher(commit: true)
        default: break
        }
        guard let editor = addressField.currentEditor() as? NSTextView else { return }
        let selectors: [String: Selector] = [
            "down": #selector(NSResponder.moveDown(_:)), "up": #selector(NSResponder.moveUp(_:)),
            "enter": #selector(NSResponder.insertNewline(_:)), "tab": #selector(NSResponder.insertTab(_:)),
            "escape": #selector(NSResponder.cancelOperation(_:)), "delete": #selector(NSResponder.deleteBackward(_:)),
        ]
        if key == "cmd-enter" {
            _ = suggestions.handle(#selector(NSResponder.insertNewline(_:)), newTab: true)
        } else if let selector = selectors[key] {
            editor.doCommand(by: selector)
        }
    }

    func debugAddress() -> [String: Any] {
        let range = addressField.currentEditor()?.selectedRange ?? NSRange()
        return ["text": addressField.stringValue, "editing": addressField.currentEditor() != nil,
                "selection": [range.location, range.length], "msPerKey": debugTypeMs, "suggestions": suggestions.debugRows]
    }

    func debugSuggestionsView() -> NSView? { suggestions.isVisible ? suggestions.contentView : nil }

    func controlTextDidBeginEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === addressField else { return }
        suggestions.began()
    }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === addressField { suggestions.textChanged() }
        if (obj.object as? NSTextField) === findField, findField.stringValue.isEmpty {
            findResult.stringValue = ""
            findResult.isHidden = true
            clearFindMarkers()
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if (obj.object as? NSTextField) === addressField {
            suggestions.hide()
            updateChrome(editing: false)
        }
    }

    func windowDidResize(_ notification: Notification) {
        alignAddressRow()
        suggestions.reposition()
        refreshFindMarkersIfVisible()
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        alignAddressRow()
        refreshFindMarkersIfVisible()
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        alignAddressRow()
        refreshFindMarkersIfVisible()
    }

    func windowDidResignKey(_ notification: Notification) {
        finishSwitcher(commit: true)
        suggestions.hide()
    }

    @objc private func addressEntered(_ sender: NSTextField) {
        guard let url = Address.resolve(sender.stringValue) else { return }
        if let tab = current {
            tab.load(url)
            select(selected)
            window?.makeFirstResponder(tab.pageResponder)
        } else {
            openTab(url: url, container: AppState.shared.defaultContainer.id)
        }
        updateChrome()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if control === addressField, suggestions.handle(selector) { return true }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            if control === addressField {
                addressField.stringValue = current?.url?.absoluteString ?? ""
                if let responder = current?.pageResponder { window?.makeFirstResponder(responder) }
                updateChrome()
                return true
            }
            if control === findField {
                hideFind(nil)
                return true
            }
        }
        if control === findField, selector == #selector(NSResponder.insertNewline(_:)) {
            let backwards = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
            find(backwards: backwards)
            return true
        }
        return false
    }

    // MARK: Find

    @objc func showFind(_ sender: Any?) {
        findBar.isHidden = false
        findBarHeight.constant = 44
        window?.makeFirstResponder(findField)
        findField.currentEditor()?.selectAll(nil)
    }

    @objc func hideFind(_ sender: Any?) {
        findBar.isHidden = true
        findBarHeight.constant = 0
        findResult.stringValue = ""
        findResult.isHidden = true
        clearFindMarkers()
        if let responder = current?.pageResponder { window?.makeFirstResponder(responder) }
    }

    @objc private func findFieldEntered(_ sender: NSSearchField) {
        find(backwards: false)
    }

    @objc func findNext(_ sender: Any?) {
        if findBar.isHidden { showFind(nil) } else { find(backwards: false) }
    }

    @objc func findPrevious(_ sender: Any?) {
        if findBar.isHidden { showFind(nil) } else { find(backwards: true) }
    }

    private func find(backwards: Bool) {
        let text = findField.stringValue
        guard !text.isEmpty, let tab = current, let webView = tab.webView else {
            findResult.stringValue = ""
            findResult.isHidden = true
            clearFindMarkers()
            return
        }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.wraps = true
        config.caseSensitive = false
        webView.find(text, configuration: config) { [weak self] result in
            guard let self else { return }
            self.findResult.stringValue = result.matchFound ? "" : "Not found"
            self.findResult.isHidden = result.matchFound
            if result.matchFound {
                self.updateFindMarkers(for: text, in: tab)
            } else {
                self.clearFindMarkers()
            }
        }
    }

    private func clearFindMarkers() {
        findMarkersGen += 1
        findMarkersQuery = ""
        findMarkers.clear()
    }

    private func updateFindMarkers(for query: String, in tab: Tab) {
        guard let webView = tab.webView else { clearFindMarkers(); return }
        findMarkersGen += 1
        let gen = findMarkersGen
        findMarkersQuery = query
        findMarkersNavID = tab.navigationID
        FindMarkers.collect(query: query, in: webView) { [weak self] result in
            guard let self, gen == self.findMarkersGen,
                  self.current === tab, !self.findBar.isHidden else { return }
            self.findMarkers.update(matches: result.matches, active: result.active)
        }
    }

    private func refreshFindMarkersIfVisible() {
        guard !findBar.isHidden, !findMarkersQuery.isEmpty, let tab = current else { return }
        updateFindMarkers(for: findMarkersQuery, in: tab)
    }

    // MARK: Menu actions (reached through the responder chain)

    /// ⌃⌘S: shows or hides the tab list.
    @objc func toggleTabList(_ sender: Any?) {
        tabListItem.animator().isCollapsed.toggle()
    }

    /// The current tab's container, or the first one with no tab.
    private var currentContainer: UUID { current?.containerID ?? AppState.shared.defaultContainer.id }

    @objc func newTab(_ sender: Any?) {
        let state = AppState.shared
        openTab(url: nil, container: state.isRecordings(currentContainer) ? state.defaultContainer.id : currentContainer, at: selected + 1)
    }

    @objc func newTabInContainer(_ sender: NSMenuItem) {
        guard let container = ContainerMenus.choice(sender) else { return }
        openTab(url: nil, container: container, at: selected + 1)
    }

    @objc func newTemporaryTab(_ sender: Any?) {
        openTab(url: nil, container: AppState.shared.newTemporaryContainer().id, at: selected + 1)
    }

    @objc func reopenInContainer(_ sender: NSMenuItem) {
        reopen(at: selected, in: ContainerMenus.choice(sender))
    }

    /// Tools › Always Open This Site In: assigns the current site and moves
    /// the tab there.
    @objc func assignSite(_ sender: NSMenuItem) {
        guard let host = current?.url?.host() else { return }
        let site = Hosts.siteKey(host)
        if sender.representedObject as? String == ContainerMenus.anyChoice {
            AppState.shared.assign(host: host, toContainerNamed: nil)
            Status.show("\(site) opens in any container.")
            current?.exemptSite = nil
            return
        }
        guard let container = sender.representedObject as? UUID,
              let name = AppState.shared.container(container)?.name else { return }
        AppState.shared.assign(host: host, toContainerNamed: name)
        Status.show("\(site) will always open in \(name).")
        if container != current?.containerID {
            reopen(at: selected, in: container)
        } else {
            current?.exemptSite = nil
        }
    }

    @objc func duplicateCurrentTab(_ sender: Any?) {
        duplicateTab(at: selected)
    }

    @objc func closeCurrentTab(_ sender: Any?) {
        closeTab(at: selected)
    }

    @objc func closeOtherTabs(_ sender: Any?) {
        closeTabs(otherThan: selected)
    }

    @objc func closeTabsBelow(_ sender: Any?) {
        closeTabs(below: selected)
    }

    @objc func reopenClosedTab(_ sender: Any?) {
        reopenClosed(at: closedTabs.count - 1)
    }

    /// History › Recently Closed: the item's tag is its place in `closedTabs`.
    @objc func reopenRecentlyClosed(_ sender: NSMenuItem) {
        reopenClosed(at: sender.tag)
    }

    /// Brings a closed tab back in its own container, with its back/forward list.
    private func reopenClosed(at index: Int) {
        guard closedTabs.indices.contains(index) else { return }
        let (saved, temporary, history) = closedTabs.remove(at: index)
        guard let url = URL(string: saved.url) else { return }
        // A closed temporary container's data is gone; a new one stands in.
        var container = saved.container ?? AppState.shared.defaultContainer.id
        if temporary, AppState.shared.container(container) == nil {
            container = AppState.shared.newTemporaryContainer().id
        }
        openTab(url: url, container: container, at: selected + 1, title: saved.title, exempt: true, history: history)
    }

    /// A link from another app switches to a tab already showing it, like
    /// Safari, the current tab first; otherwise it opens in a new tab. A
    /// sign-in link asks for its container first, unless its site has one.
    /// Opens a link from another app (Alfred, say): in its bookmark's
    /// container if it's a bookmark that names one, else where its site is
    /// assigned. A tab already showing it (in that container) comes forward.
    func open(_ url: URL) {
        let bookmarked = AppState.shared.bookmarkContainer(for: url)
        if bookmarked == nil, Address.isSignIn(url), AppState.shared.containers.count > 1,
           AppState.shared.assignment(forHost: url.host()) == nil {
            return openExternal(url, asking: true)
        }
        let match = { (tab: Tab) in
            (bookmarked.map { tab.containerID == $0 } ?? true) && (tab.url.map { Address.samePage($0, url) } ?? false)
        }
        if let tab = current, match(tab) {
            select(selected)
        } else if let i = tabs.firstIndex(where: match) {
            select(i)
        } else {
            openExternal(url, asking: false, in: bookmarked)
        }
    }

    /// `bookmarked`: the container a bookmark puts it in, over the site's.
    private func openExternal(_ url: URL, asking: Bool, in bookmarked: UUID? = nil) {
        let tab = if let bookmarked {
            openTab(url: url, container: bookmarked, select: false, exempt: true)
        } else {
            openTab(url: url, container: AppState.shared.defaultContainer.id, select: false)
        }
        tab.externalURL = url
        tab.asksContainer = asking
        if let i = index(of: tab) { select(i) }
    }

    @objc func focusAddress(_ sender: Any?) {
        suggestions.prepare()
        if addressField.currentEditor() == nil || suggestions.inHistoryMode {
            suggestions.hide()
            let url = current?.url?.absoluteString ?? ""
            if let editor = addressField.currentEditor() {
                editor.string = url
            } else {
                addressField.stringValue = url
            }
        }
        window?.makeFirstResponder(addressField)
        addressField.currentEditor()?.selectAll(nil)
    }

    @objc func reloadPage(_ sender: Any?) {
        current?.reload()
    }

    @objc func reloadFromOrigin(_ sender: Any?) {
        current?.reload(fromOrigin: true)
    }

    @objc func stopLoading(_ sender: Any?) {
        current?.webView?.stopLoading()
    }

    @objc func goBack(_ sender: Any?) {
        current?.goBack()
    }

    @objc func goForward(_ sender: Any?) {
        current?.goForward()
    }

    /// The tab's back/forward list, under the address field.
    @objc func showTabHistory(_ sender: Any?) {
        guard let list = current?.backForwardList else { return }
        suggestions.prepare()
        if addressField.currentEditor() == nil {
            addressField.stringValue = ""
        }
        window?.makeFirstResponder(addressField)
        suggestions.showHistory(list, showingError: current?.errorView != nil)
    }

    /// Jumps the current tab to an entry in its back/forward list.
    func goToHistoryItem(_ item: WKBackForwardListItem) {
        guard let tab = current, let list = tab.backForwardList else { return }
        guard list.backList.contains(item) || list.forwardList.contains(item) || list.currentItem === item else { return }
        if list.currentItem !== item || tab.errorView != nil {
            addressField.stringValue = item.url.absoluteString
            tab.go(to: item)
        }
        window?.makeFirstResponder(tab.pageResponder)
        updateChrome()
    }

    @objc func zoomIn(_ sender: Any?) {
        guard let webView = current?.webView else { return }
        setZoom(Zoom.step(from: webView.pageZoom, in: true))
    }

    @objc func zoomOut(_ sender: Any?) {
        guard let webView = current?.webView else { return }
        setZoom(Zoom.step(from: webView.pageZoom, in: false))
    }

    @objc func actualSize(_ sender: Any?) {
        setZoom(1)
    }

    /// Zooms the page and remembers the level for its site, so the site's
    /// other open tabs follow and it opens at this zoom next time.
    /// Temporary containers zoom without leaving a trace in settings.json.
    private func setZoom(_ level: Double) {
        guard let tab = current, let webView = tab.webView else { return }
        webView.pageZoom = level
        refreshFindMarkersIfVisible()
        Status.show("Zoom \(Int((level * 100).rounded()))%")
        guard let host = webView.url?.host(), !AppState.shared.isTemporary(tab.containerID) else { return }
        AppState.shared.setZoom(level, forHost: host)
        for other in tabs where other !== tab {
            guard let view = other.webView, let h = view.url?.host() else { continue }
            view.pageZoom = AppState.shared.zoom(forHost: h)
        }
    }

    @objc func nextTab(_ sender: Any?) {
        guard !tabs.isEmpty else { return }
        select((selected + 1) % tabs.count)
    }

    @objc func previousTab(_ sender: Any?) {
        guard !tabs.isEmpty else { return }
        select((selected - 1 + tabs.count) % tabs.count)
    }

    /// The menu item for ⌃Tab: straight to the tab used before this one.
    /// The key itself is handled by the key monitor, which cycles.
    @objc func showRecentTab(_ sender: Any?) {
        let order = recentTabs()
        guard order.count > 1, let i = index(of: order[1]) else { return }
        select(i)
    }

    /// Every tab, the front one first, then the most recently used.
    private func recentTabs() -> [Tab] {
        let front = current
        return tabs.enumerated()
            .sorted { a, b in
                if (a.element === front) != (b.element === front) { return a.element === front }
                if a.element.selectedAt != b.element.selectedAt { return a.element.selectedAt > b.element.selectedAt }
                return a.offset < b.offset
            }
            .map(\.element)
    }

    /// ⌃Tab (⌃⇧Tab backwards) while ⌃ is held steps through the tabs in the
    /// order they were used, marking the candidate in a list beside the tab
    /// list (and in the tab list); letting go of ⌃ shows it.
    private func stepSwitcher(backwards: Bool) {
        var state = switcher ?? (recentTabs(), 0)
        guard state.order.count > 1 else { return }
        let n = state.order.count
        state.position = (state.position + (backwards ? n - 1 : 1)) % n
        switcher = state
        markSwitcherTab()
    }

    /// Marks the switcher's candidate in its list and in the tab list.
    private func markSwitcherTab() {
        guard let state = switcher else { return }
        if let i = index(of: state.order[state.position]) {
            syncingSelection = true
            table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
            table.scrollRowToVisible(i)
            syncingSelection = false
        }
        showSwitcherPanel()
    }

    private func showSwitcherPanel() {
        guard let state = switcher, let window else { return }
        // Beside the tab list, lined up with it; where it would be when it's hidden.
        guard let list = table.enclosingScrollView else { return }
        var frame = window.convertToScreen(list.convert(list.bounds, to: nil))
        let page = window.convertToScreen(pageArea.convert(pageArea.bounds, to: nil))
        var gap: CGFloat = 8
        if tabListItem.isCollapsed {
            frame = NSRect(x: page.maxX, y: page.minY, width: frame.width > 0 ? frame.width : 240, height: page.height - 4)
            gap = 12
        }
        // As wide as the page allows, whatever the tab list's width, so
        // titles that the tab list cuts short show whole here.
        let width = max(frame.width, frame.minX - gap - (page.minX + 12))
        switcherPanel.show(state.order, position: state.position, beside: frame, width: width, gap: gap, parent: window)
    }

    private func finishSwitcher(commit: Bool) {
        switcherPanel.hide()
        guard let state = switcher else { return }
        switcher = nil
        let start = state.order.first.flatMap(index(of:))
        let chosen = commit ? index(of: state.order[state.position]) : start
        if let chosen { select(chosen) } else { syncTableSelection() }
    }

    /// Clicks while the switcher is up, any button (⌃ makes a left click a
    /// right one): pressing a tab in the list marks it, releasing shows it.
    /// Clicks elsewhere in the window do nothing. They mustn't get through:
    /// a ⌃-click opens a context menu, which swallows the letting go of ⌃
    /// that ends the switcher. Returns whether the event was dealt with.
    private func switcherMouse(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            guard let press = switcherPress, press.button == event.buttonNumber else { return false }
            switcherPress = nil
            // ⌃ may have been let go mid-click, which showed the tab already.
            if press.onTab, switcher != nil, switcherPanel.row(at: event) != nil { finishSwitcher(commit: true) }
            return true
        default:
            switcherPress = nil
            guard switcher != nil else { return false }
            guard event.window === window || switcherPanel.owns(event) else {
                finishSwitcher(commit: true)
                return false
            }
            let row = switcherPanel.row(at: event)
            switcherPress = (event.buttonNumber, row != nil)
            if let row {
                switcher?.position = row
                markSwitcherTab()
            }
            return true
        }
    }

    func debugSwitcherPoint(ofRow row: Int) -> (window: Int, point: NSPoint)? { switcherPanel.debugPoint(ofRow: row) }

    func debugSwitcherView() -> NSView? { switcherPanel.isVisible ? switcherPanel.contentView : nil }

    /// The switcher's frame and first row, and the tab list's, in the
    /// window, while it's up.
    func debugSwitcherFrame() -> [String: String] {
        guard let panel = switcherPanel.contentView?.window, panel.parent != nil, let window,
              let row = switcherPanel.firstRowOnScreen, let list = table.enclosingScrollView else { return [:] }
        return ["panel": NSStringFromRect(window.convertFromScreen(panel.frame)),
                "panelFirstRow": NSStringFromRect(window.convertFromScreen(row)),
                "tabList": NSStringFromRect(list.convert(list.bounds, to: nil)),
                "tabListFirstRow": NSStringFromRect(table.convert(table.rect(ofRow: 0), to: nil))]
    }

    @objc func moveTabUp(_ sender: Any?) {
        moveTab(from: selected, to: selected - 1)
    }

    @objc func moveTabDown(_ sender: Any?) {
        moveTab(from: selected, to: selected + 1)
    }

    /// ⌘1–⌘8 pick that tab; ⌘9 the last one.
    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        guard !tabs.isEmpty else { return }
        select(sender.tag == 9 ? tabs.count - 1 : min(sender.tag - 1, tabs.count - 1))
    }

    @objc func copyAddress(_ sender: Any?) {
        guard let url = current?.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        Status.show("Copied \(url.absoluteString)")
    }

    /// Edit › Copy Markdown Link: `[title](address)`, for notes and chat.
    @objc func copyMarkdownLink(_ sender: Any?) {
        guard let tab = current, let url = tab.url else { return }
        let link = Markdown.link(title: tab.title, url: url)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
        Status.show("Copied \(link)")
    }

    @objc func printPage(_ sender: Any?) {
        current?.printPage()
    }

    @objc func bookmarkPage(_ sender: Any?) {
        guard let tab = current, let url = tab.url, !tab.isBlank else { return }
        let title = tab.title.isEmpty ? (url.host() ?? url.absoluteString) : tab.title
        do {
            let added = try AppState.shared.addBookmarks([Bookmark(title: title, url: url.absoluteString)])
            Status.show(added > 0 ? "Bookmarked \(title)" : "Already bookmarked")
        } catch {
            Status.show("Couldn't save bookmark: \(error.localizedDescription)")
        }
    }

    @objc func toggleBlockingForSite(_ sender: Any?) {
        guard let host = current?.url?.host()?.lowercased() else { return }
        let currentlyBlocks = AppState.shared.blocks(on: host)
        AppState.shared.setAdBlockingOff(currentlyBlocks, forHost: host)
        current?.letThroughHost = nil
        if let webView = current?.webView {
            Blocker.shared.tune(webView.configuration.userContentController, host: host)
        }
        current?.reload()
    }

    @objc func openBlockedPopup(_ sender: Any?) {
        guard let tab = current, let url = tab.takeBlockedPopupURL() else { return }
        self.tab(tab, open: url, inBackground: false)
    }

    @objc func togglePopupsForSite(_ sender: Any?) {
        guard let host = current?.url?.host()?.lowercased() else { return }
        let allow = !AppState.shared.allowsPopups(on: host)
        AppState.shared.setAllowPopups(allow, forHost: host)
        let site = Hosts.siteKey(host)
        Status.show(allow ? "Allowed pop-ups for \(site)." : "Blocked automatic pop-ups for \(site).")
    }

    @objc func toggleCameraForSite(_ sender: Any?) { toggleCapture(.camera) }
    @objc func toggleMicrophoneForSite(_ sender: Any?) { toggleCapture(.microphone) }

    private func toggleCapture(_ kind: CaptureKind) {
        guard let host = current?.url?.host()?.lowercased() else { return }
        let allow = !AppState.shared.domains.allows(kind, on: host)
        guard AppState.shared.setAllows(kind, allow, forHost: host) else { return }
        let site = Hosts.siteKey(host)
        guard allow else {
            Status.show("\(kind.title) blocked", detail: "\(site) can no longer use the \(kind.name).")
            return
        }
        Status.show("\(kind.title) allowed", detail: "\(site) may use the \(kind.name). Try again there, or reload the page.")
        // Have macOS ask now, not in the middle of joining a call.
        kind.requestSystemAccess { allowed in
            if !allowed {
                Status.show("\(kind.title) off in macOS", detail: "macOS isn't letting Twinkle use the \(kind.name): see System Settings › Privacy & Security › \(kind.title).")
            }
        }
    }

    @objc func newContainer(_ sender: Any?) {
        Dialogs.askForName(title: "New Container", placeholder: "Name, like Work or Banking", in: window) { [weak self] name in
            guard let self, let name, let container = AppState.shared.addContainer(named: name) else { return }
            self.openTab(url: nil, container: container.id, at: self.selected + 1)
        }
    }

    /// Tools › Clear Cookies and Data for This Site: everything the current
    /// tab's container holds for the site (cookies, storage, caches), then a
    /// reload. For sites like AWS whose sign-in gets stuck. WebKit keeps
    /// data per registrable domain, so signin.aws.amazon.com clears all of
    /// amazon.com in that container; other containers are untouched.
    @objc func clearSiteData(_ sender: Any?) {
        guard let tab = current, let host = tab.url?.host()?.lowercased() else { return }
        let store = AppState.shared.dataStore(for: tab.containerID)
        let container = AppState.shared.container(tab.containerID)?.name
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.fetchDataRecords(ofTypes: types) { records in
            let matching = records.filter {
                let domain = $0.displayName.lowercased()
                return host == domain || host.hasSuffix("." + domain)
            }
            let names = matching.map(\.displayName).sorted().joined(separator: ", ")
            store.removeData(ofTypes: types, for: matching) { [weak tab] in
                MainActor.assumeIsolated {
                    let place = container.map { " in \($0)" } ?? ""
                    Status.show(matching.isEmpty ? "Nothing stored for \(host)\(place)."
                                                 : "Cleared cookies and data for \(names)\(place).")
                    tab?.reload()
                }
            }
        }
    }

    /// Tools › Copy Site Cookies to Container: the site's sign-in, without
    /// the rest of this container (like the Google account it signed in
    /// with). Then opens the page there, to see whether it worked: a site
    /// that keeps its session in other storage will still be signed out.
    @objc func copySiteCookies(_ sender: NSMenuItem) {
        guard let tab = current, let url = tab.url, let host = url.host(),
              let target = sender.representedObject as? UUID, target != tab.containerID else { return }
        let source = tab.containerID
        Task { [weak self, weak tab] in
            guard let copied = await AppState.shared.copyCookies(forHost: host, from: source, to: target) else {
                return Status.show("No cookies to copy.")
            }
            if let self {
                let at = tab.flatMap { tab in self.tabs.firstIndex { $0 === tab } } ?? self.selected
                _ = self.openTab(url: url, container: target, at: at + 1, exempt: true)
            }
            Status.show("Copied \(copied) cookie\(copied == 1 ? "" : "s").")
        }
    }

    /// Tools › Sites with Data in This Container: to check what a container
    /// is signed in to, say before letting an agent use it.
    @objc func showSitesWithData(_ sender: Any?) {
        guard let id = current?.containerID, let name = AppState.shared.container(id)?.name else { return }
        Task { [weak self] in
            let sites = await AppState.shared.sitesWithData(in: id)
            Dialogs.showSites(sites, container: name, in: self?.window)
        }
    }

    @objc func followLink(_ sender: Any?) {
        current?.showHints()
    }

    @objc func focusFirstField(_ sender: Any?) {
        current?.focusFirstField()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let webView = current?.webView
        switch item.action {
        case #selector(goBack(_:)): return current?.canGoBack ?? false
        case #selector(goForward(_:)): return current?.canGoForward ?? false
        case #selector(showTabHistory(_:)): return (current?.canGoBack ?? false) || (current?.canGoForward ?? false)
        case #selector(reloadFromOrigin(_:)): return current?.url != nil
        case #selector(stopLoading(_:)): return webView?.isLoading ?? false
        case #selector(zoomIn(_:)), #selector(zoomOut(_:)), #selector(actualSize(_:)),
             #selector(findNext(_:)), #selector(findPrevious(_:)), #selector(showFind(_:)),
             #selector(followLink(_:)), #selector(focusFirstField(_:)):
            return webView != nil
        case #selector(copyAddress(_:)), #selector(copyMarkdownLink(_:)), #selector(sharePage(_:)), #selector(showQRCode(_:)):
            return current?.url != nil
        case #selector(printPage(_:)): return webView != nil
        case #selector(clearSiteData(_:)):
            let host = current?.url?.host().map(Hosts.siteKey)
            item.title = host.map { "Clear Cookies and Data for \($0)" } ?? "Clear Cookies and Data for This Site"
            return host != nil
        case #selector(copySiteCookies(_:)):
            return current?.url?.host() != nil && !ContainerMenus.isCurrent(item, current?.containerID)
        case #selector(showSitesWithData(_:)):
            let name = AppState.shared.container(current?.containerID)?.name
            item.title = "Sites with Data in \(name ?? "This Container")"
            return name != nil
        case #selector(reopenClosedTab(_:)): return !closedTabs.isEmpty
        case #selector(closeOtherTabs(_:)): return tabs.count > 1
        case #selector(closeTabsBelow(_:)), #selector(moveTabDown(_:)): return selected < tabs.count - 1
        case #selector(moveTabUp(_:)): return selected > 0
        case #selector(reopenInContainer(_:)):
            item.state = ContainerMenus.isCurrent(item, current?.containerID) ? .on : .off
            return current?.url != nil
        case #selector(assignSite(_:)):
            let host = current?.url?.host()
            let assignment = AppState.shared.assignment(forHost: host)
            let on = item.representedObject as? String == ContainerMenus.anyChoice
                ? assignment == nil
                : assignment != nil && (item.representedObject as? UUID) == assignment?.container.id
            item.state = on ? .on : .off
            return host != nil
        case #selector(toggleBlockingForSite(_:)):
            let host = current?.url?.host()
            let on = AppState.shared.blocks(on: host)
            item.title = on ? "Turn Off Ad Blocking for This Site" : "Turn On Ad Blocking for This Site"
            return host != nil
        case #selector(openBlockedPopup(_:)):
            return current?.blockedPopupURL != nil
        case #selector(togglePopupsForSite(_:)):
            let host = current?.url?.host()
            let allowed = AppState.shared.allowsPopups(on: host)
            item.title = allowed ? "Block Pop-ups for This Site" : "Allow Pop-ups for This Site"
            return host != nil
        case #selector(toggleCameraForSite(_:)): return validateCapture(.camera, item)
        case #selector(toggleMicrophoneForSite(_:)): return validateCapture(.microphone, item)
        default: return true
        }
    }

    private func validateCapture(_ kind: CaptureKind, _ item: NSMenuItem) -> Bool {
        let host = current?.url?.host()
        let allowed = AppState.shared.domains.allows(kind, on: host)
        item.title = "\(allowed ? "Block" : "Allow") \(kind.title) for This Site"
        // Allowing does nothing where scripts drive the pages.
        return host != nil && (allowed || !AppState.shared.allowsAppleScript(current?.containerID))
    }

    // MARK: Keys

    /// A key the page didn't `preventDefault()` comes back from the web view
    /// and travels up the responder chain to here, the end of it, where
    /// AppKit beeps. Pages often act on keys without saying so (hotkeys, or
    /// Enter starting a navigation), so a key typed into the page ends here
    /// quietly. Everywhere else, like the address field, still beeps.
    override func noResponder(for eventSelector: Selector) {
        if eventSelector == #selector(NSResponder.keyDown(with:)), window?.firstResponder is WKWebView { return }
        super.noResponder(for: eventSelector)
    }

    /// ⌃Tab and ⌃⇧Tab, which menus can't reliably claim from the web view,
    /// and letting go of ⌃ (or Escape) to end them.
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.type == .flagsChanged {
                if self.switcher != nil, !flags.contains(.control) { self.finishSwitcher(commit: true) }
                return event
            }
            if self.switcher != nil, event.keyCode == 53 {
                self.finishSwitcher(commit: false)
                return nil
            }
            guard event.keyCode == 48, flags.contains(.control), !flags.contains(.command) else { return event }
            self.stepSwitcher(backwards: flags.contains(.shift))
            return nil
        }
        // The switcher's clicks, and the side buttons on a mouse (3 and 4,
        // counting from 0), which go back and forward, on release like
        // Safari. Both halves of the click are kept from the page so it
        // doesn't act on them too.
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
        ]) { [weak self] event in
            guard let self else { return event }
            if self.switcherMouse(event) { return nil }
            guard event.type == .otherMouseDown || event.type == .otherMouseUp,
                  event.window === self.window, [3, 4].contains(event.buttonNumber) else { return event }
            if event.type == .otherMouseUp {
                if event.buttonNumber == 3 { self.goBack(nil) } else { self.goForward(nil) }
            }
            return nil
        }
    }

    // MARK: Unloading

    /// Every minute: background tabs idle longer than the setting give up
    /// their web view. Not tabs playing sound, recording, loading, or with
    /// a half-filled form.
    private func unloadIdleTabs() {
        let minutes = AppState.shared.settings.unloadTabsAfterMinutes
        guard minutes > 0 else { return }
        let cutoff = Date().addingTimeInterval(-minutes * 60)
        for (i, tab) in tabs.enumerated() where i != selected && tab.webView != nil && tab.lastActive < cutoff {
            tab.canUnload { [weak self, weak tab] ok in
                guard ok, let self, let tab, tab !== self.current else { return }
                tab.unload()
            }
        }
    }

    // MARK: Status line

    private func showStatus(_ info: [AnyHashable: Any]) {
        let text = info["text"] as? String ?? ""
        statusButton.title = text
        statusButton.toolTip = info["detail"] as? String ?? text
        statusFile = info["file"] as? URL
        statusIsException = false
        statusIcon.contentTintColor = .secondaryLabelColor
        if let symbol = info["symbol"] as? String {
            statusIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        } else {
            statusIcon.image = nil
        }
        statusIcon.isHidden = statusIcon.image == nil
        statusCancelAction = info["cancel"] as? () -> Void
        statusCancel.isHidden = statusCancelAction == nil
        statusTimer?.invalidate()
        if !(info["sticky"] as? Bool ?? false) {
            statusTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.clearStatus()
                }
            }
        }
    }

    private func clearStatus() {
        statusButton.title = ""
        statusButton.toolTip = nil
        statusFile = nil
        statusIcon.image = nil
        statusIcon.isHidden = true
        statusCancelAction = nil
        statusCancel.isHidden = true
        statusIsException = false
        updateExceptionStatus()
    }

    /// Shows or takes away "Error in Twinkle". It waits for any other line,
    /// like a download's progress, to go first.
    private func updateExceptionStatus() {
        guard Exceptions.hasUnseen else {
            if statusIsException { clearStatus() }
            return
        }
        guard statusButton.title.isEmpty else { return }
        statusIsException = true
        statusButton.title = "Error in Twinkle"
        statusButton.toolTip = "Click for details to copy"
        statusIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        statusIcon.contentTintColor = .systemRed
        statusIcon.isHidden = false
    }

    @objc private func revealStatusFile(_ sender: Any?) {
        if statusIsException { return Exceptions.show(in: window) }
        if let file = statusFile {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
        clearStatus()
    }

    @objc private func cancelStatusAction(_ sender: Any?) {
        statusCancelAction?()
    }

    // MARK: Session

    /// `histories`: back/forward lists by tab id, for tabs whose lists
    /// aren't on disk (a reopened window); the rest are read from disk.
    func restoreSession(_ session: Session, histories: [UUID: Data] = [:]) {
        for saved in session.tabs {
            guard let url = URL(string: saved.url) else { continue }
            let history = histories[saved.id]
                ?? (try? Data(contentsOf: Self.historyFolder.appendingPathComponent(saved.id.uuidString)))
            writtenHistories[saved.id] = history
            let container = AppState.shared.restoredContainer(saved.container)
            let tab = Tab(url: url, title: saved.title, container: container, host: self, id: saved.id, history: history)
            // Restored where you left it, even if the site is assigned elsewhere.
            if let assignment = AppState.shared.assignment(forHost: url.host()), assignment.container.id != container {
                tab.exemptSite = assignment.site
            }
            tabs.append(tab)
        }
        table.reloadData()
        if tabs.isEmpty {
            openTab(url: nil, container: AppState.shared.defaultContainer.id)
        } else {
            select(min(max(session.selected, 0), tabs.count - 1))
        }
    }

    private func scheduleSave() {
        guard saveTimer == nil else { return }
        saveTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.saveTimer = nil
                self?.sessionDidChange?()
            }
        }
    }

    func sessionState() -> Session {
        var saved: [SavedTab] = []
        var selectedSaved = 0
        for (i, tab) in tabs.enumerated() {
            // The selected tab, or the first saved one after it if it isn't
            // saved itself (a blank tab); restore clamps it.
            if i == selected { selectedSaved = saved.count }
            // Temporary containers don't outlive the app, nor do their tabs.
            if !AppState.shared.isTemporary(tab.containerID), let s = tab.saved { saved.append(s) }
        }
        let session = Session(tabs: saved, selected: selectedSaved)
        saveHistories(for: Set(saved.map(\.id)))
        return session
    }

    /// Each saved tab's back/forward list, one file per tab in
    /// `tab-history/`, named by the tab's id in session.json.
    static var historyFolder: URL { AppState.shared.files.url("tab-history") }
    /// What's on disk, so unchanged lists aren't written again.
    private var writtenHistories: [UUID: Data] = [:]

    private func saveHistories(for ids: Set<UUID>) {
        let folder = Self.historyFolder
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for tab in tabs where ids.contains(tab.id) {
            guard let data = tab.history, writtenHistories[tab.id] != data else { continue }
            if (try? data.write(to: folder.appendingPathComponent(tab.id.uuidString), options: .atomic)) != nil {
                writtenHistories[tab.id] = data
            }
        }
    }

    static func removeOrphanedHistories(keeping ids: Set<UUID>) {
        let folder = historyFolder
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
            let id = UUID(uuidString: name)
            guard !(id.map(ids.contains) ?? false) else { continue }
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    func windowWillClose(_ notification: Notification) {
        saveTimer?.invalidate()
        saveTimer = nil
        willClose?()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        MainMenu.recentlyClosed.delegate = self
    }

    /// What Reopen Closed Window brings back: every tab, temporary ones
    /// too (each temporary container gets a new one on reopening), with
    /// their back/forward lists, and where the window was.
    func closedWindowState() -> ClosedWindow {
        var saved: [SavedTab] = []
        var selectedSaved = 0
        var histories: [UUID: Data] = [:]
        var temporary: Set<UUID> = []
        for (i, tab) in tabs.enumerated() {
            if i == selected { selectedSaved = saved.count }
            guard let s = tab.saved else { continue }
            saved.append(s)
            histories[s.id] = tab.history
            if AppState.shared.isTemporary(tab.containerID) { temporary.insert(tab.containerID) }
        }
        return ClosedWindow(session: Session(tabs: saved, selected: selectedSaved), histories: histories,
                            temporaryContainers: temporary, frame: window?.frame)
    }

    func prepareToClose() {
        let containers = Set(tabs.map(\.containerID))
        for tab in tabs { tab.close() }
        tabs.removeAll()
        selected = -1
        for id in containers
        where AppState.shared.isTemporary(id) && !containerIsOpenInAnyWindow(id) {
            AppState.shared.releaseTemporary(id)
        }
    }
}

/// A closed window, kept for Reopen Closed Window.
struct ClosedWindow {
    var session: Session
    var histories: [UUID: Data]
    var temporaryContainers: Set<UUID>
    var frame: NSRect?
}

/// A row in the tab list: the favicon, the title, a spinner.
final class TabCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("TabCell")

    private let favicon = NSImageView()
    private let title = Unmovable.Label(labelWithString: "")
    private let spinner = Unmovable.Spinner()
    private let speaker = NSImageView()
    private let camera = NSImageView()
    private let microphone = NSImageView()
    /// The camera and microphone icons, left of the spinner and speaker's
    /// place, or in it while that's empty.
    private let capture = Unmovable.Stack()
    private lazy var captureTrailing = capture.trailingAnchor.constraint(equalTo: trailingAnchor)

    override var mouseDownCanMoveWindow: Bool { false }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        title.lineBreakMode = .byTruncatingTail
        title.font = UI.font
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        favicon.imageScaling = .scaleProportionallyUpOrDown
        speaker.image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "Playing audio")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        speaker.contentTintColor = .secondaryLabelColor
        capture.spacing = 4
        capture.setHuggingPriority(.required, for: .horizontal)
        capture.setViews([camera, microphone], in: .trailing)
        for v in [favicon, title, spinner, speaker, capture] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            // `.sourceList` insets the cell by 16pt from the row view's left edge,
            // placing the favicon 8pt inside the selection pill (x = 17 in row coords).
            favicon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            favicon.centerYAnchor.constraint(equalTo: centerYAnchor),
            favicon.widthAnchor.constraint(equalToConstant: 18),
            favicon.heightAnchor.constraint(equalToConstant: 18),
            title.leadingAnchor.constraint(equalTo: favicon.trailingAnchor, constant: 7),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            spinner.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 4),
            spinner.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            spinner.widthAnchor.constraint(equalToConstant: 14),
            spinner.heightAnchor.constraint(equalToConstant: 14),
            speaker.centerXAnchor.constraint(equalTo: spinner.centerXAnchor),
            speaker.centerYAnchor.constraint(equalTo: centerYAnchor),
            capture.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 4),
            capture.centerYAnchor.constraint(equalTo: centerYAnchor),
            captureTrailing,
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var isUnloaded = false

    // The title isn't the cell's `textField`: a source list would pass it the
    // selected row's style, which draws it bold. The accent pill is enough.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateTitleColor(); updateCaptureColors() }
    }

    /// Red while recording, except on the accent pill, where it'd be lost.
    private func updateCaptureColors() {
        for (view, state) in [(camera, cameraState), (microphone, microphoneState)] {
            view.contentTintColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor
                : state == .active ? .systemRed : .secondaryLabelColor
        }
    }

    private var cameraState = WKMediaCaptureState.none
    private var microphoneState = WKMediaCaptureState.none

    private func showCapture(_ tab: Tab, slotTaken: Bool) {
        cameraState = tab.captureState(.camera)
        microphoneState = tab.captureState(.microphone)
        for (view, state, symbol, name) in [(camera, cameraState, "video", "camera"),
                                            (microphone, microphoneState, "mic", "microphone")] {
            view.isHidden = state == .none
            let text = state == .muted ? "Has the \(name), muted" : "Using the \(name)"
            view.image = NSImage(systemSymbolName: state == .muted ? "\(symbol).slash.fill" : "\(symbol).fill",
                                 accessibilityDescription: text)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
            view.toolTip = text
        }
        updateCaptureColors()
        let empty = cameraState == .none && microphoneState == .none
        captureTrailing.constant = empty ? -20 : slotTaken ? -24 : -6
    }

    private func updateTitleColor() {
        let selected = backgroundStyle == .emphasized
        title.textColor = selected ? .alternateSelectedControlTextColor
            : isUnloaded ? .secondaryLabelColor : .labelColor
    }

    static let placeholder: NSImage? = {
        let image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        return image?.withSymbolConfiguration(.init(paletteColors: [.tertiaryLabelColor]))
    }()

    func show(_ tab: Tab) {
        title.stringValue = tab.title
        // Unloaded tabs are dimmed; they load again when clicked.
        isUnloaded = tab.isUnloaded
        updateTitleColor()
        favicon.image = tab.icon ?? Self.placeholder
        favicon.alphaValue = tab.isUnloaded ? 0.5 : 1
        toolTip = tab.url?.absoluteString
        // Sound wins: a media file can play long before it has all loaded.
        speaker.isHidden = !tab.isPlayingAudio
        if tab.isLoading && !tab.isPlayingAudio { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        showCapture(tab, slotTaken: tab.isLoading || tab.isPlayingAudio)
    }
}

/// The containers, as menu items carrying the container's id in
/// `representedObject`.
@MainActor
enum ContainerMenus {
    /// `representedObject` of the "New Temporary Container" item.
    static let temporaryChoice = "temporary"
    /// `representedObject` of Always Open This Site In › Any Container.
    static let anyChoice = "any"

    static func make(action: Selector, target: AnyObject?, tag: Int = 0, current: UUID? = nil,
                     shortcuts: Bool, temporary: Bool = false) -> NSMenu {
        let menu = NSMenu()
        fill(menu, action: action, target: target, tag: tag, shortcuts: shortcuts, temporary: temporary)
        for item in menu.items where isCurrent(item, current) { item.state = .on }
        return menu
    }

    /// The container a menu item picks, making a temporary one if asked.
    static func choice(_ item: NSMenuItem) -> UUID? {
        if item.representedObject as? String == temporaryChoice {
            return AppState.shared.newTemporaryContainer().id
        }
        return item.representedObject as? UUID
    }

    static func isCurrent(_ item: NSMenuItem, _ container: UUID?) -> Bool {
        (item.representedObject as? UUID).map { $0 == container } ?? false
    }

    static func fill(_ menu: NSMenu, action: Selector, target: AnyObject?, tag: Int = 0, shortcuts: Bool,
                     temporary: Bool = false, any: Bool = false) {
        menu.removeAllItems()
        for (i, container) in AppState.shared.containers.enumerated() {
            let key = shortcuts && i < 9 ? String(i + 1) : ""
            let item = NSMenuItem(title: container.name, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = [.control, .command]
            item.representedObject = container.id
            item.image = .dot(NSColor(hex: container.color))
            item.target = target
            item.tag = tag
            menu.addItem(item)
        }
        if temporary {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "New Temporary Container", action: action, keyEquivalent: "")
            item.representedObject = temporaryChoice
            item.image = .dot(NSColor(hex: "#8E8E93"))
            item.target = target
            item.tag = tag
            menu.addItem(item)
        }
        if any {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "Any Container", action: action, keyEquivalent: "")
            item.representedObject = anyChoice
            item.target = target
            item.tag = tag
            menu.addItem(item)
        }
    }
}

/// A tab row whose selection stays in the accent colour when the focus
/// moves to the page, instead of fading to the unemphasized grey, and
/// draws the container indicator strip in the gutter outside the pill.
/// The top tab sits under the transparent title bar, where AppKit builds
/// the window's non-draggable titlebar region from controls that accept
/// first responder (not plain views, and not `TabTableView` since it
/// refuses first responder to keep focus on the page). `Unmovable.Shield`
/// is an invisible `NSControl` inside each row that carves the row out of
/// the titlebar drag region while letting all clicks pass through.
enum Unmovable {
    final class Label: NSTextField {
        override var mouseDownCanMoveWindow: Bool { false }
    }
    final class Spinner: NSProgressIndicator {
        override var mouseDownCanMoveWindow: Bool { false }
    }
    final class Stack: NSStackView {
        override var mouseDownCanMoveWindow: Bool { false }
    }
    final class Shield: NSControl {
        override var mouseDownCanMoveWindow: Bool { false }
        override var canBecomeKeyView: Bool { false }
        override func isAccessibilityElement() -> Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

final class TabRowView: NSTableRowView {
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let shield = Unmovable.Shield(frame: bounds)
        shield.autoresizingMask = [.width, .height]
        addSubview(shield)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var containerColor: NSColor? {
        didSet {
            if containerColor != oldValue { needsDisplay = true }
        }
    }
    var continuesAbove = false {
        didSet {
            if continuesAbove != oldValue { needsDisplay = true }
        }
    }
    var continuesBelow = false {
        didSet {
            if continuesBelow != oldValue { needsDisplay = true }
        }
    }

    override var isEmphasized: Bool {
        get { true }
        set {}
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard let containerColor else { return }

        let topInset: CGFloat = continuesAbove ? 0 : 6
        let bottomInset: CGFloat = continuesBelow ? 0 : 6
        let minYInset = isFlipped ? topInset : bottomInset
        let maxYInset = isFlipped ? bottomInset : topInset
        let rect = NSRect(x: 3, y: minYInset, width: 4, height: bounds.height - minYInset - maxYInset)
        guard rect.height > 0 else { return }

        let roundMinY = isFlipped ? !continuesAbove : !continuesBelow
        let roundMaxY = isFlipped ? !continuesBelow : !continuesAbove
        let radius = min(2.5, rect.width / 2, rect.height / 2)
        let minYRadius = roundMinY ? radius : 0
        let maxYRadius = roundMaxY ? radius : 0

        let path = NSBezierPath()
        path.move(to: NSPoint(x: rect.minX + minYRadius, y: rect.minY))
        path.line(to: NSPoint(x: rect.maxX - minYRadius, y: rect.minY))
        if minYRadius > 0 {
            path.appendArc(from: NSPoint(x: rect.maxX, y: rect.minY),
                           to: NSPoint(x: rect.maxX, y: rect.minY + minYRadius),
                           radius: minYRadius)
        }
        path.line(to: NSPoint(x: rect.maxX, y: rect.maxY - maxYRadius))
        if maxYRadius > 0 {
            path.appendArc(from: NSPoint(x: rect.maxX, y: rect.maxY),
                           to: NSPoint(x: rect.maxX - maxYRadius, y: rect.maxY),
                           radius: maxYRadius)
        }
        path.line(to: NSPoint(x: rect.minX + maxYRadius, y: rect.maxY))
        if maxYRadius > 0 {
            path.appendArc(from: NSPoint(x: rect.minX, y: rect.maxY),
                           to: NSPoint(x: rect.minX, y: rect.maxY - maxYRadius),
                           radius: maxYRadius)
        }
        path.line(to: NSPoint(x: rect.minX, y: rect.minY + minYRadius))
        if minYRadius > 0 {
            path.appendArc(from: NSPoint(x: rect.minX, y: rect.minY),
                           to: NSPoint(x: rect.minX + minYRadius, y: rect.minY),
                           radius: minYRadius)
        }
        path.close()

        containerColor.setFill()
        path.fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let rect = NSRect(x: 17, y: 1, width: bounds.width - 27, height: bounds.height - 2)
        guard rect.width > 0, rect.height > 0 else { return }
        NSColor.selectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
    }
}

/// A solid window-background surface that adapts to light/dark mode changes,
/// instead of translucent `NSVisualEffectView` vibrancy.
final class OpaqueSurface: NSView {
    private let bordered: Bool

    init(frame: NSRect = .zero, cornerRadius: CGFloat = 0, bordered: Bool = false) {
        self.bordered = bordered
        super.init(frame: frame)
        wantsLayer = true
        if cornerRadius > 0 {
            layer?.cornerRadius = cornerRadius
            layer?.masksToBounds = true
        }
        if bordered {
            layer?.borderWidth = 1
        }
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isOpaque: Bool { (layer?.cornerRadius ?? 0) == 0 }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            if bordered {
                layer?.borderColor = NSColor.separatorColor.cgColor
            }
        }
    }
}

/// The sidebar's background: solid window background; dragging it moves the window.
final class SidebarView: NSView {
    var onMouseDown: (() -> Void)?

    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        if let window { window.performDrag(with: event) } else { super.mouseDown(with: event) }
    }
}

final class TabTableView: NSTableView {
    static let dragHoverDelay: TimeInterval = 2.0

    var onMiddleClick: ((Int) -> Void)?
    var onMouseDown: ((Int) -> Void)?
    var onEmptyClick: (() -> Void)?
    var onDragHoverSelect: ((Int) -> Void)?

    private var dragHoverRow: Int?
    private var dragHoverTimer: Timer?

    override var acceptsFirstResponder: Bool { false }

    /// Tabs switch the moment the button goes down, not when it comes up
    /// (a table that allows dragging normally waits for mouse-up).
    override func mouseDown(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        // The blank space around and below the tabs focuses the page and
        // moves the window, as the title bar would.
        if row < 0, !event.modifierFlags.contains(.control), let window {
            onEmptyClick?()
            return window.performDrag(with: event)
        }
        if row >= 0, !event.modifierFlags.contains(.control) { onMouseDown?(row) }
        super.mouseDown(with: event)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return super.otherMouseUp(with: event) }
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 { onMiddleClick?(row) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if isTabDrag(sender) {
            cancelDragHover()
        } else {
            updateDragHover(sender)
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if isTabDrag(sender) {
            cancelDragHover()
        } else {
            updateDragHover(sender)
        }
        return super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        cancelDragHover()
        super.draggingExited(sender)
    }

    /// Called for every drag that ends in the window, over the page too.
    /// Don't call super: AppKit declares this method but NSTableView doesn't
    /// have it, and the exception leaves macOS thinking the drag never
    /// finished, so the app gets no more drops until it's restarted.
    override func draggingEnded(_ sender: NSDraggingInfo) {
        cancelDragHover()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        cancelDragHover()
        return super.performDragOperation(sender)
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        cancelDragHover()
        super.concludeDragOperation(sender)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { cancelDragHover() }
    }

    private func isTabDrag(_ sender: NSDraggingInfo) -> Bool {
        sender.draggingPasteboard.types?.contains(.twinkleTab) == true
    }

    private func updateDragHover(_ sender: NSDraggingInfo) {
        let row = self.row(at: convert(sender.draggingLocation, from: nil))
        guard row >= 0, row != selectedRow else {
            cancelDragHover()
            return
        }
        guard row != dragHoverRow else { return }
        cancelDragHover()
        dragHoverRow = row
        let timer = Timer(timeInterval: Self.dragHoverDelay, repeats: false) { [weak self] _ in
            guard let self, let target = self.dragHoverRow else { return }
            self.dragHoverTimer = nil
            self.dragHoverRow = nil
            self.onDragHoverSelect?(target)
        }
        RunLoop.main.add(timer, forMode: .common)
        dragHoverTimer = timer
    }

    private func cancelDragHover() {
        dragHoverTimer?.invalidate()
        dragHoverTimer = nil
        dragHoverRow = nil
    }
}
