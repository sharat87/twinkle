import AppKit
import CryptoKit
import TwinkleCore
import WebKit

extension Notification.Name {
    static let settingsChanged = Notification.Name("TwinkleSettingsChanged")
    static let containersChanged = Notification.Name("TwinkleContainersChanged")
    static let status = Notification.Name("TwinkleStatus")
}

/// Settings, containers and the data store for each container. settings.json
/// (which holds the containers too) is read again whenever the app comes to the front, so editing them in a text
/// editor takes effect as soon as you switch back.
@MainActor
final class AppState {
    static let shared = AppState()

    let files: FileStore
    private(set) var settings = Settings()
    private(set) var containers: [Container] = []

    private var settingsDate: Date?
    private var settingsBroken = false
    private var stores: [UUID: WKWebsiteDataStore] = [:]

    static let settingsFile = "settings.json"
    static let sessionFile = "session.json"

    /// Set by `--profile <folder>`: a separate Twinkle, for testing, that
    /// keeps everything in that folder and nothing in the usual one. Its web
    /// data stores and compiled filter lists are its own too, and the debug
    /// notifications it listens for carry the folder's path.
    let profile: String?
    /// A random id kept in the profile folder; WebKit's data stores for the
    /// profile are derived from it, so a deleted folder starts afresh.
    private var profileID: UUID?

    private init() {
        do {
            if let path = Self.profileArgument() {
                let url = URL(fileURLWithPath: Home.expand(path)).standardizedFileURL
                files = try FileStore(directory: url)
                profile = Self.realPath(url.path)
                profileID = Self.loadProfileID(files)
            } else {
                let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                files = try FileStore(directory: support.appendingPathComponent("Twinkle", isDirectory: true))
                profile = nil
            }
        } catch {
            fatalError("Can't create Twinkle's folder: \(error)")
        }
        Self.lockOrExit(files.url(Self.lockFile))
        reload()
    }

    /// Held, never written, for as long as Twinkle runs: two copies on the
    /// same data would overwrite each other's session and history. build.sh
    /// also finds a profile's copy by it (lsof), since a restarted one has no
    /// `--profile` argument to go by.
    static let lockFile = "instance.lock"

