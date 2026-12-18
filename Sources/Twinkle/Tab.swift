import AppKit
import TwinkleCore
import WebKit

@MainActor
private final class TwinkleWebView: WKWebView {
    var contextMenuFrameURL: URL?
    var contextMenuSelectedURL: Address.SelectedURL?
    var contextMenuSelectedSearchURL: URL?
    /// The link right-clicked, if any.
    var contextMenuLinkURL: URL?
    var onOpenInNewTab: ((URL) -> Void)?
    /// You clicked or typed in the page.
    var onInput: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onInput?()
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        onInput?()
        super.keyDown(with: event)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let searchIndex = menu.items.firstIndex { $0.identifier?.rawValue == "WKMenuItemIdentifierSearchWeb" }
        // WebKit's built-in Search Web hands off to the system default browser;
        // retarget it to open a DuckDuckGo search in a new Twinkle tab instead.
        if let searchIndex {
            let searchItem = menu.items[searchIndex]
            searchItem.title = "Search with DuckDuckGo"
            searchItem.target = self
            searchItem.action = #selector(searchSelectedText(_:))
            searchItem.representedObject = contextMenuSelectedSearchURL
        }
        let isSelectionMenu = searchIndex != nil
            || menu.items.contains { $0.identifier?.rawValue == "WKMenuItemIdentifierCopy" }
        if isSelectionMenu, let selected = contextMenuSelectedURL {
            let action = #selector(openURLInNewTab(_:))
            if !menu.items.contains(where: { $0.action == action }) {
                let item = NSMenuItem(title: "Open \(selected.label) in new tab", action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = selected.url
                menu.insertItem(item, at: searchIndex ?? 0)
            }
        }
        // Copy Link copies the address without tracking parameters.
        if let link = contextMenuLinkURL, AppState.shared.stripsTrackingParameters(on: link.host()),
           let clean = TrackingParameters.clean(link),
           let copyLink = menu.items.first(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierCopyLink" }) {
            copyLink.target = self
            copyLink.action = #selector(copyCleanLink(_:))
            copyLink.representedObject = clean
        }
        if let frameURL = contextMenuFrameURL {
            let action = #selector(openFrameInNewTab(_:))
            if !menu.items.contains(where: { $0.action == action }) {
                let item = NSMenuItem(title: "Open Frame in New Tab", action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = frameURL
                if !menu.items.isEmpty { menu.addItem(.separator()) }
                menu.addItem(item)
            }
        }
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        contextMenuFrameURL = nil
        contextMenuSelectedURL = nil
        contextMenuSelectedSearchURL = nil
        contextMenuLinkURL = nil
    }

    @objc private func searchSelectedText(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL {
            onOpenInNewTab?(url)
            return
        }
        // Right-clicking an unselected word lets WebKit select it after the
        // DOM contextmenu event; read the active selection now.
        evaluateJavaScript(
            """
            (function () {
                var el = document.activeElement;
                if (el && (el.tagName === "TEXTAREA" || el.tagName === "INPUT")) {
                    if (el.type !== "password" && typeof el.selectionStart === "number" && el.selectionEnd > el.selectionStart) {
                        return el.value.slice(el.selectionStart, el.selectionEnd);
                    }
                    return "";
                }
                var sel = window.getSelection();
                return sel && !sel.isCollapsed ? sel.toString() : "";
            })()
            """,
            in: nil,
            in: .defaultClient
        ) { [weak self] result in
            guard case .success(let value) = result,
                  let raw = value as? String,
                  let url = Address.selectedSearch(raw) else { return }
            self?.onOpenInNewTab?(url)
        }
    }

    @objc private func copyCleanLink(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.absoluteString, forType: .URL)
        pasteboard.setString(url.absoluteString, forType: .string)
    }

    @objc private func openURLInNewTab(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        onOpenInNewTab?(url)
    }

    @objc private func openFrameInNewTab(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        onOpenInNewTab?(url)
    }
}

@MainActor
private final class ContextMenuHandler: NSObject, WKScriptMessageHandler {
    weak var webView: TwinkleWebView?

    init(webView: TwinkleWebView) {
        self.webView = webView
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let webView, message.webView === webView, let body = message.body as? [String: Any] else { return }
        let rawText = body["text"] as? String
        webView.contextMenuSelectedURL = rawText.flatMap(Address.selectedURL)
        webView.contextMenuSelectedSearchURL = rawText.flatMap(Address.selectedSearch)
        webView.contextMenuLinkURL = (body["link"] as? String).flatMap(URL.init(string:))

        guard !message.frameInfo.isMainFrame else {
            webView.contextMenuFrameURL = nil
            return
        }

        let url = message.frameInfo.request.url
        let allowedSchemes: Set<String> = ["http", "https", "file", "about", "data", "blob"]
        webView.contextMenuFrameURL = url.flatMap {
            guard let scheme = $0.scheme?.lowercased(), allowedSchemes.contains(scheme) else { return nil }
            return $0
        }
    }
}

/// What a tab needs from its window.
@MainActor
protocol TabHost: AnyObject {
    var window: NSWindow? { get }
    func tabDidChange(_ tab: Tab)
    func tab(_ tab: Tab, open url: URL, inBackground: Bool)
    func tab(_ tab: Tab, popupWith configuration: WKWebViewConfiguration) -> WKWebView?
    func tabWantsClose(_ tab: Tab)
    /// The tab has a `beforeunload` dialog waiting for an answer.
    func tabNeedsAttention(_ tab: Tab)
    /// The tab tried to go to a site that always opens in another container.
    func tab(_ tab: Tab, open url: URL, inAssigned container: UUID)
    /// You chose where a sign-in link opens (see `asksContainer`).
    func tab(_ tab: Tab, openIn container: UUID)
    /// The link under the pointer changed; nil when it's off a link.
    func tab(_ tab: Tab, hoversLink url: URL?)
    /// The size a page is shown at, so one never shown (opened by a script)
    /// still lays out as on screen.
    var pageSize: NSSize { get }
    /// The tab in front.
    var current: Tab? { get }
}

/// One tab: a web view in one container. The web view is made on first
/// display, so tabs restored from the last session cost nothing until clicked.
@MainActor
@objc(TwinkleTab)
final class Tab: NSObject, WKNavigationDelegate, WKUIDelegate {
    /// Saved with the session.
    let id: UUID
    let containerID: UUID
    weak var host: TabHost?
    /// The page on screen is Twinkle's error page, not the address's.
    private var showingErrorPage = false
    /// What the error page's Copy button copies.
    private var errorPageText = ""
    /// The next commit is the error page being shown.
    private var errorPageLoading = false
    /// The address the error page says the ad blocker blocked.
    private var blockedURL: URL?
    /// The last automatic pop-up this page tried to open while blocked.
    private(set) var blockedPopupURL: URL?
    /// A host you opened from that page anyway: not ad-blocked in this tab
    /// until it shows a page from another one.
    var letThroughHost: String?
    /// Whether the current page failed with a TLS or certificate error.
    private(set) var hasTLSError = false
    private(set) var tlsErrorMessage: String?
    /// The HTTP status of the page on screen; nil for error pages, files,
    /// and pages restored without a response yet.
    private(set) var statusCode: Int?
    /// The main-frame response of the navigation in progress.
    private var responseStatus: Int?
    /// Each back/forward entry's status, for pages that come back from
    /// WebKit's page cache without a new response.
    private var statusByItem: [WKBackForwardListItem: Int] = [:]
    /// An `http:` page being tried over HTTPS first: where it was going,
    /// and the `https:` address tried instead.
    private var upgrade: (from: URL, to: URL)?
    /// Hosts you chose to load over HTTP from the warning page since
    /// launch, so they load over HTTP without trying HTTPS again.
    private static var httpOnlyHosts: Set<String> = []
    /// The `http:` address the warning page offers to load, when the page
    /// on screen is that warning.
    private var insecureURL: URL?
    /// A host + port in a container whose invalid TLS certificate you chose to
    /// proceed past from the error page, kept until the next launch.
    private struct CertHost: Hashable {
        let container: UUID
        let host: String
        let port: Int
    }
    /// Hosts whose invalid TLS certificate was accepted since launch, mapped to
    /// the error message so the address bar keeps showing the TLS warning icon.
    private static var allowedInvalidCerts: [CertHost: String] = [:]
    /// The `https:` address the error page offers to proceed to anyway, when
    /// the page on screen is an invalid-certificate error.
    private var certErrorURL: URL?