    private static func lockOrExit(_ url: URL) {
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let alert = NSAlert()
            alert.messageText = "Twinkle is already running"
            alert.informativeText = "Another copy is using \(url.deletingLastPathComponent().path)."
            alert.runModal()
            exit(1)
        }
    }

    /// `--profile <folder>` or `--profile=<folder>`.
    static func profileArgument() -> String? {
        if let handoff = Relaunch.handoff { return handoff }
        let args = CommandLine.arguments
        for (i, arg) in args.enumerated() {
            if arg == "--profile", i + 1 < args.count { return args[i + 1] }
            if arg.hasPrefix("--profile=") { return String(arg.dropFirst("--profile=".count)) }
        }
        // LaunchServices strips `--args` when `open` is called from inside a
        // Seatbelt sandbox; `build.sh --unsafe` records the profile in Info.plist.
        if Integrity.isUnsafeBuild,
           let bundled = Bundle.main.object(forInfoDictionaryKey: "TwinkleProfile") as? String,
           !bundled.isEmpty {
            return bundled
        }
        return nil
    }

    private static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func loadProfileID(_ files: FileStore) -> UUID {
        let name = "profile-id"
        if let text = try? String(contentsOf: files.url(name), encoding: .utf8),
           let id = UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return id
        }
        let id = UUID()
        try? (id.uuidString + "\n").write(to: files.url(name), atomically: true, encoding: .utf8)
        return id
    }

    /// A profile's own id for a container's store, so a profile never
    /// shares cookies with the usual Twinkle, even when its settings.json was
    /// copied from there.
    private func storeID(_ container: UUID) -> UUID {
        guard let profileID else { return container }
        let key = profileID.uuidString + container.uuidString
        var bytes = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return NSUUID(uuidBytes: bytes) as UUID
    }

    /// Reads settings.json again if it changed on disk. A missing file is
    /// written out with defaults so there is something to edit.
    func reload() {
        if !files.exists(Self.settingsFile) { try? files.write(SettingsFile().encoded(), to: Self.settingsFile) }

        let date = files.modificationDate(Self.settingsFile)
        guard date != settingsDate else { return }
        settingsDate = date
        let loaded: SettingsFile
        do {
            loaded = try SettingsFile.decode(Data(contentsOf: files.url(Self.settingsFile)))
        } catch {
            settingsBroken = true
            Status.show("settings.json has an error and was not applied: \(Self.describe(error))", sticky: true)
            return
        }
        settingsBroken = false
        if loaded.settings != settings || loaded.domains != domains {
            settings = loaded.settings
            domains = loaded.domains
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
        }
        containersLoaded = true
        if loaded.containers != containers {
            containers = loaded.containers
            NotificationCenter.default.post(name: .containersChanged, object: nil)
        }
    }

    /// Writes settings.json with what's changed, unless it has an error: a
    /// typo in a hand-edited file is reported, never overwritten.
    private func save(settings: Settings? = nil, containers: [Container]? = nil, domains: Domains? = nil) -> Bool {
        guard !settingsBroken else {
            Status.show("Fix settings.json first; Twinkle won't overwrite it while it has an error.", sticky: true)
            return false
        }
        let file = SettingsFile(settings: settings ?? self.settings, containers: containers ?? self.containers,
                                domains: domains ?? self.domains)
        // Nothing changes unless it's written: two containers with one name
        // can't be, as names are the keys of "containers".
        do {
            try files.write(file.encoded(), to: Self.settingsFile)
        } catch {
            Status.show("Couldn't save settings.json: \(error.localizedDescription)", sticky: true)
            return false
        }
        if let settings { self.settings = settings }
        if let containers { self.containers = containers }
        if let domains { self.domains = domains }
        settingsDate = files.modificationDate(Self.settingsFile)
        return true
    }

    // MARK: Containers

    /// The containers in settings.json were read without an error at least
    /// once. Until then there are none (settings.json has an error).
    private(set) var containersLoaded = false

    /// Deletes the WebKit data stores (cookies, storage, cache) of containers
    /// no longer in settings.json, and of old test profiles. Only the usual
    /// Twinkle does this, at launch, and only once settings.json has been
    /// read cleanly, so a broken file never costs a container its cookies.
    func removeOrphanedStores() async {
        guard profile == nil, containersLoaded else { return }
        let keep = Set(containers.map(\.id))
        var removed = 0
        for id in await WKWebsiteDataStore.allDataStoreIdentifiers where !keep.contains(id) {
            if (try? await WKWebsiteDataStore.remove(forIdentifier: id)) != nil { removed += 1 }
        }
        if removed > 0 { Status.show("Removed the cookies and site data of \(removed) deleted container\(removed == 1 ? "" : "s").") }
    }

    func container(_ id: UUID?) -> Container? {
        guard let id else { return nil }
        return containers.first { $0.id == id } ?? temporaries.first { $0.id == id }
    }

    /// Where tabs open unless a site or bookmark says otherwise: the first
    /// container in settings.json. While settings.json has had an error since
    /// launch there are no containers, and a temporary one stands in.
    var defaultContainer: Container {
        if let first = containers.first { return first }
        if let stand = standIn, isTemporary(stand.id) { return stand }
        let stand = newTemporaryContainer()
        standIn = stand
        return stand
    }

    private var standIn: Container?

    /// The container a tab from session.json goes back into: its own, or the
    /// first one when its container is gone (or it's from before every tab
    /// had one). Its own as long as settings.json can't be read.
    func restoredContainer(_ id: UUID?) -> UUID {
        if let id, !containersLoaded || containers.contains(where: { $0.id == id }) { return id }
        return defaultContainer.id
    }

    /// The container a site always opens in, from `domains`.
    func assignment(forHost host: String?) -> (container: Container, site: String)? {
        domains.assignment(forHost: host, in: containers)
    }

    /// Makes `host`'s site always open in the container called `name` (nil:
    /// in whatever container the tab is in) and saves settings.json.
    func assign(host: String, toContainerNamed name: String?) {
        var changed = domains
        changed.setContainer(name, forHost: host)
        _ = save(domains: changed)
    }

    @discardableResult
    private func saveContainers(_ list: [Container]) -> Bool {
        guard save(containers: list) else { return false }
        NotificationCenter.default.post(name: .containersChanged, object: nil)
        return true
    }

    // MARK: Temporary containers

    /// Containers that live only in memory: their cookies and storage are
    /// never written to disk and are gone once their last tab closes. Their
    /// tabs aren't saved in the session.
    private(set) var temporaries: [Container] = []
    private var temporaryCount = 0

    /// Temporary containers made by AppleScript's `new tab`, which scripts
    /// may use; your own temporary containers stay out of their reach.
    private(set) var scriptTemporaries: Set<UUID> = []

    func newScriptTemporaryContainer() -> Container {
        let container = newTemporaryContainer()
        scriptTemporaries.insert(container.id)
        return container
    }

    /// AppleScript may open, change, close and run JavaScript in this
    /// container's tabs: `appleScriptEnabled` in settings.json, or a
    /// temporary container a script made.
    func allowsAppleScript(_ id: UUID?) -> Bool {
        guard let id else { return false }
        return scriptTemporaries.contains(id) || containers.first { $0.id == id }?.appleScriptEnabled == true
    }

    func newTemporaryContainer() -> Container {
        temporaryCount += 1
        let container = Container(name: "Temporary \(temporaryCount)", color: "#8E8E93")
        temporaries.append(container)
        return container
    }

    /// Where Tools › Agent Recordings opens: a temporary container of its
    /// own, for nothing else (Tab.decide), that scripts can't drive, so an
    /// agent never gets to read recordings.
    var recordingsContainer: Container {
        if let container = recordings, isTemporary(container.id) { return container }
        let container = Container(name: "Agent Recordings", color: "#8E8E93")
        temporaries.append(container)
        recordings = container
        return container
    }

    private var recordings: Container?

    func isRecordings(_ id: UUID) -> Bool { recordings?.id == id }

    func isTemporary(_ id: UUID?) -> Bool {
        guard let id else { return false }
        return temporaries.contains { $0.id == id }
    }

    /// Forgets a temporary container, and with it its data store.
    func releaseTemporary(_ id: UUID) {
        temporaries.removeAll { $0.id == id }
        scriptTemporaries.remove(id)
        stores[id] = nil
    }

    /// nil when settings.json has an error, so the container couldn't be
    /// saved, or there's already a container by that name.
    func addContainer(named name: String) -> Container? {
        if containers.contains(where: { $0.name.lowercased() == name.lowercased() }) {
            Status.show("There's already a container called \(name).")
            return nil
        }
        let list = ContainerList(containers: containers)
        let container = Container(name: name, color: list.nextColor())
        return saveContainers(containers + [container]) ? container : nil
    }

    /// The cookie jar, storage and cache for a container. One instance per
    /// container, shared by all its tabs, so they also share a network process.
    func dataStore(for id: UUID) -> WKWebsiteDataStore {
        if let store = stores[id] { return store }
        let store = isTemporary(id) ? WKWebsiteDataStore.nonPersistent() : WKWebsiteDataStore(forIdentifier: storeID(id))
        stores[id] = store
        return store
    }

    /// Website data types that hold a site's session or saved state, excluding
    /// plain HTTP caches.
    private static let siteDataTypes: Set<String> = [
        WKWebsiteDataTypeCookies,
        WKWebsiteDataTypeLocalStorage,
        WKWebsiteDataTypeIndexedDBDatabases,
    ]

    /// Whether a container's store holds cookies or storage for `host`
    /// (WebKit groups records by registrable domain, so a record for
    /// `amazon.com` covers `signin.aws.amazon.com`).
    func hasSiteData(forHost host: String, in id: UUID, completion: @escaping @MainActor (Bool) -> Void) {
        dataStore(for: id).fetchDataRecords(ofTypes: Self.siteDataTypes) { records in
            let found = records.contains { Hosts.covers($0.displayName, host) }
            Task { @MainActor in completion(found) }
        }
    }

    /// Copies the cookies `host`'s whole site has in one container (its
    /// registrable domain's, as WebKit groups them, HttpOnly ones too) to
    /// another, over any of the same name there. Only cookies: WebKit can't
    /// copy other storage. nil when the site has none.
    func copyCookies(forHost host: String, from source: UUID, to target: UUID) async -> Int? {
        let from = dataStore(for: source), to = dataStore(for: target)
        let records = await from.dataRecords(ofTypes: [WKWebsiteDataTypeCookies])
        guard let site = records.map(\.displayName).first(where: { Hosts.covers($0, host) }) else { return nil }
        let now = Date()
        var count = 0
        for cookie in await from.httpCookieStore.allCookies() {
            let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            guard Hosts.covers(site, domain), cookie.expiresDate.map({ $0 > now }) ?? true else { continue }
            await to.httpCookieStore.setCookie(cookie)
            count += 1
        }
        return count > 0 ? count : nil
    }

    /// The sites (registrable domains) a container keeps anything for that
    /// could hold a session, and whether that includes cookies. Not those
    /// with only caches.
    func sitesWithData(in id: UUID) async -> [(site: String, hasCookies: Bool)] {
        let types = Self.siteDataTypes.union([
            WKWebsiteDataTypeSessionStorage,
            WKWebsiteDataTypeWebSQLDatabases,
            WKWebsiteDataTypeServiceWorkerRegistrations,
            WKWebsiteDataTypeFileSystem,
        ])
        return await dataStore(for: id).dataRecords(ofTypes: types)
            .map { ($0.displayName, $0.dataTypes.contains(WKWebsiteDataTypeCookies)) }
            .sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    }

    /// The window's autosave names in user defaults, kept apart per profile.
    func defaultsName(_ name: String) -> String {
        profile.map { "\(name) \($0)" } ?? name
    }

    // MARK: History

    static let historyFile = "history.sqlite"
    /// How long history is kept.
    static let historyDays = 180

    /// Opened on first use; nil when it can't be.
    private lazy var history: History? = {
        do {
            let history = try History(path: files.url(Self.historyFile).path)
            try? history.forget(before: Date().addingTimeInterval(-Double(Self.historyDays) * 86_400))
            historyIndex = HistoryIndex((try? history.all()) ?? [])
            return history
        } catch {
            Status.show("History is unavailable: \(error)", sticky: true)
            return nil
        }
    }()

    /// History in memory, for the address bar. Filled when history opens.
    private(set) var historyIndex = HistoryIndex()

    /// The address bar's view of history: opens it if need be.
    var suggestionIndex: HistoryIndex {
        _ = history
        return historyIndex
    }

    /// Web pages only, and nothing from temporary containers.
    private func recordable(_ url: URL, _ container: UUID?) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && !isTemporary(container)
    }

    func recordVisit(_ url: URL, title: String, container: UUID?) {
        guard recordable(url, container) else { return }
        try? history?.recordVisit(url: url.absoluteString, title: title)
        historyIndex.recordVisit(url: url.absoluteString, title: title)
    }

    func recordTitle(_ title: String, for url: URL, container: UUID?) {
        guard recordable(url, container) else { return }
        try? history?.setTitle(title, for: url.absoluteString)
        historyIndex.setTitle(title, for: url.absoluteString)
    }

    /// Pages from another browser, merged in; the in-memory index is
    /// rebuilt. Pages older than `historyDays` are left out.
    func importHistory(_ pages: [HistoryEntry]) throws -> Int {
        guard let history else { return 0 }
        let cutoff = Date().addingTimeInterval(-Double(Self.historyDays) * 86_400)
        let recent = pages.filter { $0.lastVisit >= cutoff }
        try history.importPages(recent)
        historyIndex = HistoryIndex((try? history.all()) ?? [])
        bookmarkIndexCache = nil
        return recent.count
    }

    // MARK: Bookmarks

    /// bookmarks.json, searched by the address bar. Read again when it
    /// changes on disk, like the other files.
    private(set) var bookmarks: [Bookmark] = []
    private var bookmarksDate: Date?
    private var bookmarkIndexCache: HistoryIndex?

    private func loadBookmarks() {
        let date = files.modificationDate(Bookmark.file)
        guard date != bookmarksDate else { return }
        bookmarksDate = date
        bookmarks = (try? files.load([Bookmark].self, from: Bookmark.file)) ?? []
        bookmarkIndexCache = nil
    }

    /// Bookmarks as bookmarks.json has them now.
    var bookmarkList: [Bookmark] {
        loadBookmarks()
        return bookmarks
    }

    /// Bookmarks as an index, with visits from history where there are any.
    var bookmarkIndex: HistoryIndex {
        loadBookmarks()
        if let index = bookmarkIndexCache { return index }
        let history = suggestionIndex
        let index = HistoryIndex(bookmarks.map { b in
            history.entry(for: b.url).map { HistoryEntry(url: b.url, title: b.title.isEmpty ? $0.title : b.title,
                                                         visits: $0.visits, lastVisit: $0.lastVisit) }
                ?? HistoryEntry(url: b.url, title: b.title, visits: 0, lastVisit: .distantPast)
        })
        bookmarkIndexCache = index
        return index
    }

    /// The container the bookmark for `url` opens in; nil when there's no
    /// such bookmark or it doesn't name one.
    func bookmarkContainer(for url: URL) -> UUID? {
        loadBookmarks()
        let keys = [url.absoluteString, url.absoluteString + "/"]
        guard let bookmark = bookmarks.first(where: { keys.contains($0.url) }),
              let target = bookmark.target(in: containers) else { return nil }
        return target.id
    }

    /// Adds bookmarks not already there; returns how many were new.
    func addBookmarks(_ new: [Bookmark]) throws -> Int {
        loadBookmarks()
        var known = Set(bookmarks.map(\.url))
        let added = new.filter { known.insert($0.url).inserted }
        guard !added.isEmpty else { return 0 }
        try files.save(bookmarks + added, to: Bookmark.file)
        bookmarksDate = nil
        loadBookmarks()
        return added.count
    }

    func clearHistory() {
        try? history?.forgetAll()
        historyIndex.removeAll()
    }

    // MARK: Domains

    /// Settings per domain, from settings.json's `domains`.
    private(set) var domains = Domains()

    func zoom(forHost host: String?) -> Double {
        domains.zoom(forHost: host)
    }

    func setZoom(_ level: Double, forHost host: String) {
        var changed = domains
        changed.setZoom(level, forHost: host)
        _ = save(domains: changed)
    }

    func blocks(on host: String?) -> Bool {
        domains.blocks(on: host)
    }

    func stripsTrackingParameters(on host: String?) -> Bool {
        domains.stripsTrackingParameters(on: host)
    }

    func setAdBlockingOff(_ off: Bool, forHost host: String) {
        var changed = domains
        _ = changed.setAdBlockingOff(off, forHost: host)
        if save(domains: changed) {
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
        }
    }

    func allowsPopups(on host: String?) -> Bool {
        domains.allowsPopups(on: host)
    }

    func setAllowPopups(_ allow: Bool, forHost host: String) {
        var changed = domains
        _ = changed.setAllowPopups(allow, forHost: host)
        if save(domains: changed) {
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
        }
    }

    /// Whether pages from `host` may use the camera or microphone in
    /// `container`. Never where scripts drive the pages: an agent would be
    /// using them, on a site you allowed for yourself.
    func allows(_ kind: CaptureKind, on host: String?, in container: UUID) -> Bool {
        !allowsAppleScript(container) && domains.allows(kind, on: host)
    }

    /// Whether it was saved.
    func setAllows(_ kind: CaptureKind, _ allow: Bool, forHost host: String) -> Bool {
        var changed = domains
        changed.setAllows(kind, allow, forHost: host)
        guard save(domains: changed) else { return false }
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
        return true
    }

    /// ~/Downloads: the only place the sandbox lets Twinkle save to.
    var downloadsDirectory: URL {
        Home.url.appendingPathComponent("Downloads", isDirectory: true)
    }

    static func describe(_ error: Error) -> String {
        if let decoding = error as? DecodingError {
            switch decoding {
            case .dataCorrupted(let c), .typeMismatch(_, let c), .valueNotFound(_, let c), .keyNotFound(_, let c):
                let path = c.codingPath.map(\.stringValue).joined(separator: ".")
                return path.isEmpty ? c.debugDescription : "\(path): \(c.debugDescription)"
            @unknown default:
                break
            }
        }
        return error.localizedDescription
    }
}