    private(set) var webView: WKWebView?
    /// Where the tab will go once its web view exists.
    private var pendingURL: URL?
    private var requestedFileURL: URL?
    private var folderAccess: FolderAccess?
    private var failedFile: URL?
    private var savedTitle: String
    private var observations: [NSKeyValueObservation] = []
    private var audioObservation: KeyObserver?
    /// Whether the page is making sound right now (WebKit's own media
    /// state, so it covers <video>, Web Audio and DRM video alike).
    private(set) var isPlayingAudio = false
    private var captureGrants: Set<CaptureGrant> = []
    /// What was muted because the tab isn't in front, to bring back.
    private var heldCapture: Set<CaptureKind> = []
    /// When the tab last came to the front, in the window's own count:
    /// the order ⌃Tab goes back through.
    var selectedAt = 0
    /// The tab whose page opened this one (a link to a new tab, a
    /// pop-up), so closing this one goes back there. Not New Tab.
    weak var opener: Tab?

    /// Opened by a page (window.open). Stays in its opener's container even
    /// on assigned sites, since sign-in pop-ups talk back to their opener.
    let isPopup: Bool
    /// The `domains` entry this tab may stay on in its current container even
    /// though the site is assigned elsewhere: set when you put it here
    /// yourself (Reopen in Container, Duplicate, a restored session).
    var exemptSite: String?
    /// The link another app opened the tab with, until you go elsewhere in
    /// it. Reopen in Container starts from it: where it redirected may only
    /// work with the cookies it got in this container.
    var externalURL: URL?
    /// You put the tab in its container, so where `externalURL` redirects
    /// stays there too.
    var staysInContainer = false
    /// Whether you've clicked or typed in the page since it opened, so that
    /// going to another address is your doing, not a redirect.
    private var touched = false
    /// Asks which container to open in, before loading anything.
    var asksContainer = false
    private weak var containerDialog: PageDialog?
    /// When the tab was last in front; idle tabs are unloaded.
    private(set) var lastActive = Date()
    /// Back/forward list and scroll position kept while unloaded.
    private var unloadedState: Any?
    private(set) var icon: NSImage?
    /// Why the last unload check kept the tab, for debug.sh.
    private(set) var unloadCheck = ""

    /// `history`: a back/forward list saved by `history` below, restored
    /// when the tab first loads.
    init(url: URL?, title: String = "", container: UUID, host: TabHost, id: UUID = UUID(), history: Data? = nil) {
        self.id = id
        self.pendingURL = url
        self.savedTitle = title
        self.unloadedState = history
        self.containerID = container
        self.host = host
        self.isPopup = false
        super.init()
        icon = url.flatMap { Favicons.shared.cached(for: $0, container: container) }
        observeAppearance()
    }

    /// The icon for the new appearance, from the cache or the page, after
    /// giving the page's scripts a moment to swap their icon links.
    private func observeAppearance() {
        NotificationCenter.default.addObserver(self, selector: #selector(appearanceChanged), name: Favicons.appearanceChanged, object: nil)
    }

    @objc private func appearanceChanged() {
        guard let url = webView?.url ?? pendingURL else { return }
        if let icon = Favicons.shared.cached(for: url, container: containerID) {
            self.icon = icon
            host?.tabDidChange(self)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.fetchIcon() }
        }
    }

    /// A tab for a page opened by another (window.open, target=_blank).
    /// WebKit requires the new view to use the configuration it hands over,
    /// which also keeps the pop-up in its opener's container.
    init(popupConfiguration: WKWebViewConfiguration, container: UUID, host: TabHost) {
        self.id = UUID()
        self.pendingURL = nil
        self.savedTitle = ""
        self.containerID = container
        self.host = host
        self.isPopup = true
        super.init()
        webView = makeWebView(configuration: popupConfiguration)
        observeAppearance()
    }

    // MARK: State

    var url: URL? { webView?.url ?? pendingURL }

    var title: String {
        if let t = webView?.title, !t.isEmpty { return t }
        if !savedTitle.isEmpty { return savedTitle }
        return url?.host(percentEncoded: false) ?? "New Tab"
    }

    /// The page's own title, without fallbacks.
    var pageTitle: String { webView?.title ?? savedTitle }

    var isLoading: Bool { webView?.isLoading ?? false }
    /// Made, with its address still waiting for the filter lists before it
    /// loads (loadPending): not loading yet, but about to.
    var isStarting: Bool { webView != nil && pendingURL != nil }
    var progress: Double { webView?.estimatedProgress ?? 0 }
    var isBlank: Bool { url == nil }
    var isUnloaded: Bool { webView == nil && !isBlank }
    var isHTTPS: Bool { !asksContainer && !showingErrorPage && url?.scheme?.lowercased() == "https" }
    /// The page came over plain HTTP, from somewhere other than this Mac.
    var isNotSecure: Bool { !asksContainer && !showingErrorPage && url.map(Address.isNotSecure) == true }
    var hasMixedContent: Bool {
        isHTTPS && !hasTLSError && !showingErrorPage
            && (webView.map { $0.url != nil && !$0.hasOnlySecureContent && !$0.isLoading } ?? false)
    }

    /// For the session and the closed-tabs list.
    var saved: SavedTab? {
        guard let url, let scheme = url.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) else { return nil }
        return SavedTab(id: id, url: url.absoluteString, title: title, container: containerID)
    }

    /// The back/forward list (with scroll positions and form state), in
    /// WebKit's own encoding, for keeping across launches.
    var history: Data? { (webView?.interactionState ?? unloadedState) as? Data }

    // MARK: Loading

    /// The web view to show, made and loaded now if it wasn't yet.
    func viewForDisplay() -> WKWebView? {
        lastActive = Date()
        if webView == nil, asksContainer {
            unloadedState = nil
            webView = makeWebView(configuration: nil)
            askContainer()
        } else if webView == nil, let state = unloadedState {
            unloadedState = nil
            let webView = makeWebView(configuration: nil)
            self.webView = webView
            if let file = pendingURL, file.isFileURL { restoreFolderAccess(for: file) }
            webView.interactionState = state
            if webView.url == nil { loadPending() } else { pendingURL = nil }
        } else if webView == nil, pendingURL != nil {
            webView = makeWebView(configuration: nil)
            loadPending()
        }
        return webView
    }

    func markActive() { lastActive = Date() }

    // MARK: AppleScript

    /// `do JavaScript` calls still waiting for the page's answer. They fail
    /// when the page goes, since WebKit keeps a page left behind (in its
    /// back/forward cache) frozen, and its promise would never settle.
    var scriptCalls: [ScriptCall] = []
    /// When a navigation in the main frame last started, committed or
    /// ended, so `wait for` can tell when the page has settled.
    private(set) var lastNavigationEvent = Date.distantPast
    /// Bumped on every committed main-frame navigation so chrome overlays (like
    /// find scrollbar markers) can tell when the page changed.
    private(set) var navigationID = 0
    /// The page's frames, as they announce themselves to Twinkle's
    /// scripting world (ScriptFrames), in a container that allows AppleScript.
    var scriptFrames: [(id: String, frame: WKFrameInfo, url: String, registered: Date)] = []

    func failScriptCalls(_ reason: String, expected: Bool = false) {
        let calls = scriptCalls
        scriptCalls = []
        calls.forEach { $0.fail(reason, expected: expected) }
    }

    /// Whether the tab may be unloaded: not loading, not playing or
    /// recording anything, and no half-filled form on the page.
    func canUnload(_ done: @escaping (Bool) -> Void) {
        guard let webView, !isPopup, !webView.isLoading, webView.url != nil, dialogs.isEmpty,
              webView.cameraCaptureState == .none, webView.microphoneCaptureState == .none else {
            unloadCheck = "busy"
            done(false)
            return
        }
        webView.requestMediaPlaybackState { state in
            webView.evaluateJavaScript(Self.keepLoadedScript, in: nil, in: .defaultClient) { result in
                let answer = (try? result.get()) as? [Any] ?? []
                let media = answer.first as? String ?? "?"
                let edited = answer.count > 1 ? answer[1] as? Bool ?? true : true
                // The page's own media is checked directly, so a muted
                // autoplaying background video doesn't pin the tab. Playback
                // with no playing element in the page is sound from a frame
                // or Web Audio, which is kept.
                let sound = media == "audible" || (state == .playing && media != "muted")
                self.unloadCheck = "playback \(state.rawValue), media \(media), edited \(edited)"
                done(!sound && !edited)
            }
        }
    }

    /// `[media, edited]`: media is "audible", "muted" (only muted media
    /// playing) or "none"; edited is whether a field has unsent text or a
    /// box was ticked. Runs in Twinkle's own script world, out of the page's
    /// sight.
    private static let keepLoadedScript = """
    (() => {
      // Media in open shadow roots and same-origin frames counts too.
      const media = (root, out = []) => {
        out.push(...root.querySelectorAll('video, audio'));
        for (const el of root.querySelectorAll('*')) {
          if (el.shadowRoot) media(el.shadowRoot, out);
          if (el.tagName === 'IFRAME') { try { if (el.contentDocument) media(el.contentDocument, out); } catch (e) {} }
        }
        return out;
      };
      const playing = media(document).filter(m => !m.paused && !m.ended);
      const state = playing.some(m => !m.muted && m.volume > 0) ? 'audible' : playing.length ? 'muted' : 'none';
      let edited = false;
      for (const e of document.querySelectorAll('input, textarea, select')) {
        if (['hidden', 'submit', 'button', 'reset', 'image'].includes(e.type)) continue;
        if (e.type === 'checkbox' || e.type === 'radio') edited ||= e.checked !== e.defaultChecked;
        else if (e.tagName === 'SELECT') edited ||= [...e.options].some(o => o.selected !== o.defaultSelected);
        else edited ||= e.value !== e.defaultValue;
      }
      const a = document.activeElement;
      edited ||= !!(a && a.isContentEditable);
      return [state, edited];
    })()
    """

    /// Frees the web view (and its process), keeping the address, title and
    /// back/forward list; it loads again when shown.
    func unload() {
        guard let webView else { return }
        unloadedState = webView.interactionState
        pendingURL = webView.url ?? pendingURL
        if let t = webView.title, !t.isEmpty { savedTitle = t }
        close()
        host?.tabDidChange(self)
    }

    func load(_ url: URL) {
        failedFile = nil
        requestedFileURL = url.isFileURL ? url : nil
        lastNavigationEvent = Date()
        clearTLSError()
        unloadedState = nil
        externalURL = nil
        if asksContainer {
            stopAskingContainer()
            pendingURL = nil
        }
        if webView == nil {
            pendingURL = url
            webView = makeWebView(configuration: nil)
            loadPending()
        } else {
            if url.isFileURL { loadFile(url) }
            else { webView?.load(URLRequest(url: url)) }
        }
    }

    private func clearTLSError() {
        hasTLSError = false
        tlsErrorMessage = nil
    }

    private func loadPending() {
        guard let url = pendingURL else { return }
        lastNavigationEvent = Date()
        Blocker.shared.whenReady { [weak self] in
            guard let self, let webView = self.webView else { return }
            self.pendingURL = nil
            self.lastNavigationEvent = Date()
            if url.isFileURL {
                self.loadFile(url)
            } else {
                webView.load(URLRequest(url: url))
            }
        }
    }

    private func loadFile(_ url: URL) {
        guard let webView else { return }
        requestedFileURL = url
        restoreFolderAccess(for: url)
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    private var canGrantFolderAccess: Bool {
        AppState.shared.profile == nil && !AppState.shared.allowsAppleScript(containerID)
    }

    private func restoreFolderAccess(for file: URL) {
        guard canGrantFolderAccess else { return }
        folderAccess = FolderAccess.restore(for: file, in: AppState.shared.files)
    }

    private func chooseFolder(for file: URL, in webView: WKWebView) {
        guard let window = webView.window, window.attachedSheet == nil else { return }
        let directory = file.deletingLastPathComponent().standardizedFileURL
        let pageID = navigationID
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = directory
        panel.prompt = "Grant Access"
        panel.message = "Choose \(directory.path) to open \(file.lastPathComponent). Twinkle will remember read access to this folder and its contents."
        panel.beginSheetModal(for: window) { [weak self, weak webView] response in
            guard response == .OK, let selected = panel.url, let self, let webView,
                  self.webView === webView, self.navigationID == pageID,
                  self.failedFile == file, self.canGrantFolderAccess else { return }
            guard selected.standardizedFileURL.path == directory.path else {
                let alert = NSAlert()
                alert.messageText = "Choose the folder containing \(file.lastPathComponent)"
                alert.informativeText = "Try again and select \(directory.path)."
                alert.beginSheetModal(for: window, completionHandler: nil)
                return
            }
            do {
                try FolderAccess.remember(selected, in: AppState.shared.files)
            } catch {
                let alert = NSAlert(error: error)
                alert.messageText = "Twinkle couldn't remember access to this folder"
                alert.beginSheetModal(for: window, completionHandler: nil)
            }
            self.load(file)
        }
    }

    func close() {
        folderAccess = nil
        failedFile = nil
        closing = false
        failScriptCalls("The page closed before the script finished.")
        scriptFrames = []
        let open = dialogs
        dialogs = []
        containerDialog = nil
        blockedPopupURL = nil
        open.forEach { $0.dismiss() }
        observations = []
        statusByItem = [:]
        audioObservation = nil
        heldCapture = []
        if isPlayingAudio {
            isPlayingAudio = false
            host?.tabDidChange(self)
        }
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
    }

    private static func enableDeveloperExtras(_ preferences: WKPreferences) {
        let selector = NSSelectorFromString("_setDeveloperExtrasEnabled:")
        guard let method = class_getInstanceMethod(type(of: preferences), selector) else { return }
        typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method_getImplementation(method), to: Set.self)(preferences, selector, true)
    }

    /// Whether a navigation action came from a user gesture (WebKit SPI).
    /// Fails closed (false) if the selector is ever absent.
    private static func isUserInitiated(_ action: WKNavigationAction) -> Bool {
        let selector = NSSelectorFromString("_isUserInitiated")
        guard let method = class_getInstanceMethod(type(of: action), selector) else { return false }
        typealias Get = @convention(c) (AnyObject, Selector) -> ObjCBool
        return unsafeBitCast(method_getImplementation(method), to: Get.self)(action, selector).boolValue
    }

    private func makeWebView(configuration given: WKWebViewConfiguration?) -> WKWebView {
        let config: WKWebViewConfiguration
        if let given {
            config = given
        } else {
            config = WKWebViewConfiguration()
            config.websiteDataStore = AppState.shared.dataStore(for: containerID)
            config.applicationNameForUserAgent = UserAgent.suffix
            config.preferences.isElementFullscreenEnabled = true
            // Let window.open() reach createWebViewWith so Twinkle can gate
            // non-user-initiated pop-ups itself and tell the user instead of
            // WebKit silently dropping them.
            config.preferences.javaScriptCanOpenWindowsAutomatically = true
            // Media waits for a click; pages can't start sound or video themselves.
            config.mediaTypesRequiringUserActionForPlayback = .all
            if AppState.shared.isRecordings(containerID) {
                config.setURLSchemeHandler(RecordingsPage(), forURLScheme: RecordingPages.scheme)
            }
            let settings = AppState.shared.settings
            config.preferences.setMonospaceFont(settings.monospaceFont, size: settings.monospaceFontSize)
        }
        // WKWebViewConfiguration defaults to false regardless of system settings;
        // true matches Safari and follows macOS's "Show inline predictive text".
        config.allowsInlinePredictions = true
        Self.enableDeveloperExtras(config.preferences)
        Blocker.shared.register(config.userContentController)
        JSONViewer.install(config.userContentController)
        PageStyle.install(config.userContentController)
        FocusField.install(config.userContentController)

        let webView = TwinkleWebView(frame: NSRect(origin: .zero, size: host?.pageSize ?? .zero), configuration: config)
        if AppState.shared.allowsAppleScript(containerID) {
            ScriptFrames.install(config.userContentController, tab: self, webView: webView)
        }
        let handlerName = "twinkleContextMenu_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        let controller = config.userContentController
        controller.add(ContextMenuHandler(webView: webView), contentWorld: .defaultClient, name: handlerName)
        controller.addUserScript(WKUserScript(
            source: """
                window.addEventListener("contextmenu", function (event) {
                    if (!event.isTrusted) { return; }
                    var text = "";
                    var el = (event.composedPath && event.composedPath()[0]) || event.target;
                    var isField = el && (el.tagName === "TEXTAREA" || el.tagName === "INPUT");
                    if (isField) {
                        if (el.type !== "password" && typeof el.selectionStart === "number") {
                            var start = el.selectionStart, end = el.selectionEnd;
                            if (typeof start === "number" && typeof end === "number" && end > start) {
                                text = el.value.slice(start, end);
                            }
                        }
                    } else {
                        var sel = window.getSelection();
                        if (sel && !sel.isCollapsed) { text = sel.toString(); }
                    }
                    var link = el && el.closest && el.closest("a[href]");
                    window.webkit.messageHandlers["\(handlerName)"].postMessage({ text: text, link: link ? link.href : "" });
                }, true);
                """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            // Twinkle's own script world: the page can't see the handler,
            // or change what getSelection() and the like tell it.
            in: .defaultClient
        ))
        webView.onOpenInNewTab = { [weak self] url in
            guard let self else { return }
            self.host?.tab(self, open: url, inBackground: false)
        }
        webView.onInput = { [weak self] in self?.touched = true }
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        // Safari's Develop menu can attach Web Inspector to the page, and
        // right-click › Inspect Element opens it in Twinkle. The menu item
        // needs WebKit's developer extras, which are only private API; if
        // that's ever gone, Safari's Develop menu still works.
        webView.isInspectable = true

        let changed: (WKWebView) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.host?.tabDidChange(self)
            }
        }
        let captureChanged: (WKWebView) -> Void = { [weak self] v in
            changed(v)
            MainActor.assumeIsolated { self?.holdCapture() }
        }
        observations = [
            webView.observe(\.title) { [weak self] v, _ in
                changed(v)
                MainActor.assumeIsolated {
                    guard let self, !self.showingErrorPage, let url = v.url, let title = v.title else { return }
                    AppState.shared.recordTitle(title, for: url, container: self.containerID)
                }
            },
            webView.observe(\.url) { [weak self] v, _ in
                // Links, forms and pages that change their own address
                // (pushState) alike.
                MainActor.assumeIsolated {
                    if let self, self.touched { self.externalURL = nil }
                }
                changed(v)
            },
            webView.observe(\.isLoading) { v, _ in changed(v) },
            webView.observe(\.estimatedProgress) { v, _ in changed(v) },
            webView.observe(\.hasOnlySecureContent) { v, _ in changed(v) },
            webView.observe(\.cameraCaptureState) { v, _ in captureChanged(v) },
            webView.observe(\.microphoneCaptureState) { v, _ in captureChanged(v) },
        ]
        // `_isPlayingAudio` is WebKit SPI (Safari's speaker icon), observable
        // with KVO; there's no public equivalent that reports changes.
        audioObservation = KeyObserver(webView, "_isPlayingAudio") { [weak self] value in
            guard let self else { return }
            let playing = (value as? Bool) ?? false
            guard playing != self.isPlayingAudio else { return }
            self.isPlayingAudio = playing
            self.host?.tabDidChange(self)
        }
        return webView
    }

    // MARK: Navigation

    private static let webSchemes: Set<String> = ["http", "https", "about", "data", "blob", "file", "javascript"]

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        if action.targetFrame?.isMainFrame == true { lastNavigationEvent = Date() }
        if #available(macOS 27, *), action.targetFrame?.isMainFrame == true {
            // `Sec-GPC: 1` and `navigator.globalPrivacyControl`: asks sites
            // not to sell or share your data.
            preferences.globalPrivacyControlEnabled = true
        }
        decide(action, in: webView, preferences: preferences) { decisionHandler($0, preferences) }
    }

    private func decide(_ action: WKNavigationAction, in webView: WKWebView, preferences: WKWebpagePreferences,
                        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Recordings are only for tabs of their own, and those show nothing
        // else: a site you go to from one opens in the first container.
        let isRecording = action.request.url?.scheme?.lowercased() == RecordingPages.scheme
        if isRecording || AppState.shared.isRecordings(containerID) {
            let here = AppState.shared.isRecordings(containerID)
            decisionHandler(isRecording && here ? .allow : .cancel)
            if !isRecording, let url = action.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                host?.tab(self, open: url, inAssigned: AppState.shared.defaultContainer.id)
            }
            return
        }
        if action.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        guard let url = action.request.url else {
            decisionHandler(.allow)
            return
        }

        // mailto:, zoommtg:, etc. go to the app that handles them, after
        // asking, as Safari does: a page's script can "click" a link as
        // well as you can (and Slack goes there itself after sign-in, maybe
        // in the wrong container). Sites often do that from a hidden
        // iframe, so that counts when the page itself made the iframe go
        // there; an ad's frame sending itself to an app doesn't.
        let scheme = url.scheme?.lowercased() ?? ""
        // Folder grants apply to the entire process. A scriptable tab must
        // not borrow another tab's active grant to open a local document.
        if url.isFileURL, !errorPageLoading, AppState.shared.profile == nil,
           AppState.shared.allowsAppleScript(containerID) {
            decisionHandler(.cancel)
            if action.targetFrame?.isMainFrame == true {
                showError(URLError(.noPermissionsToReadFile, userInfo: [NSURLErrorFailingURLErrorKey: url]), in: webView)
            }
            return
        }
        if scheme == ErrorPage.grantFolderScheme {
            decisionHandler(.cancel)
            if showingErrorPage, let file = failedFile, canGrantFolderAccess,
               action.navigationType == .formSubmitted, Self.isUserInitiated(action),
               action.sourceFrame.isMainFrame, action.sourceFrame.webView === webView {
                chooseFolder(for: file, in: webView)
            }
            return
        }
        if scheme == ErrorPage.openAnywayScheme {
            decisionHandler(.cancel)
            // Only from the error page's own button, not from a page.
            if showingErrorPage, let blocked = blockedURL, action.navigationType == .formSubmitted,
               action.sourceFrame.isMainFrame, action.sourceFrame.webView === webView {
                letThroughHost = blocked.host()?.lowercased()
                // Still the same visit: the click doesn't count as going elsewhere.
                touched = false
                webView.load(URLRequest(url: blocked))
            }
            return
        }
        if scheme == ErrorPage.copyScheme {
            decisionHandler(.cancel)
            // Only from the error page's own button, not from a page.
            if showingErrorPage, action.navigationType == .formSubmitted,
               action.sourceFrame.isMainFrame, action.sourceFrame.webView === webView {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(errorPageText, forType: .string)
            }
            return
        }
        if scheme == ErrorPage.loadHTTPScheme {
            decisionHandler(.cancel)
            // Only from the warning page's own button, not from a page.
            if showingErrorPage, let http = insecureURL, let host = http.host()?.lowercased(),
               action.navigationType == .formSubmitted,
               action.sourceFrame.isMainFrame, action.sourceFrame.webView === webView {
                Self.httpOnlyHosts.insert(host)
                touched = false
                webView.load(URLRequest(url: http))
            }
            return
        }
        if scheme == ErrorPage.proceedInsecureScheme {
            decisionHandler(.cancel)
            // Only from the error page's own button, not from a page.
            if showingErrorPage, let insecure = certErrorURL, let key = certHost(for: insecure),
               action.navigationType == .formSubmitted,
               action.sourceFrame.isMainFrame, action.sourceFrame.webView === webView {
                Self.allowedInvalidCerts[key] = tlsErrorMessage ?? "TLS certificate error"
                touched = false
                webView.load(URLRequest(url: insecure))
            }
            return
        }
        if !Self.webSchemes.contains(scheme) {
            if action.navigationType == .linkActivated
                || action.targetFrame?.isMainFrame != false || action.sourceFrame.isMainFrame {
                askToOpen(url, from: action.sourceFrame.securityOrigin.host)
            }
            decisionHandler(.cancel)
            return
        }

        // ⌘-click and middle-click open a tab in the same container.
        let middleClick = action.buttonNumber == 2 || action.buttonNumber == 4
        if action.navigationType == .linkActivated, action.modifierFlags.contains(.command) || middleClick {
            if Address.mayOpenFromPage(url) {
                host?.tab(self, open: url, inBackground: !action.modifierFlags.contains(.shift))
            }
            decisionHandler(.cancel)
            return
        }

        if action.targetFrame?.isMainFrame == true {
            if action.navigationType == .backForward { externalURL = nil }
            if let upgrade, scheme == "http", url.host()?.lowercased() == upgrade.to.host()?.lowercased() {
                // The HTTPS site sent us back to HTTP: say so rather than go.
                decisionHandler(.cancel)
                self.upgrade = nil
                warnNoHTTPS(http: url, tried: upgrade.to, in: webView,
                            reason: "\(upgrade.to.host() ?? "The site") sent Twinkle back to its HTTP address.")
                return
            }
            let clean = withoutTrackingParameters(url, action: action)
            let url = clean ?? url
            if let assigned = assignedElsewhere(url, action: action) {
                host?.tab(self, open: url, inAssigned: assigned)
                decisionHandler(.cancel)
                return
            }
            if action.navigationType == .reload, showingErrorPage, let http = insecureURL,
               scheme == "https", url.host()?.lowercased() == http.host()?.lowercased() {
                // Reload on the HTTPS warning: HTTPS again, warning again if it fails.
                upgrade = (http, url)
            }
            if let https = httpsFirst(url, action: action) {
                decisionHandler(.cancel)
                var request = URLRequest(url: https, timeoutInterval: 10)
                request.mainDocumentURL = https
                webView.load(request)
                return
            }
            if let clean {
                var request = action.request
                request.url = clean
                request.mainDocumentURL = clean
                // WebKit ignores alternateRequest on a redirect, which looks
                // like any other load the page starts while loading: those
                // are cancelled and loaded again instead.
                if #available(macOS 27, *), !(action.navigationType == .other && webView.isLoading) {
                    preferences.alternateRequest = request
                } else {
                    decisionHandler(.cancel)
                    webView.load(request)
                    return
                }
            }
            if !errorPageLoading {
                clearTLSError()
            }
            let host = url.host()?.lowercased()
            Blocker.shared.tune(webView.configuration.userContentController, host: host,
                                letThrough: host != nil && host == letThroughHost)
        }
        decisionHandler(.allow)
    }

    /// Asks before a page sends you to an app, naming the app and the
    /// container. Nothing happens for a link no app handles (macOS would
    /// offer the App Store) or while the page is already asking.
    private func askToOpen(_ url: URL, from host: String) {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url),
              !dialogs.contains(where: { $0.isAppPrompt }) else { return }
        let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
        let site = host.isEmpty ? "This page" : host
        let container = AppState.shared.container(containerID).map { " in \($0.name)" } ?? ""
        let dialog = PageDialog(title: "Open \(name)?", message: "\(site)\(container) wants to open \(name).",
                                ok: "Open", cancel: "Don't Open") { ok in
            if ok { NSWorkspace.shared.open(url) }
        }
        dialog.isAppPrompt = true
        show(dialog)
    }

    /// The container `url` should open in instead of this tab's, if any.
    /// Only plain page loads move: not form posts, reloads or back/forward,
    /// and not pop-ups or sites you put in this container yourself. Nor
    /// does anything in a container AppleScript may drive, so a script's
    /// pages never land in a container it can't reach.
    private func assignedElsewhere(_ url: URL, action: WKNavigationAction) -> UUID? {
        guard !isPopup, !AppState.shared.allowsAppleScript(containerID), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              (action.request.httpMethod ?? "GET").uppercased() == "GET",
              ![.backForward, .reload, .formResubmitted, .formSubmitted].contains(action.navigationType),
              let assignment = AppState.shared.assignment(forHost: url.host()),
              assignment.container.id != containerID,
              assignment.site != exemptSite else { return nil }
        if staysInContainer, externalURL != nil, !touched {
            exemptSite = assignment.site
            return nil
        }
        return assignment.container.id
    }

    /// `url` without tracking parameters (`utm_source`, `fbclid`, …), for
    /// page loads but not form posts or back/forward, which load as they are.
    private func withoutTrackingParameters(_ url: URL, action: WKNavigationAction) -> URL? {
        guard (action.request.httpMethod ?? "GET").uppercased() == "GET",
              ![.backForward, .formResubmitted].contains(action.navigationType),
              AppState.shared.stripsTrackingParameters(on: url.host()) else { return nil }
        return TrackingParameters.clean(url)
    }

    /// The `https:` address to load instead of an `http:` page, like
    /// Chrome's HTTPS-First mode: links, typed addresses and redirects, but
    /// not form posts, reloads or back/forward, which load as they are. If
    /// HTTPS fails, or the site sends us back to `http:`, a warning page
    /// says so, with a button to load it over HTTP; after that its host
    /// isn't tried over HTTPS again until the next launch.
    private func httpsFirst(_ url: URL, action: WKNavigationAction) -> URL? {
        guard url.scheme?.lowercased() == "http", let host = url.host()?.lowercased() else {
            if url.scheme?.lowercased() != "https" { upgrade = nil }
            return nil
        }
        guard !Self.httpOnlyHosts.contains(host),
              (action.request.httpMethod ?? "GET").uppercased() == "GET",
              ![.backForward, .reload, .formResubmitted, .formSubmitted].contains(action.navigationType),
              let https = Address.httpsUpgrade(url) else { return nil }
        upgrade = (url, https)
        return https
    }

    /// Errors that mean the site doesn't do HTTPS (rather than that it's
    /// down, which HTTP wouldn't fix).
    private static let noHTTPSCodes: Set<Int> = tlsErrorCodes.union([
        NSURLErrorCannotConnectToHost,
        NSURLErrorNetworkConnectionLost,
        NSURLErrorTimedOut,
    ])

    /// After a failed HTTPS try, warns instead of loading the `http:`
    /// address it stood in for: someone on the network can make HTTPS fail
    /// on purpose, to see or change the page.
    private func warnAfterFailedUpgrade(_ error: NSError, in webView: WKWebView) -> Bool {
        guard let upgrade else { return false }
        self.upgrade = nil
        let failing = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL
        guard let host = upgrade.to.host()?.lowercased(),
              failing == nil || failing?.host()?.lowercased() == host,
              Self.isTLSError(error) || (error.domain == NSURLErrorDomain && Self.noHTTPSCodes.contains(error.code))
        else { return false }
        warnNoHTTPS(http: upgrade.from, tried: upgrade.to, in: webView, reason: error.localizedDescription)
        return true
    }

    /// The warning page for an `http:` address whose HTTPS didn't work, at
    /// the `https:` address tried (so Reload tries HTTPS again).
    private func warnNoHTTPS(http: URL, tried: URL, in webView: WKWebView, reason: String) {
        clearTLSError()
        errorPageLoading = true
        blockedURL = nil
        insecureURL = http
        certErrorURL = nil
        let page = ErrorPage.noHTTPS(http: http, reason: reason)
        errorPageText = page.text
        webView.loadHTMLString(page.html, baseURL: tried)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame {
            responseStatus = (response.response as? HTTPURLResponse)?.statusCode
        }
        if !response.canShowMIMEType {
            decisionHandler(.download)
            return
        }
        if response.isForMainFrame,
           let http = response.response as? HTTPURLResponse,
           let disposition = http.value(forHTTPHeaderField: "Content-Disposition"),
           disposition.lowercased().hasPrefix("attachment") {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        Downloads.shared.track(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        Downloads.shared.track(download)
    }

    /// Context menu downloads ("Download Image", "Download Linked File",
    /// etc.). WebKit creates the download directly without a navigation
    /// action and hands it to this private WKNavigationDelegate method.
    @objc(_webView:contextMenuDidCreateDownload:)
    func webView(_ webView: WKWebView, contextMenuDidCreateDownload download: WKDownload) {
        Downloads.shared.track(download)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        lastNavigationEvent = Date()
        fetchIcon()
    }

    private func fetchIcon() {
        guard let webView, !webView.isLoading, let page = webView.url,
              ["http", "https"].contains(page.scheme ?? "") else { return }
        webView.evaluateJavaScript(Favicons.linksScript) { [weak self] value, _ in
            let links = (value as? [[String]]) ?? []
            Favicons.shared.load(for: page, links: links, container: self?.containerID) { image in
                guard let self, let image, self.webView?.url?.host() == page.host() else { return }
                self.icon = image
                self.host?.tabDidChange(self)
            }
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        navigationID += 1
        lastNavigationEvent = Date()
        scriptFrames.removeAll { $0.registered < lastNavigationEvent }
        failScriptCalls("The page went to \(webView.url?.absoluteString ?? "another address") before the script finished. "
            + "Run it without waiting for the page to change (setTimeout(() => el.click()); return), then wait for the tab.")
        if !errorPageLoading { upgrade = nil }
        // The error page commits at the failed address: not a visit.
        showingErrorPage = errorPageLoading
        errorPageLoading = false
        requestedFileURL = nil
        if !showingErrorPage {
            failedFile = nil
            if webView.url?.isFileURL != true { folderAccess = nil }
            blockedURL = nil
            insecureURL = nil
            certErrorURL = nil
        }
        blockedPopupURL = nil
        dialogs.filter(\.isPopupPrompt).forEach { $0.dismiss() }
        if webView.url?.host()?.lowercased() != letThroughHost { letThroughHost = nil }
        if showingErrorPage {
            statusCode = nil
        } else if let item = webView.backForwardList.currentItem {
            if let status = responseStatus { statusByItem[item] = status }
            statusCode = statusByItem[item]
        } else {
            statusCode = responseStatus
        }
        responseStatus = nil
        Recorder.shared.committed(self, status: statusCode, problem: showingErrorPage ? errorPageText : nil)
        // The title saved for an unloaded or restored tab was the old page's:
        // a page without a <title> shows its host, not that.
        savedTitle = ""
        if !showingErrorPage {
            if let url = webView.url, let key = certHost(for: url), let reason = Self.allowedInvalidCerts[key] {
                hasTLSError = true
                tlsErrorMessage = reason
            } else {
                clearTLSError()
            }
            if let url = webView.url {
                AppState.shared.recordVisit(url, title: webView.title ?? "", container: containerID)
            }
        }
        // Each site's remembered zoom, applied as its page arrives.
        let zoom = AppState.shared.zoom(forHost: webView.url?.host())
        if abs(webView.pageZoom - zoom) > 0.001 { webView.pageZoom = zoom }
        // A new site: the old site's icon no longer applies.
        if let icon = webView.url.flatMap({ Favicons.shared.cached(for: $0, container: containerID) }) {
            self.icon = icon
        } else if webView.url?.host() != nil {
            icon = nil
        }
        host?.tabDidChange(self)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        lastNavigationEvent = Date()
        responseStatus = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        lastNavigationEvent = Date()
        let e = error as NSError
        if e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled { return }
        if warnAfterFailedUpgrade(e, in: webView) { return }
        showError(error, in: webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        lastNavigationEvent = Date()
        showError(error, in: webView)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if closing {
            host?.tabWantsClose(self)
            return
        }
        failScriptCalls("The page crashed before the script finished; it's loading again.")
        webView.reload()
    }

    private static let serverCertErrorCodes: Set<Int> = [
        NSURLErrorServerCertificateHasBadDate,
        NSURLErrorServerCertificateUntrusted,
        NSURLErrorServerCertificateHasUnknownRoot,
        NSURLErrorServerCertificateNotYetValid,
    ]

    private static let tlsErrorCodes: Set<Int> = serverCertErrorCodes.union([
        NSURLErrorSecureConnectionFailed,
        NSURLErrorClientCertificateRejected,
        NSURLErrorClientCertificateRequired,
    ])

    private static func isServerCertError(_ error: NSError) -> Bool {
        var current: NSError? = error
        var depth = 0
        while let e = current, depth < 5 {
            if e.domain == NSURLErrorDomain && serverCertErrorCodes.contains(e.code) {
                return true
            }
            if e.userInfo[NSURLErrorFailingURLPeerTrustErrorKey] != nil {
                return true
            }
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    private static func isTLSError(_ error: NSError) -> Bool {
        if isServerCertError(error) { return true }
        var current: NSError? = error
        var depth = 0
        while let e = current, depth < 5 {
            if e.domain == NSURLErrorDomain && tlsErrorCodes.contains(e.code) {
                return true
            }
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    private func certHost(for url: URL) -> CertHost? {
        guard url.scheme?.lowercased() == "https", let rawHost = url.host()?.lowercased(), !rawHost.isEmpty else {
            return nil
        }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return CertHost(container: containerID, host: host, port: url.port ?? 443)
    }

    private func showError(_ error: Error, in webView: WKWebView) {
        let e = error as NSError
        // Cancelled, interrupted by a download, or handled elsewhere.
        if e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled { return }
        if e.domain == "WebKitErrorDomain" && [102, 204].contains(e.code) { return }
        if Self.isTLSError(e) {
            hasTLSError = true
            tlsErrorMessage = e.localizedDescription
            host?.tabDidChange(self)
        }
        let failing = (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? requestedFileURL ?? webView.url
        let allowProceed = Self.isServerCertError(e) && failing.flatMap { certHost(for: $0) } != nil
        errorPageLoading = true
        blockedURL = ErrorPage.isBlocked(e) ? failing : nil
        insecureURL = nil
        certErrorURL = allowProceed ? failing : nil
        failedFile = failing?.isFileURL == true ? failing : nil
        let page = if let failedFile {
            ErrorPage.fileUnavailable(url: failedFile, canGrant: canGrantFolderAccess,
                                      scriptable: AppState.shared.profile == nil && AppState.shared.allowsAppleScript(containerID))
        } else {
            ErrorPage.failed(error: e, url: failing, allowProceed: allowProceed)
        }
        errorPageText = page.text
        webView.loadHTMLString(page.html, baseURL: failing)
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        let method = space.authenticationMethod
        if method == NSURLAuthenticationMethodServerTrust {
            let host = space.host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            let key = CertHost(container: containerID, host: host, port: space.port)
            if Self.allowedInvalidCerts[key] != nil, let trust = space.serverTrust {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
            return
        }
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM].contains(method) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        show(Dialogs.credentials(host: challenge.protectionSpace.host, realm: challenge.protectionSpace.realm) { creds in
            if let creds {
                completionHandler(.useCredential, URLCredential(user: creds.user, password: creds.password, persistence: .forSession))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        })
    }

    // MARK: UI

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let pageHost = webView.url?.host()
        let sourceHost = action.sourceFrame.securityOrigin.host
        let openerHost = sourceHost.isEmpty ? pageHost : sourceHost
        let allowed = Self.isUserInitiated(action)
            || AppState.shared.allowsPopups(on: pageHost)
            || (openerHost != pageHost && AppState.shared.allowsPopups(on: openerHost))
        guard allowed else {
            handleBlockedPopup(action.request.url, from: pageHost ?? openerHost)
            return nil
        }
        // WebKit blocks web-initiated top-level navigations to data: URLs
        // (such as "Open Image in New Window" on an inline data: image) with
        // "Frame load interrupted", leaving a popup tab blank. Loading it as
        // a browser-initiated navigation in a new tab works; only for
        // images, though, as WebKit has its reasons for the rest.
        if let url = action.request.url, url.scheme?.lowercased() == "data" {
            if Address.mayOpenFromPage(url) { host?.tab(self, open: url, inBackground: false) }
            return nil
        }
        return host?.tab(self, popupWith: configuration)
    }

    /// Takes the remembered blocked pop-up URL (for Tools › Open Blocked Pop-up)
    /// and dismisses any open pop-up prompt on this tab.
    func takeBlockedPopupURL() -> URL? {
        guard let url = blockedPopupURL else { return nil }
        blockedPopupURL = nil
        dialogs.filter(\.isPopupPrompt).forEach { $0.dismiss() }
        return url
    }

    private func handleBlockedPopup(_ url: URL?, from host: String?) {
        let openable: URL? = url.flatMap { u in
            guard let scheme = u.scheme?.lowercased(),
                  ["http", "https", "data"].contains(scheme),
                  Address.mayOpenFromPage(u) else { return nil }
            return u
        }
        if let openable { blockedPopupURL = openable }

        // Don't ambush the user from a background tab or stack multiple prompts.
        guard webView?.window != nil, !dialogs.contains(where: { $0.isPopupPrompt }) else { return }
        let site = host.flatMap { $0.isEmpty ? nil : $0 } ?? "This page"

        if let openable {
            let address = openable.absoluteString
            let shown = address.count > 160 ? String(address.prefix(160)) + "…" : address
            let dialog = PageDialog(title: "Allow pop-up?", message: "\(site) wants to open \(shown).",
                                    ok: "Open", cancel: "Don't Open") { [weak self] ok in
                guard let self, ok else { return }
                if self.blockedPopupURL == openable { self.blockedPopupURL = nil }
                self.host?.tab(self, open: openable, inBackground: false)
            }
            dialog.isPopupPrompt = true
            show(dialog)
        } else if let host, !host.isEmpty {
            let siteKey = Hosts.siteKey(host)
            let dialog = PageDialog(title: "Pop-up blocked",
                                    message: "\(site) tried to open a blank pop-up. Allow pop-ups for \(siteKey) and try again?",
                                    ok: "Allow Pop-ups", cancel: "Don't Allow") { ok in
                guard ok else { return }
                AppState.shared.setAllowPopups(true, forHost: host)
                Status.show("Allowed pop-ups for \(siteKey). Try again.")
            }
            dialog.isPopupPrompt = true
            show(dialog)
        }
    }

    /// The download button of WebKit's PDF viewer. It calls this private
    /// WKUIDelegate method (Safari implements it) and does nothing without it.
    @objc(_webView:saveDataToFile:suggestedFilename:mimeType:originatingURL:)
    func webView(_ webView: WKWebView, saveDataToFile data: Data, suggestedFilename: String,
                 mimeType: String?, originatingURL: URL?) {
        Downloads.shared.save(data, suggestedFilename: suggestedFilename, source: originatingURL, from: webView)
    }

    /// File › Print: the system print panel, with its own PDF button. Only
    /// for the tab on screen, so a background tab can't bring it up.
    func printPage() {
        guard let webView, let window = host?.window, webView.window === window, window.attachedSheet == nil else { return }
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        let operation = webView.printOperation(with: info)
        operation.jobTitle = title
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        // Without a frame WebKit prints blank pages.
        operation.view?.frame = webView.bounds
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// `window.print()`: the page asks to be printed, as Safari would show
    /// the print sheet. WKUIDelegate SPI; the frame is ignored, the whole
    /// page prints.
    @objc(_webView:printFrame:pdfFirstPageSize:completionHandler:)
    func webView(_ webView: WKWebView, printFrame frame: NSObject?, pdfFirstPageSize: CGSize,
                 completionHandler: @escaping () -> Void) {
        printPage()
        completionHandler()
    }

    @objc(_webView:printFrame:)
    func webView(_ webView: WKWebView, printFrame frame: NSObject?) {
        printPage()
    }

    /// The link under the pointer, as WebKit tells Safari for its status
    /// bar. WKUIDelegate SPI; the hit test result is a `_WKHitTestResult`.
    @objc(_webView:mouseDidMoveOverElement:withFlags:userInfo:)
    func webView(_ webView: WKWebView, mouseDidMoveOverElement hit: NSObject?,
                 withFlags flags: NSEvent.ModifierFlags, userInfo: NSObject?) {
        host?.tab(self, hoversLink: hit?.value(forKey: "absoluteLinkURL") as? URL)
    }

    func webViewDidClose(_ webView: WKWebView) {
        host?.tabWantsClose(self)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        show(Dialogs.alert(message, from: frame.securityOrigin.host, done: completionHandler))
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        show(Dialogs.confirm(message, from: frame.securityOrigin.host, done: completionHandler))
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        show(Dialogs.prompt(prompt, defaultText: defaultText, from: frame.securityOrigin.host, done: completionHandler))
    }

    /// `beforeunload`: the page asks whether to leave, on navigation or tab
    /// close. WKUIDelegate SPI; the page's own message is ignored, as other
    /// browsers do.
    @objc(_webView:runBeforeUnloadConfirmPanelWithMessage:initiatedByFrame:completionHandler:)
    func webView(_ webView: WKWebView, runBeforeUnloadConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        show(Dialogs.leavePage(from: frame.securityOrigin.host) { [weak self] leave in
            if !leave { self?.closing = false }
            completionHandler(leave)
        })
        host?.tabNeedsAttention(self)
    }

    /// A `_tryClose` check is waiting on the page's `beforeunload` handler.
    private var closing = false

    /// Whether a `beforeunload` confirmation dialog is currently up.
    var hasBeforeUnloadDialog: Bool { dialogs.contains(where: \.isBeforeUnload) }

    /// Whether closing this tab should tear it down right away instead of
    /// asking `beforeunload`: nothing loaded, an error page, a JS dialog
    /// already up (including `beforeunload`, so a second Close Tab closes it),
    /// or a close check already in flight.
    var shouldCloseImmediately: Bool {
        webView == nil || isBlank || showingErrorPage || closing || dialogs.contains { $0.fromScript != nil }
    }

    /// Asks WebKit whether the page can close right away. Returns `true` if
    /// it can (nothing loaded, a JS dialog is already up, a close check is
    /// already in flight, or WebKit says no `beforeunload` handler needs to
    /// run). Returns `false` while `beforeunload` is running; if the page
    /// allows closing, WebKit calls `webViewDidClose(_:)`.
    func tryClose() -> Bool {
        guard let webView, !shouldCloseImmediately else { return true }
        let selector = NSSelectorFromString("_tryClose")
        guard webView.responds(to: selector) else { return true }
        typealias TryClose = @convention(c) (AnyObject, Selector) -> ObjCBool
        let fn = unsafeBitCast(webView.method(for: selector), to: TryClose.self)
        if fn(webView, selector).boolValue { return true }
        closing = true
        return false
    }

    /// Focus First Field: the one last typed in, else the first.
    func focusFirstField() {
        guard let webView, dialogs.isEmpty, !webView.subviews.contains(where: { $0 is HintsOverlay }) else { return }
        webView.window?.makeFirstResponder(webView)
        FocusField.focus(in: webView)
    }

    /// Follow Link: type a link's or field's text to click or focus it.
    func showHints() {
        guard let webView, dialogs.isEmpty, !webView.subviews.contains(where: { $0 is HintsOverlay }) else { return }
        touched = true
        Hints.show(in: webView) { [weak self] url in
            guard let self else { return }
            self.host?.tab(self, open: url, inBackground: true)
        }
    }

    // MARK: Page dialogs

    /// The page's alerts and sign-ins waiting for an answer; the first is
    /// on screen, over this tab's page only.
    private var dialogs: [PageDialog] = []
    var dialogTitle: String? { dialogs.first?.title }
    /// The page's own alert, confirm or prompt on screen, for AppleScript.
    var scriptDialog: PageDialog? { dialogs.first.flatMap { $0.fromScript != nil ? $0 : nil } }

    /// What should have the keyboard when this tab is in front.
    var pageResponder: NSView? {
        guard let dialog = dialogs.first else { return webView }
        return dialog.focus ?? dialog
    }

    /// Over the still empty page: the containers, numbered as in their
    /// menus. Escape closes the tab.
    private func askContainer() {
        let containers = AppState.shared.containers
        let list = ChoiceList(containers.map { .init(title: $0.name, image: .dot(NSColor(hex: $0.color), size: 14)) })
        let site = pendingURL?.host() ?? "This link"
        list.setAccessibilityLabel("Container to open \(site) in")
        if let host = pendingURL?.host() {
            let tip = "This container already has cookies or site data for \(site)"
            let badge = NSImage.cookie(size: 15, description: tip)
            for (row, id) in containers.map(\.id).enumerated() {
                AppState.shared.hasSiteData(forHost: host, in: id) { [weak list] hasData in
                    if hasData { list?.setBadge(badge, toolTip: tip, at: row) }
                }
            }
        }
        let dialog = PageDialog(title: "Open in which container?", message: "\(site) looks like a sign-in, opened by another app.",
                                choices: list, ok: "Open", cancel: nil) { [weak self] ok in
            // Not when the tab closes or goes elsewhere with it still up.
            guard let self, self.containerDialog != nil else { return }
            self.containerDialog = nil
            if !ok {
                self.host?.tabWantsClose(self)
            } else if containers.indices.contains(list.selectedRow), containers[list.selectedRow].id != self.containerID {
                self.host?.tab(self, openIn: containers[list.selectedRow].id)
            } else {
                self.asksContainer = false
                self.staysInContainer = true
                self.touched = false
                self.loadPending()
            }
        }
        containerDialog = dialog
        show(dialog)
    }

    private func stopAskingContainer() {
        asksContainer = false
        let dialog = containerDialog
        containerDialog = nil
        dialog?.dismiss()
    }

    private func show(_ dialog: PageDialog) {
        // WebKit holds back a script's result while the page waits on its
        // dialog, even a script that finished first, and the caller can't
        // answer it while it waits for that result.
        if let message = dialog.fromScript {
            failScriptCalls("The page showed a dialog (\(message)) before the script's result came back, and holds it "
                + "until the dialog is answered: answer dialog true (or false, or the text for a prompt) in the tab.", expected: true)
        }
        dialog.onFinish = { [weak self, weak dialog] in
            guard let self, let dialog else { return }
            self.dialogFinished(dialog)
        }
        dialogs.append(dialog)
        if dialogs.count == 1 { attach(dialog) }
        host?.tabDidChange(self)
    }

    private func attach(_ dialog: PageDialog) {
        guard let webView else { return dialog.dismiss() }
        dialog.frame = webView.bounds
        dialog.autoresizingMask = [.width, .height]
        webView.addSubview(dialog)
        // In the window only while the tab is in front.
        webView.window?.makeFirstResponder(dialog.focus ?? dialog)
    }

    private func dialogFinished(_ dialog: PageDialog) {
        let window = dialog.window
        let hadFocus = (window?.firstResponder as? NSView)?.isDescendant(of: dialog) ?? false
        dialog.removeFromSuperview()
        dialogs.removeAll { $0 === dialog }
        if let next = dialogs.first, next.superview == nil {
            attach(next)
        } else if hadFocus, let webView {
            window?.makeFirstResponder(webView)
        }
        host?.tabDidChange(self)
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true
        if let window = host?.window {
            panel.beginSheetModal(for: window) { completionHandler($0 == .OK ? panel.urls : nil) }
        } else {
            completionHandler(panel.runModal() == .OK ? panel.urls : nil)
        }
    }

    /// Camera and microphone: no prompt, only on sites allowed in Tools or
    /// settings.json. A frame from another site needs its own site allowed
    /// as well as the page's. Location and notifications don't exist here:
    /// the app has no location entitlement and WKWebView offers no web
    /// notifications by default.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let kinds: [CaptureKind] = type == .camera ? [.camera] : type == .microphone ? [.microphone] : CaptureKind.allCases
        let page = origin.host, asking = frame.securityOrigin.host
        let grants = kinds.map { CaptureGrant(kind: $0, page: page, frame: asking) }
        let refused = grants.filter { !isAllowed($0) }.map(\.kind)
        guard refused.isEmpty else {
            decisionHandler(.deny)
            // Quietly from the background.
            if webView.window != nil { tellRefused(refused, page: page, frame: asking) }
            return
        }
        captureGrants.formUnion(grants)
        decisionHandler(.grant)
    }

    /// Screen sharing: always no. Without this private WKUIDelegate method
    /// WebKit doesn't refuse, but shows macOS's own picker.
    @objc(_webView:requestDisplayCapturePermissionForOrigin:initiatedByFrame:withSystemAudio:decisionHandler:)
    func webView(_ webView: WKWebView, requestDisplayCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, withSystemAudio: Bool,
                 decisionHandler: @escaping (Int) -> Void) {
        decisionHandler(0)  // WKDisplayCapturePermissionDecisionDeny
    }

    private func isAllowed(_ grant: CaptureGrant) -> Bool {
        [grant.page, grant.frame].allSatisfy { AppState.shared.allows(grant.kind, on: $0, in: containerID) }
    }

    private func tellRefused(_ kinds: [CaptureKind], page: String, frame: String) {
        let short = kinds.count > 1 ? "Camera, mic refused" : "\(kinds[0].title) refused"
        let wanted = "asked for \(CaptureKind.describe(kinds))"
        if AppState.shared.allowsAppleScript(containerID) {
            Status.show(short, detail: "\(page) \(wanted), which containers open to AppleScript never get.")
        } else if let kind = kinds.first(where: { !AppState.shared.allows($0, on: page, in: containerID) }) {
            Status.show(short, detail: "\(page) \(wanted). To allow: Tools › Allow \(kind.title) for This Site.")
        } else {
            Status.show(short, detail: "\(frame.isEmpty ? "A frame" : frame) in \(page) \(wanted). To allow, add its domain in settings.json.")
        }
    }

    func captureState(_ kind: CaptureKind) -> WKMediaCaptureState {
        (kind == .camera ? webView?.cameraCaptureState : webView?.microphoneCaptureState) ?? .none
    }

    /// Stops what the page is recording once settings.json no longer allows
    /// it. WebKit forgets its grants too, so the page has to ask again.
    func stopDisallowedCapture() {
        guard let host = webView?.url?.host() else { return }
        let revoked = captureGrants.filter { $0.page == host && !isAllowed($0) }
        captureGrants.subtract(revoked)
        Set(revoked.map(\.kind)).forEach { setCaptureState($0, .none) }
    }

    /// Only the tab in front of its window may see or hear you: the camera
    /// and microphone are muted while another tab is, and come back with
    /// this one. Muted, not stopped, so that a call carries on. Called when
    /// the window's tab changes, and when capture starts (it may have been
    /// asked for just before you left).
    func holdCapture() {
        let inFront = host?.current === self
        for kind in CaptureKind.allCases {
            if !inFront, captureState(kind) == .active {
                heldCapture.insert(kind)
                setCaptureState(kind, .muted)
            } else if inFront, heldCapture.remove(kind) != nil {
                setCaptureState(kind, .active)
            }
        }
    }

    private func setCaptureState(_ kind: CaptureKind, _ state: WKMediaCaptureState) {
        switch kind {
        case .camera: webView?.setCameraCaptureState(state)
        case .microphone: webView?.setMicrophoneCaptureState(state)
        }
    }
}

/// A page was let use the camera or microphone, itself or in a frame.
private struct CaptureGrant: Hashable {
    let kind: CaptureKind
    let page: String
    let frame: String
}

enum UserAgent {
    /// WKWebView's default user agent lacks the `Version/… Safari/…` part,
    /// and some sites treat it as an unknown browser without it. Taken from
    /// the installed Safari so it stays current.
    static let suffix: String = {
        let plist = URL(fileURLWithPath: "/Applications/Safari.app/Contents/Info.plist")
        let info = NSDictionary(contentsOf: plist)
        let version = info?["CFBundleShortVersionString"] as? String ?? "18.0"
        return "Version/\(version) Safari/605.1.15"
    }()
}

struct ErrorPage {
    let html: String
    /// The same message as plain text, for the Copy button.
    let text: String

    /// Where the blocked page's Open Once button goes; the tab acts on it.
    static let openAnywayScheme = "twinkle-open-once"
    /// Where the HTTPS warning's Load over HTTP button goes.
    static let loadHTTPScheme = "twinkle-load-http"
    /// Where the invalid-certificate error page's Proceed anyway button goes.
    static let proceedInsecureScheme = "twinkle-proceed-insecure"
    /// Where every error page's Copy button goes. Not the page's own script:
    /// WebKit has no navigator.clipboard on `http:` pages.
    static let copyScheme = "twinkle-copy-error"
    static let grantFolderScheme = "twinkle-grant-folder"

    static func isBlocked(_ error: NSError) -> Bool {
        error.domain == "WebKitErrorDomain" && error.code == 104
    }

    static func failed(error: NSError, url: URL?, allowProceed: Bool = false) -> ErrorPage {
        let blocked = isBlocked(error)
        let heading = blocked ? "Blocked by the ad blocker" : "Can't open this page"
        let detail = blocked
            ? "This address is on one of your filter lists. Tools › Turn Off Ad Blocking for This Site always lets it through."
            : error.localizedDescription
        let button: String
        if blocked, url != nil {
            button = "<form action=\"\(openAnywayScheme):\"><button>Open Once</button></form>"
        } else if allowProceed, url != nil {
            button = "<form action=\"\(proceedInsecureScheme):\"><button>Proceed anyway</button></form>"
        } else {
            button = ""
        }
        return page(heading: heading, detail: detail, url: url, button: button)
    }

    static func fileUnavailable(url: URL, canGrant: Bool, scriptable: Bool) -> ErrorPage {
        let button = canGrant
            ? "<form action=\"\(grantFolderScheme):\"><button>Grant explicit access to folder</button></form>"
            : ""
        let reason = scriptable
            ? "Containers open to AppleScript can't open local files."
            : "Twinkle needs permission to read files outside its sandbox."
        return page(heading: "Can't open this file",
                    detail: reason + " Serve this page with a small static server, then open its http://localhost address in Twinkle.",
                    url: url, button: button)
    }

    /// An `http:` page whose HTTPS didn't work, as Chrome's HTTPS-First mode
    /// warns.
    static func noHTTPS(http: URL, reason: String) -> ErrorPage {
        let host = http.host(percentEncoded: false) ?? "This site"
        return page(heading: "\(host) doesn't support a secure connection",
                    detail: "Over HTTP, anyone on the network can see and change this page, and what you send it. \(reason)",
                    url: http, button: "<form action=\"\(loadHTTPScheme):\"><button>Load over HTTP</button></form>")
    }

    private static func page(heading: String, detail: String, url: URL?, button: String) -> ErrorPage {
        let address = url?.absoluteString ?? ""
        let copy = "<form action=\"\(copyScheme):\"><button onclick=\"this.textContent = 'Copied'\">Copy</button></form>"
        let html = """
        <!doctype html><meta charset="utf-8"><title>\(escape(heading))</title>
        <style>
        :root { color-scheme: light dark; }
        /* Right under the address, about where its text starts, so that a
           small screenshot gets both. */
        body { font: 14px -apple-system, system-ui; margin: 0; }
        main { max-width: 34em; padding: 10px 16px 16px min(172px, 17vw); }
        h1 { font-size: 20px; font-weight: 600; margin: 0 0 .5em; }
        p { color: color-mix(in srgb, CanvasText 70%, Canvas); line-height: 1.5; margin: .3em 0; overflow-wrap: anywhere; }
        form { display: inline-block; margin: 1em .5em 0 0; }
        button { font: inherit; padding: .3em 1em; }
        </style>
        <main><h1>\(escape(heading))</h1><p>\(escape(detail))</p><p>\(escape(address))</p>\(button)\(copy)</main>
        """
        return ErrorPage(html: html, text: [heading, detail, address].filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

extension WKPreferences {
    /// The font for `monospace`, which plain text and the JSON viewer use.
    /// WebKit only has this as a private setting (Safari's own preferences
    /// use it); if it's ever gone, pages keep WebKit's default.
    func setMonospaceFont(_ family: String, size: Double) {
        let familySetter = NSSelectorFromString("_setFixedPitchFontFamily:")
        if responds(to: familySetter) { perform(familySetter, with: family) }
        let sizeSetter = NSSelectorFromString("_setDefaultFixedPitchFontSize:")
        guard let method = class_getInstanceMethod(WKPreferences.self, sizeSetter),
              let encoding = method_getTypeEncoding(method) else { return }
        // The argument's type, from an encoding like "v24@0:8d16".
        let argument = String(cString: encoding).filter { !$0.isNumber }.dropFirst(3).first
        let imp = method_getImplementation(method)
        switch argument {
        case "d":
            typealias Setter = @convention(c) (AnyObject, Selector, Double) -> Void
            unsafeBitCast(imp, to: Setter.self)(self, sizeSetter, size)
        case "Q", "q", "L", "l", "I", "i":
            typealias Setter = @convention(c) (AnyObject, Selector, Int) -> Void
            unsafeBitCast(imp, to: Setter.self)(self, sizeSetter, Int(size))
        default:
            return
        }
    }
}

/// KVO on a key that has no Swift key path (WebKit SPI); stops observing
/// when released.
final class KeyObserver: NSObject {
    private weak var object: NSObject?
    private let key: String
    private let changed: @MainActor (Any?) -> Void

    init?(_ object: NSObject, _ key: String, changed: @escaping @MainActor (Any?) -> Void) {
        guard object.responds(to: NSSelectorFromString(key)) else { return nil }
        self.object = object
        self.key = key
        self.changed = changed
        super.init()
        object.addObserver(self, forKeyPath: key, options: [.initial, .new], context: nil)
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                           change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        let value = change?[.newKey] as? Bool
        MainActor.assumeIsolated { changed(value) }
    }

    deinit {
        object?.removeObserver(self, forKeyPath: key)
    }
}