/// A line of text at the bottom of the sidebar: downloads, errors, updates.
@MainActor
enum Status {
    /// `detail` is the tooltip, as little of a long text fits.
    static func show(_ text: String, detail: String? = nil, file: URL? = nil, symbol: String? = nil,
                     cancel: (() -> Void)? = nil, sticky: Bool = false) {
        NSLog("Twinkle: %@", detail ?? text)
        var info: [String: Any] = ["text": text, "sticky": sticky]
        if let detail { info["detail"] = detail }
        if let file { info["file"] = file }
        if let symbol { info["symbol"] = symbol }
        if let cancel { info["cancel"] = cancel }
        NotificationCenter.default.post(name: .status, object: nil, userInfo: info)
    }
}

extension NSColor {
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt32(s, radix: 16) ?? 0x888888
        self.init(
            srgbRed: CGFloat((v >> 16) & 0xFF) / 255,
            green: CGFloat((v >> 8) & 0xFF) / 255,
            blue: CGFloat(v & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension NSImage {
    /// A coloured dot for container menus.
    static func dot(_ color: NSColor, size: CGFloat = 10) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
    }

    /// A bitten cookie with chips, tinted like a symbol: SF Symbols has none.
    static func cookie(size: CGFloat, description: String) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            // In sixteenths of the size, from the bottom left.
            let unit = rect.width / 16
            func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> NSRect {
                NSRect(x: (x - radius) * unit, y: (y - radius) * unit, width: 2 * radius * unit, height: 2 * radius * unit)
            }
            let outsideBite = NSBezierPath(rect: rect)
            outsideBite.windingRule = .evenOdd
            outsideBite.appendOval(in: circle(13.8, 13.8, 4.2))
            outsideBite.addClip()
            let cookie = NSBezierPath(ovalIn: circle(8, 8, 7.5))
            cookie.windingRule = .evenOdd
            for chip in [circle(6.2, 11.2, 1.3), circle(4.6, 6.4, 1.2), circle(9, 7.6, 1.3), circle(8.2, 3.4, 1.1), circle(12.2, 5.4, 1.1)] {
                cookie.appendOval(in: chip)
            }
            NSColor.black.setFill()
            cookie.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }
}
